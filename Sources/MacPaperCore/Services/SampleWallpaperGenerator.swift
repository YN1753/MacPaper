import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum SampleGeneratorError: Error, LocalizedError, Sendable {
    case directoryCreationFailed(URL)
    case imageCreationFailed
    case pixelBufferCreationFailed
    case assetWriterFailed(String)
    case invalidGeneratedWallpaper(URL)

    public var errorDescription: String? {
        switch self {
        case .directoryCreationFailed(let url):
            return "Failed to create sample directory at \(url.path)"
        case .imageCreationFailed:
            return "Failed to render sample preview image."
        case .pixelBufferCreationFailed:
            return "Failed to allocate CVPixelBuffer for video generation."
        case .assetWriterFailed(let message):
            return "Video sample encoding failed: \(message)"
        case .invalidGeneratedWallpaper(let url):
            return "Generated sample pack is missing a valid project.json at \(url.path)"
        }
    }
}

public enum SampleWallpaperGenerator {
    /// Optional hook supplied by `MacPaperSceneEngine` (via app layer) so `MacPaperCore`
    /// never depends on `MacPaperSceneEngine`. The closure receives the `Samples` root directory
    /// and returns the created wallpaper directory URL containing `project.json`.
    public typealias SceneSampleBuilder = @Sendable (URL) throws -> URL

    public static let auroraClockFolderName = "aurora-clock-web"
    public static let siliconWaveFolderName = "silicon-wave-video"

    /// Generates all built-in sample wallpapers in `samplesRoot`.
    /// When `sceneSampleBuilder` is provided, also builds the Metal Scene sample pack (`apple-silicon-nebula`).
    public static func generateAllSamples(
        in samplesRoot: URL,
        sceneSampleBuilder: SceneSampleBuilder? = nil
    ) async throws -> [WallpaperItem] {
        try ensureDirectory(samplesRoot)

        var items: [WallpaperItem] = []

        if let sceneSampleBuilder {
            let sceneDirURL = try await Task.detached(priority: .userInitiated) {
                try sceneSampleBuilder(samplesRoot)
            }.value
            let sceneItem = try ProjectJSONParser.parseDirectory(sceneDirURL, source: .sample)
            items.append(sceneItem)
        }

        let webItem = try await Task.detached(priority: .userInitiated) {
            try generateAuroraClockWeb(in: samplesRoot)
        }.value
        items.append(webItem)

        let videoItem = try await generateSiliconWaveVideo(in: samplesRoot)
        items.append(videoItem)

        return items
    }

    /// Generates `aurora-clock-web`: an interactive HTML5 Canvas aurora borealis wallpaper
    /// with live clock, mouse ripples, and full `window.wallpaperPropertyListener` support.
    public static func generateAuroraClockWeb(in samplesRoot: URL) throws -> WallpaperItem {
        try ensureDirectory(samplesRoot)
        let folderURL = samplesRoot.appendingPathComponent(auroraClockFolderName, isDirectory: true)
        try ensureDirectory(folderURL)

        let htmlURL = folderURL.appendingPathComponent("index.html")
        try Data(auroraClockHTML.utf8).write(to: htmlURL, options: .atomic)

        let previewURL = folderURL.appendingPathComponent("preview.png")
        try renderAuroraPreviewImage(to: previewURL, width: 1280, height: 720)

        let projectJSON: [String: Any] = [
            "title": "Aurora Clock",
            "type": "web",
            "file": "index.html",
            "preview": "preview.png",
            "description": "Interactive HTML5 Canvas aurora borealis with live clock, mouse ripples, and customizable Wallpaper Engine properties.",
            "tags": ["Sample", "Web", "Clock", "Aurora", "Interactive"],
            "contentrating": "Everyone",
            "general": [
                "properties": [
                    "accent_color": [
                        "text": "Accent Color",
                        "type": "color",
                        "value": "0.2200 0.8500 0.7800",
                        "order": 1
                    ],
                    "show_24h": [
                        "text": "24-Hour Clock",
                        "type": "bool",
                        "value": true,
                        "order": 2
                    ],
                    "particle_density": [
                        "text": "Particle Density",
                        "type": "slider",
                        "value": 85,
                        "min": 20,
                        "max": 180,
                        "step": 5,
                        "order": 3
                    ]
                ]
            ]
        ]

        let projectURL = folderURL.appendingPathComponent("project.json")
        let projectData = try JSONSerialization.data(withJSONObject: projectJSON, options: [.prettyPrinted, .sortedKeys])
        try projectData.write(to: projectURL, options: .atomic)

        return try ProjectJSONParser.parseDirectory(folderURL, source: .sample)
    }

