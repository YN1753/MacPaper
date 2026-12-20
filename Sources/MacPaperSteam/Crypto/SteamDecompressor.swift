import Darwin
import Foundation
import zlib

public enum SteamDecompressorError: Error, LocalizedError, Sendable {
    case unsupportedFormat(String)
    case corruptHeader(String)
    case corruptFooter(String)
    case checksumMismatch(expected: UInt32, actual: UInt32)
    case sizeMismatch(expected: Int, actual: Int)
    case backendUnavailable(String)
    case zlibError(Int32)
    case lzmaError(Int32)
    case zstdError(String)
    case zipEntryNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let detail):
            return "Unsupported Steam chunk compression format: \(detail)."
        case .corruptHeader(let detail):
            return "Corrupt archive/chunk header: \(detail)."
        case .corruptFooter(let detail):
            return "Corrupt archive/chunk footer: \(detail)."
        case .checksumMismatch(let expected, let actual):
            return String(format: "Decompressed CRC32 mismatch (expected 0x%08X, got 0x%08X).", expected, actual)
        case .sizeMismatch(let expected, let actual):
            return "Decompressed size mismatch (expected \(expected), got \(actual))."
        case .backendUnavailable(let name):
            return "Compression backend unavailable: \(name)."
        case .zlibError(let code):
            return "zlib decompression failed with error \(code)."
        case .lzmaError(let code):
            return "liblzma decompression failed with error \(code)."
        case .zstdError(let message):
            return "libzstd decompression failed: \(message)."
        case .zipEntryNotFound(let name):
            return "ZIP entry not found: \(name)."
        }
    }
}

public struct DecompressorBackendStatus: Sendable, Equatable {
    public let zlibAvailable: Bool
    public let liblzmaAvailable: Bool
    public let libzstdAvailable: Bool
    public let liblzmaPath: String?
    public let libzstdPath: String?

    public var summary: String {
        let z = zlibAvailable ? "zlib:OK" : "zlib:MISSING"
        let l = liblzmaAvailable ? "liblzma:OK" : "liblzma:MISSING"
        let s = libzstdAvailable ? "libzstd:OK" : "libzstd:MISSING"
        return "\(z), \(l), \(s)"
    }
}

/// Pure-Swift Steam CDN chunk & manifest decompressor:
/// - `PK\x03\x04`: PKZIP local file header (stored or raw Deflate via system `zlib`)
/// - `VZa`: VZip LZMA1 stream via dynamically loaded `/usr/lib/liblzma.5.dylib`
/// - `VSZa`: VZstd stream via dynamically loaded `libzstd.1.dylib`
public enum SteamDecompressor {
    // MARK: - Self-check

    public static func selfCheck() -> DecompressorBackendStatus {
        let lzma = LibLZMA.shared
        let zstd = LibZSTD.shared
        return DecompressorBackendStatus(
            zlibAvailable: true,
            liblzmaAvailable: lzma != nil,
            libzstdAvailable: zstd != nil,
            liblzmaPath: lzma?.loadedPath,
            libzstdPath: zstd?.loadedPath
        )
    }

    // MARK: - Auto-detect chunk decompression

    /// Decompresses a Steam CDN chunk (supports `PK\x03\x04`, `VZa` LZMA1, and `VSZa` Zstd).
    public static func decompressChunk(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else {
            throw SteamDecompressorError.corruptHeader("Chunk smaller than 4 bytes.")
        }

        // PK\x03\x04
        if bytes[0] == 0x50 && bytes[1] == 0x4B && bytes[2] == 0x03 && bytes[3] == 0x04 {
            return try unzipSingleEntry(data, preferredName: nil)
        }

        // VSZa (VZstd)
        if bytes[0] == 0x56 && bytes[1] == 0x53 && bytes[2] == 0x5A && bytes[3] == 0x61 {
            return try decompressVSZa(data, expectedSize: expectedSize)
        }

        // VZa (VZip LZMA1)
        if bytes[0] == 0x56 && bytes[1] == 0x5A && bytes[2] == 0x61 {
            return try decompressVZa(data, expectedSize: expectedSize)
        }

        let sig = bytes.prefix(4).map { String(format: "%02X", $0) }.joined(separator: " ")
        throw SteamDecompressorError.unsupportedFormat("magic [\(sig)]")
    }

    // MARK: - PKZIP (Single-entry chunk or manifest archive)

