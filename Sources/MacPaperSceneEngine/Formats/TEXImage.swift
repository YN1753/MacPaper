import Foundation

public enum TEXError: Error, LocalizedError, Sendable {
    case invalidHeader(String)
    case unsupportedVersion(String)
    case truncatedData(String)
    case invalidDimensions(width: Int, height: Int)
    case unsupportedFormat(UInt32)
    case decompressionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHeader(let msg):
            return "Invalid TEX header: \(msg)."
        case .unsupportedVersion(let ver):
            return "Unsupported TEX version: '\(ver)'."
        case .truncatedData(let ctx):
            return "TEX data truncated while reading \(ctx)."
        case .invalidDimensions(let w, let h):
            return "Invalid TEX dimensions: \(w)x\(h)."
        case .unsupportedFormat(let fmt):
            return "Unsupported TEX pixel format: \(fmt)."
        case .decompressionFailed(let msg):
            return "TEX LZ4 mipmap decompression failed: \(msg)."
        }
    }
}

public enum TEXFormat: UInt32, Sendable, CaseIterable {
    case rgba8888 = 0
    case dxt5 = 4
    case dxt3 = 6
    case dxt1 = 7
    case rg88 = 8
    case r8 = 9
    case unknown = 0xFFFF_FFFF

    public static func from(raw: UInt32) -> TEXFormat {
        TEXFormat(rawValue: raw) ?? .unknown
    }

    public var isBlockCompressed: Bool {
        self == .dxt1 || self == .dxt3 || self == .dxt5
    }

    public var displayName: String {
        switch self {
        case .rgba8888: return "RGBA8888"
        case .dxt5: return "DXT5/BC3"
        case .dxt3: return "DXT3/BC2"
        case .dxt1: return "DXT1/BC1"
        case .rg88: return "RG88"
        case .r8: return "R8"
        case .unknown: return "Unknown"
        }
    }
}

public struct TEXFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let noInterpolation = TEXFlags(rawValue: 1 << 0)
    public static let clampUVs = TEXFlags(rawValue: 1 << 1)
    public static let isGif = TEXFlags(rawValue: 1 << 2)
    public static let isVideoTexture = TEXFlags(rawValue: 1 << 5)
}

public enum TEXContainerPayload: String, Sendable {
    case rawPixels
    case png
    case jpeg
    case bmp
    case gif
    case webp
    case mp4
    case unknown
}

public struct TEXMipmap: Sendable {
    public let width: Int
    public let height: Int
    public let isLZ4Compressed: Bool
    public let decompressedSize: Int
    public let data: Data

    public init(
        width: Int,
        height: Int,
        isLZ4Compressed: Bool,
        decompressedSize: Int,
        data: Data
    ) {
        self.width = width
        self.height = height
        self.isLZ4Compressed = isLZ4Compressed
        self.decompressedSize = decompressedSize
        self.data = data
    }
}

public struct TEXImageEntry: Sendable {
    public let mipmaps: [TEXMipmap]

    public init(mipmaps: [TEXMipmap]) {
        self.mipmaps = mipmaps
    }
}

public struct TEXSpriteFrame: Sendable {
    public let imageID: UInt32
    public let frameTime: Float
    public let x: Float
    public let y: Float
    public let width: Float
    public let widthY: Float
    public let heightX: Float
    public let height: Float

    public init(
        imageID: UInt32,
        frameTime: Float,
        x: Float,
        y: Float,
        width: Float,
        widthY: Float,
        heightX: Float,
        height: Float
    ) {
        self.imageID = imageID
        self.frameTime = frameTime
        self.x = x
        self.y = y
        self.width = width
        self.widthY = widthY
        self.heightX = heightX
        self.height = height
    }
}

public struct TEXSpriteSheet: Sendable {
    public let version: String
    public let gifWidth: Int
    public let gifHeight: Int
    public let frames: [TEXSpriteFrame]

