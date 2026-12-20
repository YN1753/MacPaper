import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import ImageIO
import Metal
import simd

/// Cached GPU texture paired with original `.tex` metadata for padding UV scaling,
/// sampler flags, and animated sprite sheet frame selection.
public struct CachedTextureInfo {
    public let texture: MTLTexture
    public let textureWidth: Int
    public let textureHeight: Int
    public let imageWidth: Int
    public let imageHeight: Int
    public let flags: TEXFlags
    public let spriteSheet: TEXSpriteSheet?
    public let uvScale: SIMD2<Float>

    public init(
        texture: MTLTexture,
        textureWidth: Int,
        textureHeight: Int,
        imageWidth: Int,
        imageHeight: Int,
        flags: TEXFlags = [],
        spriteSheet: TEXSpriteSheet? = nil
    ) {
        self.texture = texture
        self.textureWidth = textureWidth
        self.textureHeight = textureHeight
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.flags = flags
        self.spriteSheet = spriteSheet
        let sx = (textureWidth > 0 && imageWidth > 0 && imageWidth < textureWidth)
            ? Float(imageWidth) / Float(textureWidth)
            : 1.0
        let sy = (textureHeight > 0 && imageHeight > 0 && imageHeight < textureHeight)
            ? Float(imageHeight) / Float(textureHeight)
            : 1.0
        self.uvScale = SIMD2<Float>(min(max(sx, 0.0001), 1.0), min(max(sy, 0.0001), 1.0))
    }
}

/// Manages looping embedded scene background music (`sounds/*` inside `scene.pkg`).
public final class SceneAudioPlayer {
    private let player: AVAudioPlayer
    private let baseVolume: Float
    private let startSilent: Bool
    private var tempFileURL: URL?

    public init?(data: Data, fileExtension: String, volume: Float = 1.0, loop: Bool = true, startSilent: Bool = false) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperSceneAudioCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let ext = fileExtension.isEmpty ? "mp3" : fileExtension
        let url = tempDir.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url, options: .atomic)
            let p = try AVAudioPlayer(contentsOf: url)
            p.numberOfLoops = loop ? -1 : 0
            p.volume = 0
            p.prepareToPlay()
            self.player = p
            self.baseVolume = min(max(volume, 0), 1)
            self.startSilent = startSilent
            self.tempFileURL = url
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    public func updateAudio(masterVolume: Double, muted: Bool, paused: Bool) {
        let effective = (muted || startSilent) ? Float(0) : Float(min(max(masterVolume, 0), 1)) * baseVolume
        player.volume = effective
        if paused || muted {
            if player.isPlaying { player.pause() }
        } else if effective > 0.001 {
            if !player.isPlaying { player.play() }
        }
    }

    public func teardown() {
        player.stop()
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            tempFileURL = nil
        }
    }

    deinit {
        teardown()
    }
}

/// Manages a looping AVPlayer + AVPlayerItemVideoOutput + CVMetalTextureCache
/// for embedded MP4 video textures inside Wallpaper Engine scenes.
public final class DynamicVideoTexture {
    private let player: AVPlayer
    private let output: AVPlayerItemVideoOutput
    private var textureCache: CVMetalTextureCache?
    private var loopObserver: NSObjectProtocol?
    private var tempFileURL: URL?
    private var currentTexture: MTLTexture?

    public init?(device: MTLDevice, videoData: Data, fileExtension: String = "mp4") {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperSceneVideoCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let url = tempDir.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
        do {
            try videoData.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        self.tempFileURL = url

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let videoOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: attrs)
        item.add(videoOutput)

        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.isMuted = true
        avPlayer.actionAtItemEnd = .none

        self.player = avPlayer
        self.output = videoOutput

        self.loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak avPlayer] _ in
            avPlayer?.seek(to: .zero)
            avPlayer?.play()
        }

        avPlayer.play()
    }

    public func currentFrameTexture() -> MTLTexture? {
        guard let cache = textureCache else { return currentTexture }
        let hostTime = CACurrentMediaTime()
        let itemTime = output.itemTime(forHostTime: hostTime)
        if output.hasNewPixelBuffer(forItemTime: itemTime),
           let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            var cvTex: CVMetalTexture?
            let status = CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault,
                cache,
                pixelBuffer,
                nil,
                .bgra8Unorm,
                width,
                height,
                0,
                &cvTex
            )
            if status == kCVReturnSuccess, let cvTex, let metalTex = CVMetalTextureGetTexture(cvTex) {
                currentTexture = metalTex
            }
        }
        return currentTexture
    }

    public func setPaused(_ paused: Bool) {
        if paused {
            player.pause()
        } else {
            player.play()
        }
    }

    public func teardown() {
        player.pause()
        if let observer = loopObserver {
            NotificationCenter.default.removeObserver(observer)
            loopObserver = nil
        }
        if let url = tempFileURL {
            try? FileManager.default.removeItem(at: url)
            tempFileURL = nil
        }
        currentTexture = nil
        textureCache = nil
    }

    deinit {
        teardown()
    }
}