    /// Extracts a single entry from a PKZIP buffer (used for Steam manifest `"z"` archives and `PK\x03\x04` chunks).
    public static func unzipSingleEntry(_ data: Data, preferredName: String? = "z") throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 30 else {
            throw SteamDecompressorError.corruptHeader("PKZIP buffer too short.")
        }

        struct LocalEntry {
            let name: String
            let method: UInt16
            let compressedData: Data
            let uncompressedSize: UInt32
            let crc32: UInt32
        }

        var entries: [LocalEntry] = []

        // Parse Central Directory first if present (handles data-descriptor flag bit 3 cleanly).
        if let eocdOffset = findEndOfCentralDirectory(in: bytes) {
            let cdSize = Int(readUInt32LE(bytes, at: eocdOffset + 12))
            let cdOffset = Int(readUInt32LE(bytes, at: eocdOffset + 16))
            if cdOffset >= 0, cdSize >= 0, cdOffset + cdSize <= bytes.count {
                var pos = cdOffset
                let end = cdOffset + cdSize
                while pos + 46 <= end && readUInt32LE(bytes, at: pos) == 0x0201_4B50 {
                    let method = readUInt16LE(bytes, at: pos + 10)
                    let crc = readUInt32LE(bytes, at: pos + 16)
                    let compSize = Int(readUInt32LE(bytes, at: pos + 20))
                    let uncompSize = readUInt32LE(bytes, at: pos + 24)
                    let nameLen = Int(readUInt16LE(bytes, at: pos + 28))
                    let extraLen = Int(readUInt16LE(bytes, at: pos + 30))
                    let commentLen = Int(readUInt16LE(bytes, at: pos + 32))
                    let localHeaderOffset = Int(readUInt32LE(bytes, at: pos + 42))
                    guard pos + 46 + nameLen <= end else { break }
                    let name = String(bytes: bytes[(pos + 46)..<(pos + 46 + nameLen)], encoding: .utf8) ?? ""
                    if localHeaderOffset + 30 <= bytes.count && readUInt32LE(bytes, at: localHeaderOffset) == 0x0403_4B50 {
                        let lNameLen = Int(readUInt16LE(bytes, at: localHeaderOffset + 26))
                        let lExtraLen = Int(readUInt16LE(bytes, at: localHeaderOffset + 28))
                        let dataStart = localHeaderOffset + 30 + lNameLen + lExtraLen
                        guard compSize >= 0, dataStart + compSize <= bytes.count else {
                            throw SteamDecompressorError.corruptHeader("ZIP entry data exceeds buffer.")
                        }
                        entries.append(LocalEntry(
                            name: name,
                            method: method,
                            compressedData: Data(bytes[dataStart..<(dataStart + compSize)]),
                            uncompressedSize: uncompSize,
                            crc32: crc
                        ))
                    }
                    pos += 46 + nameLen + extraLen + commentLen
                }
            }
        }

        // Fallback: parse Local File Header directly if no EOCD was present.
        if entries.isEmpty {
            guard readUInt32LE(bytes, at: 0) == 0x0403_4B50 else {
                throw SteamDecompressorError.corruptHeader("Missing PK\\x03\\x04 signature.")
            }
            let method = readUInt16LE(bytes, at: 8)
            let crc = readUInt32LE(bytes, at: 14)
            let compSize = Int(readUInt32LE(bytes, at: 18))
            let uncompSize = readUInt32LE(bytes, at: 22)
            let nameLen = Int(readUInt16LE(bytes, at: 26))
            let extraLen = Int(readUInt16LE(bytes, at: 28))
            let dataStart = 30 + nameLen + extraLen
            guard dataStart <= bytes.count else {
                throw SteamDecompressorError.corruptHeader("ZIP local header truncated.")
            }
            let name = String(bytes: bytes[30..<(30 + nameLen)], encoding: .utf8) ?? ""
            let dataEnd = compSize > 0 ? min(dataStart + compSize, bytes.count) : bytes.count
            entries.append(LocalEntry(
                name: name,
                method: method,
                compressedData: Data(bytes[dataStart..<dataEnd]),
                uncompressedSize: uncompSize,
                crc32: crc
            ))
        }

        guard let chosen = (preferredName.flatMap { pref in entries.first(where: { $0.name == pref }) }) ?? entries.first else {
            throw SteamDecompressorError.zipEntryNotFound(preferredName ?? "<first>")
        }