    public init(version: String, gifWidth: Int, gifHeight: Int, frames: [TEXSpriteFrame]) {
        self.version = version
        self.gifWidth = gifWidth
        self.gifHeight = gifHeight
        self.frames = frames
    }
}

/// Parser and encoder for Wallpaper Engine `.tex` container files (`TEXV0001`..`TEXV0005`).
public struct TEXImage: Sendable {
    public let version: String
    public let containerVersion: String
    public let format: TEXFormat
    public let rawFormat: UInt32
    public let flags: TEXFlags
    public let textureWidth: Int
    public let textureHeight: Int
    public let imageWidth: Int
    public let imageHeight: Int
    public let freeImageFormat: Int32
    public let isVideoMP4: Bool
    public let payloadKind: TEXContainerPayload
    public let images: [TEXImageEntry]
    public let spriteSheet: TEXSpriteSheet?

    public var primaryMipmap: TEXMipmap? {
        images.first?.mipmaps.first
    }

    /// Ratio of visible artwork dimensions to padded GPU texture dimensions `(imgW/texW, imgH/texH)`.
    public var uvScale: (x: Float, y: Float) {
        let sx = (textureWidth > 0 && imageWidth > 0 && imageWidth < textureWidth)
            ? Float(imageWidth) / Float(textureWidth)
            : 1.0
        let sy = (textureHeight > 0 && imageHeight > 0 && imageHeight < textureHeight)
            ? Float(imageHeight) / Float(textureHeight)
            : 1.0
        return (x: min(max(sx, 0.0001), 1.0), y: min(max(sy, 0.0001), 1.0))
    }