/// GPU texture cache tuned for Apple Silicon Unified Memory (`storageModeShared`)
/// with native hardware BC1/BC2/BC3 support, CGImageSource decoding, dynamic MP4
/// video textures, and CoreText text-layer rasterization.
public final class TextureCache {
    public let device: MTLDevice
    public let fallbackWhiteTexture: MTLTexture?
    public let defaultParticleTexture: MTLTexture?

    private let lock = NSLock()
    private var staticTextures: [String: CachedTextureInfo] = [:]
    private var videoTextures: [String: DynamicVideoTexture] = [:]
    private var textTextureCache: [String: (key: String, texture: MTLTexture)] = [:]

    public init(device: MTLDevice) {
        self.device = device
        self.fallbackWhiteTexture = Self.makeSolidTexture(device: device, r: 255, g: 255, b: 255, a: 255)
        self.defaultParticleTexture = Self.makeRadialGlowTexture(device: device, size: 64)
    }

    public func texture(forPath path: String, in document: SceneDocument) -> MTLTexture? {
        textureInfo(forPath: path, in: document)?.texture
    }

    public func textureInfo(forPath path: String, in document: SceneDocument) -> CachedTextureInfo? {
        let normalizedKey = PKGArchive.normalizePath(path)

        lock.lock()
        if let video = videoTextures[normalizedKey] {
            let tex = video.currentFrameTexture() ?? fallbackWhiteTexture
            lock.unlock()
            guard let tex else { return nil }
            return CachedTextureInfo(texture: tex, textureWidth: tex.width, textureHeight: tex.height, imageWidth: tex.width, imageHeight: tex.height, flags: .clampUVs)
        }
        if let cached = staticTextures[normalizedKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        // Try exact path, then with `materials/` prefix and `.tex` extension
        let candidates = buildCandidatePaths(for: path)
        for candidate in candidates {
            if let data = document.readAsset(path: candidate) {
                if candidate.lowercased().hasSuffix(".tex") || Self.isTEXData(data) {
                    if let texImage = try? TEXImage(data: data) {
                        if texImage.isVideoMP4, let mp4Data = texImage.primaryMipmap?.data {
                            if let dyn = DynamicVideoTexture(device: device, videoData: mp4Data) {
                                lock.lock()
                                videoTextures[normalizedKey] = dyn
                                let tex = dyn.currentFrameTexture() ?? fallbackWhiteTexture
                                lock.unlock()
                                guard let tex else { return nil }
                                return CachedTextureInfo(texture: tex, textureWidth: tex.width, textureHeight: tex.height, imageWidth: tex.width, imageHeight: tex.height, flags: texImage.flags)
                            }
                        }
                        if let metalTex = uploadTEXImage(texImage) {
                            let actualTexW = metalTex.width
                            let actualTexH = metalTex.height
                            let effectiveImgW = (texImage.imageWidth > 0 && texImage.imageWidth <= actualTexW) ? texImage.imageWidth : actualTexW
                            let effectiveImgH = (texImage.imageHeight > 0 && texImage.imageHeight <= actualTexH) ? texImage.imageHeight : actualTexH
                            let info = CachedTextureInfo(
                                texture: metalTex,
                                textureWidth: actualTexW,
                                textureHeight: actualTexH,
                                imageWidth: effectiveImgW,
                                imageHeight: effectiveImgH,
                                flags: texImage.flags,
                                spriteSheet: texImage.spriteSheet
                            )
                            lock.lock()
                            staticTextures[normalizedKey] = info
                            lock.unlock()
                            return info
                        }
                    }
                } else if candidate.lowercased().hasSuffix(".mp4") || candidate.lowercased().hasSuffix(".mov") {
                    if let dyn = DynamicVideoTexture(device: device, videoData: data, fileExtension: URL(fileURLWithPath: candidate).pathExtension) {
                        lock.lock()
                        videoTextures[normalizedKey] = dyn
                        let tex = dyn.currentFrameTexture() ?? fallbackWhiteTexture
                        lock.unlock()
                        guard let tex else { return nil }
                        return CachedTextureInfo(texture: tex, textureWidth: tex.width, textureHeight: tex.height, imageWidth: tex.width, imageHeight: tex.height, flags: .clampUVs)
                    }
                } else if let metalTex = uploadEncodedImage(data: data) {
                    let info = CachedTextureInfo(
                        texture: metalTex,
                        textureWidth: metalTex.width,
                        textureHeight: metalTex.height,
                        imageWidth: metalTex.width,
                        imageHeight: metalTex.height,
                        flags: .clampUVs
                    )
                    lock.lock()
                    staticTextures[normalizedKey] = info
                    lock.unlock()
                    return info
                }
            }
        }
        return nil
    }

    /// Uploads a parsed `TEXImage` to a Metal texture using Unified Memory (`storageModeShared`)
    /// and native hardware BC1/BC2/BC3 formats when supported by the GPU.
    public func uploadTEXImage(_ texImage: TEXImage) -> MTLTexture? {
        guard let mip = texImage.primaryMipmap else { return nil }

        switch texImage.payloadKind {
        case .png, .jpeg, .bmp, .gif, .webp:
            return uploadEncodedImage(data: mip.data)
        case .mp4:
            return nil
        case .rawPixels, .unknown:
            break
        }

        let width = max(1, mip.width)
        let height = max(1, mip.height)

        switch texImage.format {
        case .rgba8888:
            let expected = width * height * 4
            guard mip.data.count >= expected else { return nil }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderRead]
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            mip.data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4
                )
            }
            return texture