        let output: Data
        switch chosen.method {
        case 0:
            output = chosen.compressedData
        case 8:
            output = try decompressRawDeflate(
                chosen.compressedData,
                expectedSize: chosen.uncompressedSize > 0 ? Int(chosen.uncompressedSize) : nil
            )
        default:
            throw SteamDecompressorError.unsupportedFormat("PKZIP compression method \(chosen.method)")
        }

        if chosen.crc32 != 0 {
            let actualCRC = SteamCrypto.crc32(output)
            guard actualCRC == chosen.crc32 else {
                throw SteamDecompressorError.checksumMismatch(expected: chosen.crc32, actual: actualCRC)
            }
        }
        return output
    }

    /// Raw Deflate decompression via zlib `inflateInit2_(-15)`.
    public static func decompressRawDeflate(_ input: Data, expectedSize: Int? = nil) throws -> Data {
        try inflate(input, windowBits: -15, expectedSize: expectedSize)
    }

    /// Auto-detect zlib/gzip decompression via zlib `inflateInit2_(47)`.
    public static func decompressZlibOrGzip(_ input: Data, expectedSize: Int? = nil) throws -> Data {
        try inflate(input, windowBits: 47, expectedSize: expectedSize)
    }

    private static func inflate(_ input: Data, windowBits: Int32, expectedSize: Int?) throws -> Data {
        guard !input.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else {
            throw SteamDecompressorError.zlibError(initStatus)
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        output.reserveCapacity(max(expectedSize ?? (input.count * 2), 1024))
        var scratch = [UInt8](repeating: 0, count: 65_536)

        let finalStatus: Int32 = input.withUnsafeBytes { rawIn in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: rawIn.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var status: Int32 = Z_OK
            repeat {
                let produced = scratch.withUnsafeMutableBytes { rawOut -> Int in
                    stream.next_out = rawOut.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(rawOut.count)
                    status = zlib.inflate(&stream, Z_NO_FLUSH)
                    return rawOut.count - Int(stream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: scratch[0..<produced])
                }
            } while status == Z_OK
            return status
        }

        guard finalStatus == Z_STREAM_END else {
            throw SteamDecompressorError.zlibError(finalStatus)
        }
        return output
    }

    // MARK: - VZip (VZa / LZMA1)

    /// Decompresses Steam VZip (`VZa`):
    /// 7B header (`VZa` + 4B), 5B LZMA properties, raw LZMA stream, 10B footer (`crc32`, `decompressedSize`, `0x767A`).
    public static func decompressVZa(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 7 + 5 + 10 else {
            throw SteamDecompressorError.corruptHeader("VZa chunk too short (\(bytes.count) bytes).")
        }
        guard bytes[0] == 0x56 && bytes[1] == 0x5A && bytes[2] == 0x61 else {
            throw SteamDecompressorError.corruptHeader("Invalid VZa magic.")
        }

        let footerStart = bytes.count - 10
        let footerCRC = readUInt32LE(bytes, at: footerStart)
        let footerSize = readUInt32LE(bytes, at: footerStart + 4)
        let footerMagic = readUInt16LE(bytes, at: footerStart + 8)
        guard footerMagic == 0x767A else {
            throw SteamDecompressorError.corruptFooter(String(format: "Expected VZip footer 0x767A, got 0x%04X.", footerMagic))
        }

        let targetSize = Int(footerSize)
        if let expectedSize, expectedSize != targetSize {
            throw SteamDecompressorError.sizeMismatch(expected: expectedSize, actual: targetSize)
        }

        let props = bytes[7..<12]
        let rawLZMA = bytes[12..<footerStart]

        // Synthesize standard 13-byte LZMA-Alone header: 5B properties + 8B LE uncompressed size.
        var lzmaAlone = Data(capacity: 13 + rawLZMA.count)
        lzmaAlone.append(contentsOf: props)
        var sizeLE = UInt64(footerSize).littleEndian
        withUnsafeBytes(of: &sizeLE) { lzmaAlone.append(contentsOf: $0) }
        lzmaAlone.append(contentsOf: rawLZMA)

        let output = try decompressLZMAAlone(lzmaAlone, expectedSize: targetSize)
        guard output.count == targetSize else {
            throw SteamDecompressorError.sizeMismatch(expected: targetSize, actual: output.count)
        }
        let actualCRC = SteamCrypto.crc32(output)
        guard actualCRC == footerCRC else {
            throw SteamDecompressorError.checksumMismatch(expected: footerCRC, actual: actualCRC)
        }
        return output
    }

    public static func decompressLZMAAlone(_ lzmaAloneData: Data, expectedSize: Int) throws -> Data {
        guard let lib = LibLZMA.shared else {
            throw SteamDecompressorError.backendUnavailable("/usr/lib/liblzma.5.dylib")
        }
        guard expectedSize >= 0 else {
            throw SteamDecompressorError.sizeMismatch(expected: 0, actual: expectedSize)
        }

        var stream = LZMAStream()
        let initRet = withUnsafeMutablePointer(to: &stream) { ptr in
            lib.aloneDecoder(UnsafeMutableRawPointer(ptr), 256 * 1024 * 1024)
        }
        guard initRet == 0 else {
            throw SteamDecompressorError.lzmaError(initRet)
        }
        defer {
            withUnsafeMutablePointer(to: &stream) { ptr in
                lib.end(UnsafeMutableRawPointer(ptr))
            }
        }

        var output = Data(count: max(expectedSize, 1))
        var producedTotal = 0
        var ret: Int32 = 0

        lzmaAloneData.withUnsafeBytes { rawIn in
            guard let inBase = rawIn.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.nextIn = inBase
            stream.availIn = rawIn.count

            output.withUnsafeMutableBytes { rawOut in
                guard let outBase = rawOut.bindMemory(to: UInt8.self).baseAddress else { return }
                stream.nextOut = outBase
                stream.availOut = expectedSize
                ret = withUnsafeMutablePointer(to: &stream) { ptr in
                    lib.code(UnsafeMutableRawPointer(ptr), 3 /* LZMA_FINISH */)
                }
                producedTotal = expectedSize - stream.availOut
            }
        }

        // LZMA_OK (0) or LZMA_STREAM_END (1) when all expected bytes decoded cleanly.
        guard ret == 1 || (ret == 0 && producedTotal == expectedSize) else {
            throw SteamDecompressorError.lzmaError(ret)
        }
        output.count = producedTotal
        return output
    }

    // MARK: - VZstd (VSZa)

    /// Decompresses Steam VZstd (`VSZa`):
    /// 8B header (`VSZa` + crc32), Zstd payload, 15B footer (`crc32`, `decompressedSize`, 4B reserved, `"zsv"`).
    public static func decompressVSZa(_ data: Data, expectedSize: Int? = nil) throws -> Data {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 + 15 else {
            throw SteamDecompressorError.corruptHeader("VSZa chunk too short (\(bytes.count) bytes).")
        }
        guard bytes[0] == 0x56 && bytes[1] == 0x53 && bytes[2] == 0x5A && bytes[3] == 0x61 else {
            throw SteamDecompressorError.corruptHeader("Invalid VSZa magic.")
        }

        let footerStart = bytes.count - 15
        let footerCRC = readUInt32LE(bytes, at: footerStart)
        let footerSize = readUInt32LE(bytes, at: footerStart + 4)
        // bytes[footerStart + 8 ..< footerStart + 12] = 4B metadata/reserved
        guard bytes[footerStart + 12] == 0x7A && bytes[footerStart + 13] == 0x73 && bytes[footerStart + 14] == 0x76 else {
            throw SteamDecompressorError.corruptFooter("Missing VZstd 'zsv' footer magic.")
        }

        let targetSize = Int(footerSize)
        if let expectedSize, expectedSize != targetSize {
            throw SteamDecompressorError.sizeMismatch(expected: expectedSize, actual: targetSize)
        }

        let zstdPayload = Data(bytes[8..<footerStart])
        let output = try decompressZstd(zstdPayload, expectedSize: targetSize)
        guard output.count == targetSize else {
            throw SteamDecompressorError.sizeMismatch(expected: targetSize, actual: output.count)
        }
        let actualCRC = SteamCrypto.crc32(output)
        guard actualCRC == footerCRC else {
            throw SteamDecompressorError.checksumMismatch(expected: footerCRC, actual: actualCRC)
        }
        return output
    }

    public static func decompressZstd(_ zstdData: Data, expectedSize: Int) throws -> Data {
        guard let lib = LibZSTD.shared else {
            throw SteamDecompressorError.backendUnavailable("libzstd.1.dylib")
        }
        var output = Data(count: max(expectedSize, 0))
        let result: Int = output.withUnsafeMutableBytes { outBuf in
            zstdData.withUnsafeBytes { inBuf in
                lib.decompress(outBuf.baseAddress, expectedSize, inBuf.baseAddress, zstdData.count)
            }
        }
        if lib.isError(result) != 0 {
            let msg = lib.errorName(result).map { String(cString: $0) } ?? "code \(result)"
            throw SteamDecompressorError.zstdError(msg)
        }
        output.count = result
        return output
    }

    // MARK: - Binary helpers

    private static func readUInt16LE(_ bytes: [UInt8], at offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func findEndOfCentralDirectory(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 22 else { return nil }
        let minOffset = max(0, bytes.count - 65_557)
        var i = bytes.count - 22
        while i >= minOffset {
            if bytes[i] == 0x50 && bytes[i + 1] == 0x4B && bytes[i + 2] == 0x05 && bytes[i + 3] == 0x06 {
                return i
            }
            i -= 1
        }
        return nil
    }
}

// MARK: - Dynamic C ABI bindings

/// Exact 64-bit arm64/x86_64 layout for `lzma_stream` (136 bytes).
private struct LZMAStream {
    var nextIn: UnsafePointer<UInt8>? = nil
    var availIn: Int = 0
    var totalIn: UInt64 = 0

    var nextOut: UnsafeMutablePointer<UInt8>? = nil
    var availOut: Int = 0
    var totalOut: UInt64 = 0

    var allocator: UnsafeRawPointer? = nil
    var internalState: UnsafeMutableRawPointer? = nil

    var reservedPtr1: UnsafeMutableRawPointer? = nil
    var reservedPtr2: UnsafeMutableRawPointer? = nil
    var reservedPtr3: UnsafeMutableRawPointer? = nil
    var reservedPtr4: UnsafeMutableRawPointer? = nil

    var seekPos: UInt64 = 0
    var reservedInt2: UInt64 = 0
    var reservedInt3: Int = 0
    var reservedInt4: Int = 0

    var reservedEnum1: Int32 = 0
    var reservedEnum2: Int32 = 0
}

private final class LibLZMA: @unchecked Sendable {
    typealias AloneDecoderFn = @convention(c) (UnsafeMutableRawPointer, UInt64) -> Int32
    typealias CodeFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Int32
    typealias EndFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    static let shared: LibLZMA? = LibLZMA()

    let loadedPath: String
    private let handle: UnsafeMutableRawPointer
    let aloneDecoder: AloneDecoderFn
    let code: CodeFn
    let end: EndFn

    private init?() {
        let path = "/usr/lib/liblzma.5.dylib"
        guard let h = dlopen(path, RTLD_LAZY) else { return nil }
        guard let sAlone = dlsym(h, "lzma_alone_decoder"),
              let sCode = dlsym(h, "lzma_code"),
              let sEnd = dlsym(h, "lzma_end") else {
            dlclose(h)
            return nil
        }
        self.handle = h
        self.loadedPath = path
        self.aloneDecoder = unsafeBitCast(sAlone, to: AloneDecoderFn.self)
        self.code = unsafeBitCast(sCode, to: CodeFn.self)
        self.end = unsafeBitCast(sEnd, to: EndFn.self)
    }
}

private final class LibZSTD: @unchecked Sendable {
    typealias DecompressFn = @convention(c) (UnsafeMutableRawPointer?, Int, UnsafeRawPointer?, Int) -> Int
    typealias IsErrorFn = @convention(c) (Int) -> UInt32
    typealias ErrorNameFn = @convention(c) (Int) -> UnsafePointer<CChar>?

    static let shared: LibZSTD? = LibZSTD()

    let loadedPath: String
    private let handle: UnsafeMutableRawPointer
    let decompress: DecompressFn
    let isError: IsErrorFn
    let errorName: ErrorNameFn

    private init?() {
        var candidates: [String] = []
        if let frameworks = Bundle.main.privateFrameworksURL {
            candidates.append(frameworks.appendingPathComponent("libzstd.1.dylib").path)
        }
        candidates.append("@executable_path/../Frameworks/libzstd.1.dylib")
        candidates.append("/opt/homebrew/lib/libzstd.1.dylib")
        candidates.append("/usr/local/lib/libzstd.1.dylib")

        for path in candidates {
            if let h = dlopen(path, RTLD_LAZY),
               let sDecompress = dlsym(h, "ZSTD_decompress"),
               let sIsError = dlsym(h, "ZSTD_isError"),
               let sErrorName = dlsym(h, "ZSTD_getErrorName") {
                self.handle = h
                self.loadedPath = path
                self.decompress = unsafeBitCast(sDecompress, to: DecompressFn.self)
                self.isError = unsafeBitCast(sIsError, to: IsErrorFn.self)
                self.errorName = unsafeBitCast(sErrorName, to: ErrorNameFn.self)
                return
            }
        }
        return nil
    }
}