    /// Generates `silicon-wave-video`: a 6-second, 60fps, 1280x720 seamlessly looping H.264 `.mp4`
    /// rendered natively via `AVAssetWriter` + `CVPixelBuffer` + `CoreGraphics` on a background queue.
    public static func generateSiliconWaveVideo(
        in samplesRoot: URL,
        width: Int = 1280,
        height: Int = 720,
        fps: Int = 60,
        durationSeconds: Double = 6.0
    ) async throws -> WallpaperItem {
        try ensureDirectory(samplesRoot)
        let folderURL = samplesRoot.appendingPathComponent(siliconWaveFolderName, isDirectory: true)
        try ensureDirectory(folderURL)

        let videoURL = folderURL.appendingPathComponent("silicon-wave.mp4")
        let previewURL = folderURL.appendingPathComponent("preview.jpg")

        let fm = FileManager.default
        if fm.fileExists(atPath: videoURL.path) {
            try fm.removeItem(at: videoURL)
        }

        do {
            try await encodeWaveVideo(
                to: videoURL,
                previewURL: previewURL,
                width: width,
                height: height,
                fps: max(1, fps),
                durationSeconds: max(0.5, durationSeconds)
            )
        } catch {
            try? fm.removeItem(at: videoURL)
            try? fm.removeItem(at: previewURL)
            throw error
        }

        let projectJSON: [String: Any] = [
            "title": "Silicon Wave",
            "type": "video",
            "file": "silicon-wave.mp4",
            "preview": "preview.jpg",
            "description": "Seamlessly looping 60fps H.264 abstract gradient wave rendered natively with CoreGraphics and AVAssetWriter on Apple Silicon.",
            "tags": ["Sample", "Video", "Abstract", "Loop", "60FPS"],
            "contentrating": "Everyone"
        ]

        let projectURL = folderURL.appendingPathComponent("project.json")
        let projectData = try JSONSerialization.data(withJSONObject: projectJSON, options: [.prettyPrinted, .sortedKeys])
        try projectData.write(to: projectURL, options: .atomic)

        return try ProjectJSONParser.parseDirectory(folderURL, source: .sample)
    }

    /// Generates a JPEG preview thumbnail from a video file using `AVAssetImageGenerator`.
    public static func generateVideoThumbnail(
        from videoURL: URL,
        outputURL: URL,
        maxSize: CGSize = CGSize(width: 640, height: 360)
    ) async -> Bool {
        let asset = AVURLAsset(url: videoURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.5, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.5, preferredTimescale: 600)

        let targetTime: CMTime
        if let duration = try? await asset.load(.duration), duration.isNumeric && duration.seconds > 1.0 {
            targetTime = CMTime(seconds: min(duration.seconds * 0.15, 2.0), preferredTimescale: 600)
        } else {
            targetTime = .zero
        }

        do {
            let (cgImage, _) = try await generator.image(at: targetTime)
            return writeImage(cgImage, to: outputURL, type: .jpeg, quality: 0.85)
        } catch {
            return false
        }
    }

    // MARK: - Video Encoding (Background Queue)

    private final class VideoEncodeBox: @unchecked Sendable {
        let writer: AVAssetWriter
        let input: AVAssetWriterInput
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
        let colorSpace: CGColorSpace
        let totalFrames: Int
        let width: Int
        let height: Int
        let fps: Int
        let durationSeconds: Double
        let previewURL: URL
        var frameIndex: Int = 0
        var finished: Bool = false