    public init(data: Data) throws {
        var reader = ByteReader(data: data)

        // 1. TEXV0001..TEXV0005
        let texMagic = try reader.readNullTerminatedASCII(label: "TEXV magic")
        guard texMagic.hasPrefix("TEXV"), texMagic.count == 8,
              let texVerNum = Int(texMagic.dropFirst(4)), (1...5).contains(texVerNum) else {
            throw TEXError.unsupportedVersion(texMagic)
        }
        self.version = texMagic

        // 2. TEXI0001
        let infoMagic = try reader.readNullTerminatedASCII(label: "TEXI magic")
        guard infoMagic.hasPrefix("TEXI") else {
            throw TEXError.invalidHeader("Expected TEXI magic, got '\(infoMagic)'")
        }

        let rawFmt = try reader.readUInt32(label: "format")
        self.rawFormat = rawFmt
        self.format = TEXFormat.from(raw: rawFmt)
        self.flags = TEXFlags(rawValue: try reader.readUInt32(label: "flags"))
        self.textureWidth = Int(try reader.readUInt32(label: "textureWidth"))
        self.textureHeight = Int(try reader.readUInt32(label: "textureHeight"))
        self.imageWidth = Int(try reader.readUInt32(label: "imageWidth"))
        self.imageHeight = Int(try reader.readUInt32(label: "imageHeight"))
        _ = try reader.readUInt32(label: "checksum/unkInt0")

        // 3. TEXB0001..TEXB0004
        let containerMagic = try reader.readNullTerminatedASCII(label: "TEXB magic")
        guard containerMagic.hasPrefix("TEXB"), containerMagic.count == 8,
              let containerVer = Int(containerMagic.dropFirst(4)), (1...4).contains(containerVer) else {
            throw TEXError.unsupportedVersion(containerMagic)
        }
        self.containerVersion = containerMagic

        let imageCount = Int(try reader.readUInt32(label: "imageCount"))
        guard imageCount >= 0 && imageCount <= 1024 else {
            throw TEXError.invalidHeader("Unreasonable imageCount \(imageCount)")
        }

        var fif: Int32 = -1
        var mp4Flag = false
        if containerVer >= 3 {
            fif = Int32(bitPattern: try reader.readUInt32(label: "freeImageFormat"))
        }
        if containerVer >= 4 {
            mp4Flag = (try reader.readUInt32(label: "isVideoMp4")) != 0
        }
        self.freeImageFormat = fif

        var parsedImages: [TEXImageEntry] = []
        parsedImages.reserveCapacity(imageCount)

        for imgIdx in 0..<imageCount {
            let mipmapCount = Int(try reader.readUInt32(label: "mipmapCount[\(imgIdx)]"))
            guard mipmapCount >= 0 && mipmapCount <= 64 else {
                throw TEXError.invalidHeader("Unreasonable mipmapCount \(mipmapCount)")
            }

            var mipmaps: [TEXMipmap] = []
            mipmaps.reserveCapacity(mipmapCount)

            for mipIdx in 0..<mipmapCount {
                let width = Int(try reader.readUInt32(label: "mipmap.width[\(imgIdx):\(mipIdx)]"))
                let height = Int(try reader.readUInt32(label: "mipmap.height[\(imgIdx):\(mipIdx)]"))

                var isLZ4 = false
                var decompressedSize = 0
                if containerVer >= 2 {
                    isLZ4 = (try reader.readUInt32(label: "mipmap.isLZ4")) != 0
                    decompressedSize = Int(try reader.readUInt32(label: "mipmap.decompressedSize"))
                }

                let byteCount = Int(try reader.readUInt32(label: "mipmap.byteCount"))
                guard byteCount >= 0 && byteCount <= reader.remaining else {
                    throw TEXError.truncatedData("mipmap bytes[\(imgIdx):\(mipIdx)] (need \(byteCount), have \(reader.remaining))")
                }

                let rawBytes = try reader.readBytes(count: byteCount, label: "mipmap data")
                let finalData: Data
                if isLZ4 {
                    guard decompressedSize >= 0 && decompressedSize <= 256 * 1024 * 1024 else {
                        throw TEXError.decompressionFailed("Invalid decompressedSize \(decompressedSize)")
                    }
                    do {
                        finalData = try LZ4Decompressor.decompress(compressed: rawBytes, expectedSize: decompressedSize)
                    } catch {
                        throw TEXError.decompressionFailed(error.localizedDescription)
                    }
                } else {
                    finalData = rawBytes
                }

                mipmaps.append(TEXMipmap(
                    width: width,
                    height: height,
                    isLZ4Compressed: isLZ4,
                    decompressedSize: isLZ4 ? decompressedSize : finalData.count,
                    data: finalData
                ))
            }

            parsedImages.append(TEXImageEntry(mipmaps: mipmaps))
        }
        self.images = parsedImages

        // Detect payload kind (magic bytes take precedence, then FreeImage format code)
        let firstBytes = parsedImages.first?.mipmaps.first?.data ?? Data()
        let detected = Self.detectPayloadKind(data: firstBytes, freeImageFormat: fif, isVideoFlag: mp4Flag)
        self.payloadKind = detected
        self.isVideoMP4 = mp4Flag || detected == .mp4 || fif == 35

        // 4. Optional trailing sprite sheet: TEXS0001..TEXS0003
        var parsedSpriteSheet: TEXSpriteSheet?
        if reader.remaining >= 9, reader.peekStartsWith("TEXS") {
            let sMagic = try reader.readNullTerminatedASCII(label: "TEXS magic")
            if sMagic.hasPrefix("TEXS"), sMagic.count == 8,
               let sVer = Int(sMagic.dropFirst(4)), (1...3).contains(sVer) {
                let frameCount = Int(try reader.readUInt32(label: "sprite.frameCount"))
                guard frameCount >= 0 && frameCount <= 10_000 else {
                    throw TEXError.invalidHeader("Unreasonable sprite frameCount \(frameCount)")
                }
                var gifW = 0
                var gifH = 0
                if sVer >= 3 {
                    gifW = Int(try reader.readUInt32(label: "sprite.gifWidth"))
                    gifH = Int(try reader.readUInt32(label: "sprite.gifHeight"))
                }
                var frames: [TEXSpriteFrame] = []
                frames.reserveCapacity(frameCount)
                for _ in 0..<frameCount {
                    let imageID = try reader.readUInt32(label: "sprite.imageID")
                    let frameTime = try reader.readFloat32(label: "sprite.frameTime")
                    let x = try reader.readFloat32(label: "sprite.x")
                    let y = try reader.readFloat32(label: "sprite.y")
                    let width = try reader.readFloat32(label: "sprite.width")
                    let widthY = try reader.readFloat32(label: "sprite.widthY")
                    let heightX = try reader.readFloat32(label: "sprite.heightX")
                    let height = try reader.readFloat32(label: "sprite.height")
                    frames.append(TEXSpriteFrame(
                        imageID: imageID,
                        frameTime: frameTime,
                        x: x,
                        y: y,
                        width: width,
                        widthY: widthY,
                        heightX: heightX,
                        height: height
                    ))
                }
                parsedSpriteSheet = TEXSpriteSheet(version: sMagic, gifWidth: gifW, gifHeight: gifH, frames: frames)
            }
        }
        self.spriteSheet = parsedSpriteSheet
    }