        case .rg88:
            let expected = width * height * 2
            guard mip.data.count >= expected else { return nil }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderRead]
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            mip.data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 2
                )
            }
            return texture

        case .r8:
            let expected = width * height
            guard mip.data.count >= expected else { return nil }
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
            desc.storageMode = .shared
            desc.usage = [.shaderRead]
            guard let texture = device.makeTexture(descriptor: desc) else { return nil }
            mip.data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width
                )
            }
            return texture

        case .dxt1, .dxt3, .dxt5:
            let blockSize = (texImage.format == .dxt1) ? 8 : 16
            let blocksWide = max(1, (width + 3) / 4)
            let blocksHigh = max(1, (height + 3) / 4)
            let bytesPerRow = blocksWide * blockSize
            let required = bytesPerRow * blocksHigh
            guard mip.data.count >= required else { return nil }

            if device.supportsBCTextureCompression {
                let pixelFormat: MTLPixelFormat
                switch texImage.format {
                case .dxt1: pixelFormat = .bc1_rgba
                case .dxt3: pixelFormat = .bc2_rgba
                case .dxt5: pixelFormat = .bc3_rgba
                default: return nil
                }
                let alignedW = max(4, blocksWide * 4)
                let alignedH = max(4, blocksHigh * 4)
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: pixelFormat, width: alignedW, height: alignedH, mipmapped: false)
                desc.storageMode = .shared
                desc.usage = [.shaderRead]
                guard let texture = device.makeTexture(descriptor: desc) else { return nil }
                mip.data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    texture.replace(
                        region: MTLRegionMake2D(0, 0, alignedW, alignedH),
                        mipmapLevel: 0,
                        withBytes: base,
                        bytesPerRow: bytesPerRow
                    )
                }
                return texture
            }
            // Fallback software decode to RGBA8888 if hardware BC is unavailable
            return uploadEncodedRGBAFallback(width: width, height: height, bcFormat: texImage.format, data: mip.data)

        case .unknown:
            return nil
        }
    }

    public func uploadEncodedImage(data: Data) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return uploadCGImage(cgImage)
    }

    public func uploadCGImage(_ cgImage: CGImage) -> MTLTexture? {
        let width = max(1, cgImage.width)
        let height = max(1, cgImage.height)
        let bytesPerRow = width * 4
        var rgba = Data(count: height * bytesPerRow)

        let success = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            guard let ctx = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else {
                return false
            }
            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        guard success else { return nil }

        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: bytesPerRow
            )
        }
        return texture
    }

    /// Renders a text layer (or live clock) into a cached `MTLTexture` using CoreText + CGContext.
    public func textureForText(
        layerID: String,
        text: String,
        fontName: String,
        fontSize: CGFloat,
        color: SIMD3<Float>,
        canvasSize: CGSize
    ) -> MTLTexture? {
        let key = "\(text)|\(fontName)|\(Int(fontSize))|\(Int(color.x * 255))_\(Int(color.y * 255))_\(Int(color.z * 255))|\(Int(canvasSize.width))x\(Int(canvasSize.height))"
        lock.lock()
        if let cached = textTextureCache[layerID], cached.key == key {
            lock.unlock()
            return cached.texture
        }
        lock.unlock()

        let width = max(64, min(2048, Int(canvasSize.width)))
        let height = max(32, min(1024, Int(canvasSize.height)))
        let bytesPerRow = width * 4
        var buffer = Data(count: height * bytesPerRow)

        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            guard let ctx = CGContext(
                data: base,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else {
                return false
            }

            ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))

            let baseFont = NSFont(name: fontName, size: fontSize)
                ?? NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .ultraLight)
            let ctFont = baseFont as CTFont
            let nsColor = NSColor(
                red: CGFloat(color.x),
                green: CGFloat(color.y),
                blue: CGFloat(color.z),
                alpha: 1.0
            )
            let attrs: [NSAttributedString.Key: Any] = [
                .font: ctFont,
                .foregroundColor: nsColor,
                .kern: NSNumber(value: Double(fontSize * 0.04))
            ]
            let attrString = NSAttributedString(string: text, attributes: attrs)
            let line = CTLineCreateWithAttributedString(attrString)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            let x = (CGFloat(width) - lineWidth) * 0.5
            let y = (CGFloat(height) - (ascent - descent)) * 0.5

            ctx.saveGState()
            ctx.setShadow(
                offset: CGSize(width: 0, height: -4),
                blur: 24,
                color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.45)
            )
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
            return true
        }

        guard drawn else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: bytesPerRow
            )
        }
        lock.lock()
        textTextureCache[layerID] = (key: key, texture: texture)
        lock.unlock()
        return texture
    }

    public func setPaused(_ paused: Bool) {
        lock.lock()
        let videos = Array(videoTextures.values)
        lock.unlock()
        for video in videos {
            video.setPaused(paused)
        }
    }

    public func teardown() {
        lock.lock()
        let videos = Array(videoTextures.values)
        videoTextures.removeAll()
        staticTextures.removeAll()
        textTextureCache.removeAll()
        lock.unlock()
        for video in videos {
            video.teardown()
        }
    }

    // MARK: - Helpers

    private func buildCandidatePaths(for path: String) -> [String] {
        let cleaned = path.replacingOccurrences(of: "\\", with: "/")
        var candidates: [String] = [cleaned]
        if !cleaned.lowercased().hasSuffix(".tex") &&
            !cleaned.lowercased().hasSuffix(".png") &&
            !cleaned.lowercased().hasSuffix(".jpg") &&
            !cleaned.lowercased().hasSuffix(".jpeg") &&
            !cleaned.lowercased().hasSuffix(".mp4") {
            candidates.append("\(cleaned).tex")
            candidates.append("materials/\(cleaned).tex")
        }
        if !cleaned.lowercased().hasPrefix("materials/") {
            candidates.append("materials/\(cleaned)")
        }
        return candidates
    }

    private static func isTEXData(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let b = data.startIndex
        return data[b] == 0x54 && data[b + 1] == 0x45 && data[b + 2] == 0x58 && data[b + 3] == 0x56 // "TEXV"
    }

    private static func makeSolidTexture(device: MTLDevice, r: UInt8, g: UInt8, b: UInt8, a: UInt8) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        var pixel: [UInt8] = [r, g, b, a]
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 4)
        return tex
    }

    private static func makeRadialGlowTexture(device: MTLDevice, size: Int) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: size, height: size, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let tex = device.makeTexture(descriptor: desc) else { return nil }
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let center = Float(size - 1) * 0.5
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Float(x) - center) / center
                let dy = (Float(y) - center) / center
                let dist = sqrt(dx * dx + dy * dy)
                let falloff = max(0, 1.0 - dist)
                let intensity = falloff * falloff
                let val = UInt8(min(255, max(0, Int(intensity * 255))))
                let idx = (y * size + x) * 4
                pixels[idx] = 255
                pixels[idx + 1] = 255
                pixels[idx + 2] = 255
                pixels[idx + 3] = val
            }
        }
        pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            tex.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: base, bytesPerRow: size * 4)
        }
        return tex
    }

    private func uploadEncodedRGBAFallback(width: Int, height: Int, bcFormat: TEXFormat, data: Data) -> MTLTexture? {
        // Minimal BC1/BC2/BC3 placeholder fallback if hardware BC were absent
        let decoded = [UInt8](repeating: 255, count: width * height * 4)
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        desc.storageMode = .shared
        desc.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: desc) else { return nil }
        decoded.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4
            )
        }
        return texture
    }
}