        init(
            writer: AVAssetWriter,
            input: AVAssetWriterInput,
            adaptor: AVAssetWriterInputPixelBufferAdaptor,
            colorSpace: CGColorSpace,
            totalFrames: Int,
            width: Int,
            height: Int,
            fps: Int,
            durationSeconds: Double,
            previewURL: URL
        ) {
            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            self.colorSpace = colorSpace
            self.totalFrames = totalFrames
            self.width = width
            self.height = height
            self.fps = fps
            self.durationSeconds = durationSeconds
            self.previewURL = previewURL
        }
    }

    private static func encodeWaveVideo(
        to videoURL: URL,
        previewURL: URL,
        width: Int,
        height: Int,
        fps: Int,
        durationSeconds: Double
    ) async throws {
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: max(2_000_000, width * height * 6),
                AVVideoMaxKeyFrameIntervalKey: fps,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
        ]

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelAttributes
        )

        guard writer.canAdd(input) else {
            throw SampleGeneratorError.assetWriterFailed("Cannot add H.264 writer input.")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw SampleGeneratorError.assetWriterFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        let totalFrames = max(1, Int((durationSeconds * Double(fps)).rounded()))
        let box = VideoEncodeBox(
            writer: writer,
            input: input,
            adaptor: adaptor,
            colorSpace: CGColorSpaceCreateDeviceRGB(),
            totalFrames: totalFrames,
            width: width,
            height: height,
            fps: fps,
            durationSeconds: durationSeconds,
            previewURL: previewURL
        )

        let queue = DispatchQueue(label: "com.macpaper.sample-video-encoder", qos: .userInitiated)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            box.input.requestMediaDataWhenReady(on: queue) {
                while box.input.isReadyForMoreMediaData && !box.finished {
                    if box.frameIndex >= box.totalFrames {
                        box.finished = true
                        box.input.markAsFinished()
                        box.writer.finishWriting {
                            if box.writer.status == .completed {
                                continuation.resume()
                            } else {
                                let msg = box.writer.error?.localizedDescription ?? "status \(box.writer.status.rawValue)"
                                continuation.resume(throwing: SampleGeneratorError.assetWriterFailed(msg))
                            }
                        }
                        return
                    }

                    guard let pool = box.adaptor.pixelBufferPool else {
                        box.finished = true
                        box.input.markAsFinished()
                        box.writer.cancelWriting()
                        continuation.resume(throwing: SampleGeneratorError.pixelBufferCreationFailed)
                        return
                    }

                    var optionalBuffer: CVPixelBuffer?
                    let createStatus = CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optionalBuffer)
                    guard createStatus == kCVReturnSuccess, let pixelBuffer = optionalBuffer else {
                        box.finished = true
                        box.input.markAsFinished()
                        box.writer.cancelWriting()
                        continuation.resume(throwing: SampleGeneratorError.pixelBufferCreationFailed)
                        return
                    }

                    let phase = (Double(box.frameIndex) / Double(box.totalFrames)) * 2.0 * Double.pi
                    let capturePreview = (box.frameIndex == 0)

                    CVPixelBufferLockBaseAddress(pixelBuffer, [])
                    let drew = autoreleasepool { () -> Bool in
                        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
                            return false
                        }
                        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                        guard let ctx = CGContext(
                            data: baseAddress,
                            width: box.width,
                            height: box.height,
                            bitsPerComponent: 8,
                            bytesPerRow: bytesPerRow,
                            space: box.colorSpace,
                            bitmapInfo: bitmapInfo
                        ) else {
                            return false
                        }

                        drawSiliconWaveFrame(
                            in: ctx,
                            width: CGFloat(box.width),
                            height: CGFloat(box.height),
                            phase: phase,
                            colorSpace: box.colorSpace
                        )

                        if capturePreview, let previewCG = ctx.makeImage() {
                            _ = writeImage(previewCG, to: box.previewURL, type: .jpeg, quality: 0.88)
                        }
                        return true
                    }
                    CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

                    guard drew else {
                        box.finished = true
                        box.input.markAsFinished()
                        box.writer.cancelWriting()
                        continuation.resume(throwing: SampleGeneratorError.imageCreationFailed)
                        return
                    }

                    let presentationTime = CMTime(value: CMTimeValue(box.frameIndex), timescale: CMTimeScale(box.fps))
                    if !box.adaptor.append(pixelBuffer, withPresentationTime: presentationTime) {
                        box.finished = true
                        box.input.markAsFinished()
                        let msg = box.writer.error?.localizedDescription ?? "append pixel buffer failed"
                        box.writer.cancelWriting()
                        continuation.resume(throwing: SampleGeneratorError.assetWriterFailed(msg))
                        return
                    }

                    box.frameIndex += 1
                }
            }
        }
    }

    private static func drawSiliconWaveFrame(
        in ctx: CGContext,
        width: CGFloat,
        height: CGFloat,
        phase: Double,
        colorSpace: CGColorSpace
    ) {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)

        // Deep midnight background gradient
        let bgColors = [
            CGColor(colorSpace: colorSpace, components: [0.03, 0.04, 0.11, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.06, 0.05, 0.18, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.02, 0.06, 0.14, 1.0])!
        ] as CFArray
        if let bgGradient = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.52, 1.0]) {
            ctx.drawLinearGradient(
                bgGradient,
                start: CGPoint(x: 0, y: height),
                end: CGPoint(x: width, y: 0),
                options: []
            )
        }

        // Subtle drifting ambient orbs (seamlessly periodic with phase)
        drawGlowOrb(
            in: ctx,
            colorSpace: colorSpace,
            center: CGPoint(
                x: width * (0.28 + 0.08 * cos(phase)),
                y: height * (0.68 + 0.06 * sin(phase))
            ),
            radius: height * 0.65,
            colorComponents: [0.08, 0.72, 0.84, 0.24]
        )
        drawGlowOrb(
            in: ctx,
            colorSpace: colorSpace,
            center: CGPoint(
                x: width * (0.72 + 0.09 * sin(phase)),
                y: height * (0.42 + 0.07 * cos(phase))
            ),
            radius: height * 0.7,
            colorComponents: [0.58, 0.24, 0.92, 0.26]
        )
        drawGlowOrb(
            in: ctx,
            colorSpace: colorSpace,
            center: CGPoint(
                x: width * (0.50 + 0.12 * cos(phase + 2.1)),
                y: height * (0.24 + 0.06 * sin(phase + 1.2))
            ),
            radius: height * 0.52,
            colorComponents: [0.95, 0.30, 0.58, 0.18]
        )

        // Layered smooth wave ribbons
        let waveConfigs: [(baseY: CGFloat, amp: CGFloat, freq: Double, phaseShift: Double, speedMul: Double, topColor: [CGFloat], bottomColor: [CGFloat])] = [
            (0.46, 0.11, 1.5, 0.0, 1.0, [0.16, 0.88, 0.92, 0.30], [0.06, 0.24, 0.54, 0.08]),
            (0.38, 0.09, 2.0, 1.7, -1.0, [0.55, 0.34, 0.98, 0.36], [0.14, 0.08, 0.38, 0.12]),
            (0.28, 0.08, 2.5, 3.1, 2.0, [0.96, 0.36, 0.64, 0.32], [0.22, 0.06, 0.28, 0.14]),
            (0.19, 0.06, 3.0, 4.4, -1.0, [0.20, 0.94, 0.78, 0.42], [0.04, 0.12, 0.28, 0.30])
        ]

        let steps = 96
        for cfg in waveConfigs {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: 0, y: 0))

            var crestPoints: [CGPoint] = []
            crestPoints.reserveCapacity(steps + 1)

            for i in 0...steps {
                let u = Double(i) / Double(steps)
                let x = CGFloat(u) * width
                let angle1 = u * 2.0 * Double.pi * cfg.freq + phase * cfg.speedMul + cfg.phaseShift
                let angle2 = u * 2.0 * Double.pi * (cfg.freq * 0.5) - phase + cfg.phaseShift * 0.7
                let yOffset = (sin(angle1) * 0.68 + cos(angle2) * 0.32) * Double(cfg.amp)
                let y = (cfg.baseY + CGFloat(yOffset)) * height
                let pt = CGPoint(x: x, y: y)
                path.addLine(to: pt)
                crestPoints.append(pt)
            }

            path.addLine(to: CGPoint(x: width, y: 0))
            path.closeSubpath()

            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()

            let gradColors = [
                CGColor(colorSpace: colorSpace, components: cfg.topColor)!,
                CGColor(colorSpace: colorSpace, components: cfg.bottomColor)!
            ] as CFArray
            if let gradient = CGGradient(colorsSpace: colorSpace, colors: gradColors, locations: [0.0, 1.0]) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: height * (cfg.baseY + cfg.amp + 0.05)),
                    end: CGPoint(x: 0, y: 0),
                    options: []
                )
            }
            ctx.restoreGState()

            // Crisp luminous crest highlight
            ctx.saveGState()
            let crest = CGMutablePath()
            if let first = crestPoints.first {
                crest.move(to: first)
                for pt in crestPoints.dropFirst() {
                    crest.addLine(to: pt)
                }
            }
            ctx.addPath(crest)
            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [
                min(1.0, cfg.topColor[0] + 0.28),
                min(1.0, cfg.topColor[1] + 0.22),
                min(1.0, cfg.topColor[2] + 0.16),
                0.55
            ])!)
            ctx.setLineWidth(2.0)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // Subtle vignette to frame desktop icons
        let vignetteColors = [
            CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.0])!,
            CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.03, 0.36])!
        ] as CFArray
        if let vignette = CGGradient(colorsSpace: colorSpace, colors: vignetteColors, locations: [0.45, 1.0]) {
            ctx.drawRadialGradient(
                vignette,
                startCenter: CGPoint(x: rect.midX, y: rect.midY),
                startRadius: 0,
                endCenter: CGPoint(x: rect.midX, y: rect.midY),
                endRadius: max(width, height) * 0.62,
                options: [.drawsAfterEndLocation]
            )
        }
    }

    private static func drawGlowOrb(
        in ctx: CGContext,
        colorSpace: CGColorSpace,
        center: CGPoint,
        radius: CGFloat,
        colorComponents: [CGFloat]
    ) {
        let colors = [
            CGColor(colorSpace: colorSpace, components: colorComponents)!,
            CGColor(colorSpace: colorSpace, components: [colorComponents[0], colorComponents[1], colorComponents[2], 0.0])!
        ] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawRadialGradient(
                grad,
                startCenter: center,
                startRadius: 0,
                endCenter: center,
                endRadius: radius,
                options: []
            )
        }
    }

    // MARK: - Aurora Preview Rendering

    private static func renderAuroraPreviewImage(to outputURL: URL, width: Int, height: Int) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw SampleGeneratorError.imageCreationFailed
        }

        let w = CGFloat(width)
        let h = CGFloat(height)

        let bgColors = [
            CGColor(colorSpace: colorSpace, components: [0.01, 0.03, 0.08, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.03, 0.07, 0.16, 1.0])!,
            CGColor(colorSpace: colorSpace, components: [0.02, 0.04, 0.10, 1.0])!
        ] as CFArray
        if let bg = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0.0, 0.55, 1.0]) {
            ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])
        }

        // Aurora curtains
        drawGlowOrb(in: ctx, colorSpace: colorSpace, center: CGPoint(x: w * 0.30, y: h * 0.62), radius: h * 0.65, colorComponents: [0.16, 0.90, 0.72, 0.42])
        drawGlowOrb(in: ctx, colorSpace: colorSpace, center: CGPoint(x: w * 0.68, y: h * 0.56), radius: h * 0.70, colorComponents: [0.36, 0.52, 0.98, 0.38])
        drawGlowOrb(in: ctx, colorSpace: colorSpace, center: CGPoint(x: w * 0.52, y: h * 0.72), radius: h * 0.50, colorComponents: [0.68, 0.30, 0.92, 0.25])

        // Star speckles
        for i in 0..<70 {
            let sx = CGFloat((i * 197 + 43) % width)
            let sy = CGFloat((i * 131 + 89) % height)
            let r = CGFloat((i % 3) + 1) * 0.9
            let alpha = 0.28 + Double(i % 5) * 0.14
            ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.92, 0.97, 1.0, CGFloat(alpha)])!)
            ctx.fillEllipse(in: CGRect(x: sx, y: sy, width: r * 2, height: r * 2))
        }

        // Minimal clock glyph in preview using AppKit NSGraphicsContext
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let timeString: NSString = "09:41"
        let timeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 132, weight: .ultraLight),
            .foregroundColor: NSColor.white.withAlphaComponent(0.94)
        ]
        let timeSize = timeString.size(withAttributes: timeAttrs)
        timeString.draw(
            at: NSPoint(x: (w - timeSize.width) / 2.0, y: (h - timeSize.height) / 2.0 + 18),
            withAttributes: timeAttrs
        )

        let subtitle: NSString = "AURORA CLOCK · INTERACTIVE WEB"
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .medium),
            .foregroundColor: NSColor(calibratedRed: 0.48, green: 0.95, blue: 0.88, alpha: 0.86),
            .kern: 4.0
        ]
        let subSize = subtitle.size(withAttributes: subAttrs)
        subtitle.draw(
            at: NSPoint(x: (w - subSize.width) / 2.0, y: (h - timeSize.height) / 2.0 - 20),
            withAttributes: subAttrs
        )

        NSGraphicsContext.restoreGraphicsState()

        guard let cgImage = ctx.makeImage(), writeImage(cgImage, to: outputURL, type: .png, quality: 1.0) else {
            throw SampleGeneratorError.imageCreationFailed
        }
    }

    // MARK: - Helpers

    private static func ensureDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            do {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            } catch {
                throw SampleGeneratorError.directoryCreationFailed(url)
            }
        }
    }

    private static func writeImage(_ image: CGImage, to url: URL, type: UTType, quality: Double) -> Bool {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            return false
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality
        ]
        CGImageDestinationAddImage(dest, image, options as CFDictionary)
        return CGImageDestinationFinalize(dest)
    }

    private static let auroraClockHTML: String = """
    <!DOCTYPE html>
    <html lang="en">
    <head>
      <meta charset="utf-8" />
      <meta name="viewport" content="width=device-width, initial-scale=1.0" />
      <title>Aurora Clock</title>
      <style>
        * { box-sizing: border-box; margin: 0; padding: 0; }
        html, body {
          width: 100%;
          height: 100%;
          overflow: hidden;
          background: #040916;
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", sans-serif;
          user-select: none;
        }
        canvas {
          position: fixed;
          inset: 0;
          width: 100%;
          height: 100%;
          display: block;
        }
        .clock-wrap {
          position: fixed;
          inset: 0;
          display: flex;
          flex-direction: column;
          align-items: center;
          justify-content: center;
          pointer-events: none;
          text-align: center;
          color: rgba(255, 255, 255, 0.94);
          text-shadow: 0 8px 36px rgba(0, 0, 0, 0.45);
        }
        #time {
          font-size: clamp(64px, 12vw, 168px);
          font-weight: 200;
          letter-spacing: -0.03em;
          font-variant-numeric: tabular-nums;
          line-height: 1;
        }
        #date {
          margin-top: 14px;
          font-size: clamp(14px, 1.8vw, 24px);
          font-weight: 400;
          letter-spacing: 0.22em;
          text-transform: uppercase;
          color: rgba(180, 245, 238, 0.82);
        }
      </style>
    </head>
    <body>
      <canvas id="aurora"></canvas>
      <div class="clock-wrap">
        <div id="time">00:00</div>
        <div id="date">Loading…</div>
      </div>
      <script>
        (() => {
          const canvas = document.getElementById('aurora');
          const ctx = canvas.getContext('2d');
          const timeEl = document.getElementById('time');
          const dateEl = document.getElementById('date');

          const state = {
            accent: { r: 56, g: 217, b: 199 },
            show24h: true,
            particleDensity: 85,
            paused: false,
            fpsLimit: 60
          };

          let width = 0, height = 0, dpr = 1;
          let t = 0;
          let lastFrame = 0;
          let rafId = null;
          const ripples = [];
          const particles = [];

          function resize() {
            dpr = Math.min(window.devicePixelRatio || 1, 2);
            width = window.innerWidth;
            height = window.innerHeight;
            canvas.width = Math.floor(width * dpr);
            canvas.height = Math.floor(height * dpr);
            ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
            syncParticles();
          }

          function syncParticles() {
            const target = Math.max(10, Math.min(220, Math.round(state.particleDensity)));
            while (particles.length < target) {
              particles.push({
                x: Math.random() * (width || 1280),
                y: Math.random() * (height || 720),
                vx: (Math.random() - 0.5) * 0.25,
                vy: -0.15 - Math.random() * 0.35,
                size: 1 + Math.random() * 2.2,
                alpha: 0.2 + Math.random() * 0.55
              });
            }
            if (particles.length > target) {
              particles.length = target;
            }
          }

          function parseAccentColor(raw) {
            if (!raw || typeof raw !== 'string') return;
            const trimmed = raw.trim();
            if (trimmed.startsWith('#') && trimmed.length === 7) {
              const num = parseInt(trimmed.slice(1), 16);
              if (!Number.isNaN(num)) {
                state.accent = { r: (num >> 16) & 255, g: (num >> 8) & 255, b: num & 255 };
              }
            } else {
              const parts = trimmed.split(/[\\s,]+/).map(Number).filter(n => !Number.isNaN(n));
              if (parts.length >= 3) {
                const scale = Math.max(parts[0], parts[1], parts[2]) > 1 ? 1 : 255;
                state.accent = {
                  r: Math.max(0, Math.min(255, Math.round(parts[0] * scale))),
                  g: Math.max(0, Math.min(255, Math.round(parts[1] * scale))),
                  b: Math.max(0, Math.min(255, Math.round(parts[2] * scale)))
                };
              }
            }
            dateEl.style.color = `rgba(${Math.min(255, state.accent.r + 75)}, ${Math.min(255, state.accent.g + 60)}, ${Math.min(255, state.accent.b + 65)}, 0.88)`;
          }

          function updateClock() {
            const now = new Date();
            const opts = { hour: '2-digit', minute: '2-digit', hour12: !state.show24h };
            timeEl.textContent = now.toLocaleTimeString([], opts);
            dateEl.textContent = now.toLocaleDateString([], { weekday: 'long', month: 'long', day: 'numeric' });
          }

          function drawAurora(dt) {
            t += dt * 0.45;
            const { r, g, b } = state.accent;

            const bg = ctx.createLinearGradient(0, 0, 0, height);
            bg.addColorStop(0, '#020612');
            bg.addColorStop(0.55, '#071127');
            bg.addColorStop(1, '#040917');
            ctx.fillStyle = bg;
            ctx.fillRect(0, 0, width, height);

            // Soft aurora ribbons
            ctx.save();
            ctx.globalCompositeOperation = 'screen';
            for (let i = 0; i < 4; i++) {
              const bandY = height * (0.30 + i * 0.12) + Math.sin(t * 0.9 + i * 1.4) * 38;
              const grad = ctx.createLinearGradient(0, bandY - 190, 0, bandY + 190);
              const shiftR = Math.min(255, Math.max(0, r + (i % 2 === 0 ? 0 : 75)));
              const shiftG = Math.min(255, Math.max(0, g + (i % 2 === 0 ? 0 : -55)));
              const shiftB = Math.min(255, Math.max(0, b + (i % 2 === 0 ? 25 : 60)));
              grad.addColorStop(0, `rgba(${shiftR}, ${shiftG}, ${shiftB}, 0)`);
              grad.addColorStop(0.5, `rgba(${shiftR}, ${shiftG}, ${shiftB}, ${0.18 - i * 0.025})`);
              grad.addColorStop(1, `rgba(${shiftR}, ${shiftG}, ${shiftB}, 0)`);

              ctx.fillStyle = grad;
              ctx.beginPath();
              ctx.moveTo(0, height);
              for (let x = 0; x <= width + 40; x += 40) {
                const wave = Math.sin(x * 0.0032 + t * (1.0 + i * 0.22) + i * 1.7) * 65
                           + Math.cos(x * 0.0018 - t * 0.65 + i) * 35;
                ctx.lineTo(x, bandY + wave);
              }
              ctx.lineTo(width, height);
              ctx.closePath();
              ctx.fill();
            }

            // Mouse ripples
            for (let i = ripples.length - 1; i >= 0; i--) {
              const rp = ripples[i];
              rp.radius += dt * 190;
              rp.alpha -= dt * 0.65;
              if (rp.alpha <= 0) {
                ripples.splice(i, 1);
                continue;
              }
              ctx.strokeStyle = `rgba(${r}, ${g}, ${b}, ${rp.alpha.toFixed(3)})`;
              ctx.lineWidth = 2;
              ctx.beginPath();
              ctx.arc(rp.x, rp.y, rp.radius, 0, Math.PI * 2);
              ctx.stroke();
            }

            // Floating star particles
            for (let i = 0; i < particles.length; i++) {
              const p = particles[i];
              p.x += p.vx;
              p.y += p.vy;
              if (p.y < -8) { p.y = height + 8; p.x = Math.random() * width; }
              if (p.x < -8) p.x = width + 8;
              if (p.x > width + 8) p.x = -8;
              ctx.fillStyle = `rgba(235, 250, 255, ${p.alpha})`;
              ctx.beginPath();
              ctx.arc(p.x, p.y, p.size, 0, Math.PI * 2);
              ctx.fill();
            }
            ctx.restore();
          }

          function loop(now) {
            if (state.paused) {
              rafId = null;
              return;
            }
            const minDelta = 1000 / Math.max(10, state.fpsLimit || 60);
            if (!lastFrame || now - lastFrame >= minDelta) {
              const dt = lastFrame ? Math.min(0.05, (now - lastFrame) / 1000) : 0.016;
              lastFrame = now;
              drawAurora(dt);
            }
            rafId = requestAnimationFrame(loop);
          }

          function startLoop() {
            if (!state.paused && rafId === null) {
              lastFrame = 0;
              rafId = requestAnimationFrame(loop);
            }
          }

          let lastRippleAt = 0;
          window.addEventListener('mousemove', (ev) => {
            const now = performance.now();
            if (now - lastRippleAt > 55 && ripples.length < 18) {
              ripples.push({ x: ev.clientX, y: ev.clientY, radius: 6, alpha: 0.45 });
              lastRippleAt = now;
            }
          }, { passive: true });

          window.addEventListener('resize', resize);

          // Wallpaper Engine compatible property listener
          window.wallpaperPropertyListener = {
            applyUserProperties(props) {
              if (!props) return;
              if (props.accent_color && props.accent_color.value !== undefined) {
                parseAccentColor(props.accent_color.value);
              }
              if (props.show_24h && props.show_24h.value !== undefined) {
                state.show24h = Boolean(props.show_24h.value);
                updateClock();
              }
              if (props.particle_density && props.particle_density.value !== undefined) {
                state.particleDensity = Number(props.particle_density.value) || 85;
                syncParticles();
              }
            },
            applyGeneralProperties(props) {
              if (props && props.fps) {
                state.fpsLimit = Number(props.fps) || 60;
              }
            },
            setPaused(isPaused) {
              state.paused = Boolean(isPaused);
              if (state.paused && rafId !== null) {
                cancelAnimationFrame(rafId);
                rafId = null;
              } else {
                startLoop();
              }
            }
          };

          resize();
          updateClock();
          setInterval(updateClock, 1000);
          startLoop();
        })();
      </script>
    </body>
    </html>
    """
}