    public static func detectPayloadKind(data: Data, freeImageFormat: Int32, isVideoFlag: Bool) -> TEXContainerPayload {
        if let byMagic = detectMagicBytes(data) {
            return byMagic
        }
        if isVideoFlag {
            return .mp4
        }
        switch freeImageFormat {
        case -1:
            return .rawPixels
        case 0:
            return .bmp
        case 2:
            return .jpeg
        case 13:
            return .png
        case 25:
            return .gif
        case 35:
            return .mp4
        default:
            return freeImageFormat >= 0 ? .unknown : .rawPixels
        }
    }

    public static func detectMagicBytes(_ data: Data) -> TEXContainerPayload? {
        guard data.count >= 2 else { return nil }
        let base = data.startIndex
        let count = data.count

        // PNG: 89 50 4E 47 0D 0A 1A 0A
        if count >= 8 &&
            data[base] == 0x89 && data[base + 1] == 0x50 &&
            data[base + 2] == 0x4E && data[base + 3] == 0x47 &&
            data[base + 4] == 0x0D && data[base + 5] == 0x0A &&
            data[base + 6] == 0x1A && data[base + 7] == 0x0A {
            return .png
        }
        // JPEG: FF D8 FF
        if count >= 3 && data[base] == 0xFF && data[base + 1] == 0xD8 && data[base + 2] == 0xFF {
            return .jpeg
        }
        // GIF: GIF87a / GIF89a
        if count >= 6 &&
            data[base] == 0x47 && data[base + 1] == 0x49 && data[base + 2] == 0x46 &&
            data[base + 3] == 0x38 && (data[base + 4] == 0x37 || data[base + 4] == 0x39) &&
            data[base + 5] == 0x61 {
            return .gif
        }
        // WebP: RIFF....WEBP
        if count >= 12 &&
            data[base] == 0x52 && data[base + 1] == 0x49 && data[base + 2] == 0x46 && data[base + 3] == 0x46 &&
            data[base + 8] == 0x57 && data[base + 9] == 0x45 && data[base + 10] == 0x42 && data[base + 11] == 0x50 {
            return .webp
        }
        // MP4: ....ftyp
        if count >= 8 &&
            data[base + 4] == 0x66 && data[base + 5] == 0x74 &&
            data[base + 6] == 0x79 && data[base + 7] == 0x70 {
            return .mp4
        }
        // BMP: BM
        if data[base] == 0x42 && data[base + 1] == 0x4D {
            return .bmp
        }
        return nil
    }

    /// Encodes raw RGBA8888 pixels into a valid `TEXV0005` / `TEXI0001` / `TEXB0004` binary blob.
    public static func encodeRGBA(
        width: Int,
        height: Int,
        rgbaData: Data,
        compressLZ4: Bool = true,
        flags: TEXFlags = []
    ) -> Data {
        var out = Data()
        out.reserveCapacity(rgbaData.count + 128)

        appendNullTerminatedASCII("TEXV0005", to: &out)
        appendNullTerminatedASCII("TEXI0001", to: &out)
        appendUInt32(TEXFormat.rgba8888.rawValue, to: &out)
        appendUInt32(flags.rawValue, to: &out)
        appendUInt32(UInt32(width), to: &out)
        appendUInt32(UInt32(height), to: &out)
        appendUInt32(UInt32(width), to: &out)
        appendUInt32(UInt32(height), to: &out)
        appendUInt32(0, to: &out) // checksum/unkInt0

        appendNullTerminatedASCII("TEXB0004", to: &out)
        appendUInt32(1, to: &out) // imageCount
        appendUInt32(UInt32(bitPattern: -1), to: &out) // freeImageFormat = FIF_UNKNOWN (raw pixels)
        appendUInt32(0, to: &out) // isVideoMp4 = false

        appendUInt32(1, to: &out) // mipmapCount
        appendUInt32(UInt32(width), to: &out)
        appendUInt32(UInt32(height), to: &out)

        let payload: Data
        let isLZ4: UInt32
        if compressLZ4 && !rgbaData.isEmpty {
            payload = LZ4Decompressor.compress(rgbaData)
            isLZ4 = 1
        } else {
            payload = rgbaData
            isLZ4 = 0
        }

        appendUInt32(isLZ4, to: &out)
        appendUInt32(UInt32(rgbaData.count), to: &out)
        appendUInt32(UInt32(payload.count), to: &out)
        out.append(payload)

        return out
    }

    private static func appendNullTerminatedASCII(_ string: String, to data: inout Data) {
        data.append(contentsOf: string.utf8)
        data.append(0)
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private struct ByteReader {
        let data: Data
        var offset: Int = 0

        var remaining: Int { max(0, data.count - offset) }

        func peekStartsWith(_ prefix: String) -> Bool {
            let bytes = Array(prefix.utf8)
            guard offset + bytes.count <= data.count else { return false }
            let base = data.startIndex + offset
            for i in 0..<bytes.count {
                if data[base + i] != bytes[i] {
                    return false
                }
            }
            return true
        }

        mutating func readNullTerminatedASCII(label: String) throws -> String {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(16)
            while offset < data.count {
                let b = data[data.startIndex + offset]
                offset += 1
                if b == 0 {
                    guard let str = String(bytes: bytes, encoding: .ascii) else {
                        throw TEXError.invalidHeader("Non-ASCII magic at \(label)")
                    }
                    return str
                }
                bytes.append(b)
                if bytes.count > 128 {
                    throw TEXError.invalidHeader("Unterminated magic string at \(label)")
                }
            }
            throw TEXError.truncatedData(label)
        }

        mutating func readUInt32(label: String) throws -> UInt32 {
            guard offset + 4 <= data.count else {
                throw TEXError.truncatedData(label)
            }
            let base = data.startIndex + offset
            let v = UInt32(data[base]) |
                    (UInt32(data[base + 1]) << 8) |
                    (UInt32(data[base + 2]) << 16) |
                    (UInt32(data[base + 3]) << 24)
            offset += 4
            return v
        }

        mutating func readFloat32(label: String) throws -> Float {
            let bits = try readUInt32(label: label)
            return Float(bitPattern: bits)
        }

        mutating func readBytes(count: Int, label: String) throws -> Data {
            guard count >= 0 && offset + count <= data.count else {
                throw TEXError.truncatedData(label)
            }
            let start = data.startIndex + offset
            let end = start + count
            offset += count
            return data.subdata(in: start..<end)
        }
    }
}
