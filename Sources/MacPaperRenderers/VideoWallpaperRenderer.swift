import AppKit
import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import MacPaperCore
import QuartzCore
import WebKit

private final class VideoCleanupBox: @unchecked Sendable {
    var player: AVQueuePlayer?
    var looper: AVPlayerLooper?
    var observations: [NSKeyValueObservation] = []

    func invalidate() {
        for obs in observations {
            obs.invalidate()
        }
        observations.removeAll()
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player?.removeAllItems()
        player = nil
    }

    deinit {
        invalidate()
    }
}

@MainActor
public final class VideoWallpaperRenderer: NSObject, WallpaperRenderer {
    public let view: NSView
    public var onVideoDidEnd: (() -> Void)?
    public var onPlaybackFailed: ((String) -> Void)?

    private let hostView: VideoLayerHostView
    private let asset: AVURLAsset
    private let player: AVQueuePlayer
    private let playerLayer: AVPlayerLayer
    private let cleanupBox = VideoCleanupBox()
    private var lastLoopCount: Int = 0
    private var nominalFPS: Double = 30.0
    private var naturalVideoSize: CGSize = .zero

    private var isPaused: Bool = false
    private var isMuted: Bool = true
    private var volume: Double = 0.0
    private var playbackRate: Double = 1.0
    private var fpsLimit: Int = 60
    private var fillMode: FillMode = .fill
    private var brightness: Double = 0.0
    private var contrast: Double = 1.0
    private var saturation: Double = 1.0
    private var isTornDown: Bool = false
    private var didReportFailure: Bool = false

    private var cachedSnapshot: NSImage?
    private var isSnapshotInFlight: Bool = false

    public static func isWebM(url: URL) -> Bool {
        url.pathExtension.lowercased() == "webm"
    }

    public var currentFPS: Double {
        guard !isPaused, !isTornDown, !didReportFailure else { return 0 }
        let effectiveRate = max(0.1, playbackRate)
        let raw = nominalFPS * effectiveRate
        if fpsLimit > 0 {
            return min(raw, Double(fpsLimit))
        }
        return raw
    }

    public init(
        videoURL: URL,
        fillMode: FillMode = .fill,
        volume: Double = 0.0,
        muted: Bool = true,
        paused: Bool = false,
        playbackRate: Double = 1.0,
        fpsLimit: Int = 60
    ) {
        self.fillMode = fillMode
        self.volume = Self.clampVolume(volume)
        self.isMuted = muted
        self.isPaused = paused
        self.playbackRate = Self.clampRate(playbackRate)
        self.fpsLimit = fpsLimit

        let options: [String: Any] = [
            AVURLAssetPreferPreciseDurationAndTimingKey: false
        ]
        self.asset = AVURLAsset(url: videoURL, options: options)

        let templateItem = AVPlayerItem(asset: self.asset)
        templateItem.preferredForwardBufferDuration = 2.0

        let queuePlayer = AVQueuePlayer()
        queuePlayer.actionAtItemEnd = .none
        queuePlayer.preventsDisplaySleepDuringVideoPlayback = false
        queuePlayer.automaticallyWaitsToMinimizeStalling = false
        queuePlayer.isMuted = muted
        queuePlayer.volume = Float(Self.clampVolume(volume))
        queuePlayer.defaultRate = Float(Self.clampRate(playbackRate))
        self.player = queuePlayer

        let layer = AVPlayerLayer(player: queuePlayer)
        layer.backgroundColor = NSColor.black.cgColor
        layer.videoGravity = Self.videoGravity(for: fillMode)
        self.playerLayer = layer

        let host = VideoLayerHostView(playerLayer: layer, fillMode: fillMode)
        self.hostView = host
        self.view = host

        super.init()

        let playerLooper = AVPlayerLooper(player: queuePlayer, templateItem: templateItem)
        self.lastLoopCount = playerLooper.loopCount
        cleanupBox.player = queuePlayer
        cleanupBox.looper = playerLooper

        let loopObs = playerLooper.observe(\.loopCount, options: [.new]) { [weak self] looper, _ in
            let newCount = looper.loopCount
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                if newCount > self.lastLoopCount {
                    self.lastLoopCount = newCount
                    self.onVideoDidEnd?()
                }
            }
        }
        cleanupBox.observations.append(loopObs)

        let looperStatusObs = playerLooper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
            let status = looper.status
            let errText = looper.error?.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else { return }
                if status == .failed {
                    self.reportFailure(errText ?? "AVPlayerLooper failed to play \(videoURL.lastPathComponent).")
                }
            }
        }
        cleanupBox.observations.append(looperStatusObs)

        let itemObs = queuePlayer.observe(\.currentItem, options: [.initial, .new]) { [weak self] qPlayer, _ in
            guard let item = qPlayer.currentItem else { return }
            let statusObs = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
                let status = observedItem.status
                let errText = observedItem.error?.localizedDescription
                Task { @MainActor [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if status == .failed {
                        self.reportFailure(errText ?? "Failed to decode video \(videoURL.lastPathComponent).")
                    }
                }
            }
            Task { @MainActor [weak self] in
                self?.cleanupBox.observations.append(statusObs)
            }
        }
        cleanupBox.observations.append(itemObs)

        Task { [weak self] in
            await self?.loadVideoTrackMetadata(videoURL: videoURL)
        }

        if !paused {
            queuePlayer.playImmediately(atRate: Float(self.playbackRate))
        }
    }

    public func setPaused(_ paused: Bool) {
        guard !isTornDown else { return }
        isPaused = paused
        if paused {
            player.pause()
        } else {
            player.playImmediately(atRate: Float(playbackRate))
        }
    }

    public func setFPSLimit(_ fps: Int) {
        guard !isTornDown, fps > 0 else { return }
        fpsLimit = fps
    }

    public func setVolume(_ volume: Double) {
        let clamped = Self.clampVolume(volume)
        self.volume = clamped
        player.volume = Float(clamped)
    }

    public func setMuted(_ muted: Bool) {
        self.isMuted = muted
        player.isMuted = muted
    }

    public func setPlaybackRate(_ rate: Double) {
        let clamped = Self.clampRate(rate)
        playbackRate = clamped
        player.defaultRate = Float(clamped)
        if !isPaused && !isTornDown {
            player.rate = Float(clamped)
        }
    }

    public func setFillMode(_ mode: FillMode) {
        fillMode = mode
        hostView.updateFillMode(mode, naturalSize: naturalVideoSize)
    }

    public func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        applyColorControlsIfNeeded()
    }

    public func applyProperties(_ properties: [String: WallpaperPropertyValue]) {
        _ = properties
    }

    public func updateMouseLocation(normalized point: CGPoint) {
        _ = point
    }

    public func captureSnapshot() -> NSImage? {
        guard !isTornDown else { return cachedSnapshot }
        refreshSnapshotInBackground()
        return cachedSnapshot
    }

    public func captureSnapshotAsync(completion: @escaping @MainActor (NSImage?) -> Void) {
        guard !isTornDown else {
            completion(cachedSnapshot)
            return
        }
        let targetTime = player.currentTime()
        let timeToUse = (targetTime.isValid && targetTime.isNumeric) ? targetTime : .zero
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1920, height: 1080)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        generator.generateCGImageAsynchronously(for: timeToUse) { [weak self] cgImage, _, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown else {
                    completion(nil)
                    return
                }
                if let cgImage {
                    let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                    self.cachedSnapshot = image
                    completion(image)
                } else {
                    completion(self.cachedSnapshot)
                }
            }
        }
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        onVideoDidEnd = nil
        onPlaybackFailed = nil
        cleanupBox.invalidate()
        playerLayer.player = nil
        playerLayer.filters = nil
        hostView.layer?.filters = nil
        cachedSnapshot = nil
    }

    private func reportFailure(_ message: String) {
        guard !didReportFailure, !isTornDown else { return }
        didReportFailure = true
        onPlaybackFailed?(message)
    }

    private func refreshSnapshotInBackground() {
        guard !isSnapshotInFlight else { return }
        isSnapshotInFlight = true
        captureSnapshotAsync { [weak self] _ in
            self?.isSnapshotInFlight = false
        }
    }

    private func loadVideoTrackMetadata(videoURL: URL) async {
        do {
            let playable = try await asset.load(.isPlayable)
            guard !isTornDown else { return }
            if !playable {
                reportFailure("Video format is not playable by AVFoundation: \(videoURL.lastPathComponent)")
                return
            }

            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else {
                reportFailure("No video track found in \(videoURL.lastPathComponent)")
                return
            }
            let nominal = try await track.load(.nominalFrameRate)
            let size = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let transformed = size.applying(transform)
            let resolvedSize = CGSize(width: abs(transformed.width), height: abs(transformed.height))
            guard !isTornDown else { return }
            if nominal > 0 {
                nominalFPS = Double(nominal)
            }
            if resolvedSize.width > 0 && resolvedSize.height > 0 {
                naturalVideoSize = resolvedSize
                hostView.updateFillMode(fillMode, naturalSize: resolvedSize)
            }
            refreshSnapshotInBackground()
        } catch {
            guard !isTornDown else { return }
            reportFailure("Failed to load video metadata for \(videoURL.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private func applyColorControlsIfNeeded() {
        guard !isTornDown else { return }
        if Self.isNeutralColorAdjustment(brightness: brightness, contrast: contrast, saturation: saturation) {
            playerLayer.filters = nil
            hostView.layerUsesCoreImageFilters = false
            return
        }

        hostView.layerUsesCoreImageFilters = true
        let filter: CIFilter
        if let existing = playerLayer.filters?.first(where: { ($0 as? CIFilter)?.name == "macpaperColorControls" }) as? CIFilter {
            filter = existing
        } else if let created = CIFilter(name: "CIColorControls") {
            created.name = "macpaperColorControls"
            filter = created
        } else {
            return
        }

        filter.setValue(brightness, forKey: kCIInputBrightnessKey)
        filter.setValue(contrast, forKey: kCIInputContrastKey)
        filter.setValue(saturation, forKey: kCIInputSaturationKey)
        playerLayer.filters = [filter]
    }

    private static func videoGravity(for mode: FillMode) -> AVLayerVideoGravity {
        switch mode {
        case .fill: return .resizeAspectFill
        case .fit: return .resizeAspect
        case .stretch: return .resize
        case .center: return .resizeAspect
        }
    }

    private static func clampVolume(_ volume: Double) -> Double {
        min(max(volume, 0.0), 1.0)
    }

    private static func clampRate(_ rate: Double) -> Double {
        min(max(rate, 0.1), 4.0)
    }
}

/// Lightweight `WKWebView` `<video>` fallback renderer for `.webm` (VP8/VP9) wallpapers on macOS.
@MainActor
public final class WebVideoFallbackRenderer: NSObject, WallpaperRenderer, WKNavigationDelegate, WKScriptMessageHandler {
    public let view: NSView
    public var onVideoDidEnd: (() -> Void)?
    public var onPlaybackFailed: ((String) -> Void)?

    private let webView: WKWebView
    private let schemeHandler: MacPaperSchemeHandler
    private let videoAssetURL: URL

    private var isPaused: Bool
    private var isMuted: Bool
    private var volume: Double
    private var playbackRate: Double
    private var fpsLimit: Int
    private var fillMode: FillMode
    private var brightness: Double = 0.0
    private var contrast: Double = 1.0
    private var saturation: Double = 1.0
    private var isPageLoaded: Bool = false
    private var isTornDown: Bool = false
    private var cachedSnapshot: NSImage?
    private var isSnapshotInFlight: Bool = false

    public var currentFPS: Double {
        guard !isPaused, !isTornDown else { return 0 }
        return Double(max(1, fpsLimit > 0 ? fpsLimit : 30))
    }

    public init(
        wallpaperID: String,
        videoURL: URL,
        fillMode: FillMode = .fill,
        volume: Double = 0.0,
        muted: Bool = true,
        paused: Bool = false,
        playbackRate: Double = 1.0,
        fpsLimit: Int = 60
    ) {
        let resolvedVideo = videoURL.standardizedFileURL.resolvingSymlinksInPath()
        let rootDir = resolvedVideo.deletingLastPathComponent()
        let safeToken = WebWallpaperRenderer.makeSafeToken(from: wallpaperID)

        let handler = MacPaperSchemeHandler(rootURL: rootDir, encodedID: safeToken)
        self.schemeHandler = handler
        self.videoAssetURL = WebWallpaperRenderer.makeLocalURL(
            encodedID: safeToken,
            relativePath: resolvedVideo.lastPathComponent
        )

        self.fillMode = fillMode
        self.volume = min(max(volume, 0.0), 1.0)
        self.isMuted = muted
        self.isPaused = paused
        self.playbackRate = min(max(playbackRate, 0.1), 4.0)
        self.fpsLimit = fpsLimit

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: "macpaper")
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContent = WKUserContentController()
        config.userContentController = userContent

        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.allowsBackForwardNavigationGestures = false
        web.allowsMagnification = false
        web.wantsLayer = true
        web.layer?.isOpaque = true
        web.layer?.backgroundColor = NSColor.black.cgColor
        self.webView = web
        self.view = web

        super.init()

        userContent.add(self, name: "macpaperVideo")
        web.navigationDelegate = self
        web.loadHTMLString(Self.playerHTML(src: videoAssetURL.absoluteString, objectFit: Self.objectFit(for: fillMode), muted: muted, paused: paused), baseURL: videoAssetURL.deletingLastPathComponent())
    }

    public func setPaused(_ paused: Bool) {
        guard !isTornDown else { return }
        isPaused = paused
        guard isPageLoaded else { return }
        let js = paused
            ? "var v=document.getElementById('v');if(v){v.pause();}"
            : "var v=document.getElementById('v');if(v){v.play().catch(function(){});}"
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    public func setFPSLimit(_ fps: Int) {
        guard !isTornDown, fps > 0 else { return }
        fpsLimit = fps
    }

    public func setVolume(_ volume: Double) {
        self.volume = min(max(volume, 0.0), 1.0)
        syncAudio()
    }

    public func setMuted(_ muted: Bool) {
        self.isMuted = muted
        syncAudio()
    }

    public func setPlaybackRate(_ rate: Double) {
        self.playbackRate = min(max(rate, 0.1), 4.0)
        guard isPageLoaded, !isTornDown else { return }
        webView.evaluateJavaScript("var v=document.getElementById('v');if(v){v.playbackRate=\(self.playbackRate);}", completionHandler: nil)
    }

    public func setFillMode(_ mode: FillMode) {
        self.fillMode = mode
        guard isPageLoaded, !isTornDown else { return }
        webView.evaluateJavaScript("var v=document.getElementById('v');if(v){v.style.objectFit='\(Self.objectFit(for: mode))';}", completionHandler: nil)
    }

    public func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        syncColorFilter()
    }

    public func applyProperties(_ properties: [String: WallpaperPropertyValue]) {
        _ = properties
    }

    public func updateMouseLocation(normalized point: CGPoint) {
        _ = point
    }

    public func captureSnapshot() -> NSImage? {
        guard !isTornDown else { return cachedSnapshot }
        captureSnapshotAsync { _ in }
        return cachedSnapshot
    }

    public func captureSnapshotAsync(completion: @escaping @MainActor (NSImage?) -> Void) {
        guard !isTornDown else {
            completion(cachedSnapshot)
            return
        }
        guard !isSnapshotInFlight else {
            completion(cachedSnapshot)
            return
        }
        isSnapshotInFlight = true
        webView.takeSnapshot(with: WKSnapshotConfiguration()) { [weak self] image, _ in
            Task { @MainActor [weak self] in
                guard let self else {
                    completion(nil)
                    return
                }
                self.isSnapshotInFlight = false
                if let image {
                    self.cachedSnapshot = image
                }
                completion(self.cachedSnapshot)
            }
        }
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        isPageLoaded = false
        onVideoDidEnd = nil
        onPlaybackFailed = nil
        schemeHandler.cancelAllTasks()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "macpaperVideo")
        webView.loadHTMLString("", baseURL: nil)
        cachedSnapshot = nil
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isTornDown else { return }
        isPageLoaded = true
        syncAudio()
        setPlaybackRate(playbackRate)
        setFillMode(fillMode)
        syncColorFilter()
        setPaused(isPaused)
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        onPlaybackFailed?("WebM video failed: \(error.localizedDescription)")
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        onPlaybackFailed?("WebM video decoder process terminated.")
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !isTornDown, let body = message.body as? String else { return }
        if body == "loop" {
            onVideoDidEnd?()
        } else if body.hasPrefix("error:") {
            onPlaybackFailed?(String(body.dropFirst(6)))
        }
    }

    private func syncAudio() {
        guard isPageLoaded, !isTornDown else { return }
        let mutedStr = isMuted ? "true" : "false"
        let vol = isMuted ? 0.0 : volume
        webView.evaluateJavaScript("var v=document.getElementById('v');if(v){v.muted=\(mutedStr);v.volume=\(vol);}", completionHandler: nil)
    }

    private func syncColorFilter() {
        guard isPageLoaded, !isTornDown else { return }
        if Self.isNeutralColorAdjustment(brightness: brightness, contrast: contrast, saturation: saturation) {
            webView.evaluateJavaScript("var v=document.getElementById('v');if(v){v.style.filter='';}", completionHandler: nil)
            return
        }
        let css = String(format: "brightness(%.3f) contrast(%.3f) saturate(%.3f)", max(0.0, 1.0 + brightness), max(0.0, contrast), max(0.0, saturation))
        webView.evaluateJavaScript("var v=document.getElementById('v');if(v){v.style.filter='\(css)';}", completionHandler: nil)
    }

    private static func objectFit(for mode: FillMode) -> String {
        switch mode {
        case .fill: return "cover"
        case .fit: return "contain"
        case .stretch: return "fill"
        case .center: return "none"
        }
    }

    private static func playerHTML(src: String, objectFit: String, muted: Bool, paused: Bool) -> String {
        let escapedSrc = src.replacingOccurrences(of: "\"", with: "&quot;")
        let autoplayAttr = paused ? "" : "autoplay"
        let mutedAttr = muted ? "muted" : ""
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <style>
          html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: #000; }
          video { width: 100%; height: 100%; object-fit: \(objectFit); display: block; }
        </style>
        </head>
        <body>
        <video id="v" src="\(escapedSrc)" \(autoplayAttr) loop \(mutedAttr) playsinline preload="auto"></video>
        <script>
        (function(){
          var v = document.getElementById('v');
          var lastTime = 0;
          v.addEventListener('timeupdate', function() {
            if (v.currentTime + 0.5 < lastTime) {
              window.webkit.messageHandlers.macpaperVideo.postMessage('loop');
            }
            lastTime = v.currentTime;
          });
          v.addEventListener('error', function() {
            var code = v.error ? v.error.code : 0;
            window.webkit.messageHandlers.macpaperVideo.postMessage('error:WebM playback error (code ' + code + ')');
          });
        })();
        </script>
        </body>
        </html>
        """
    }
}

@MainActor
private final class VideoLayerHostView: NSView {
    private let playerLayer: AVPlayerLayer
    private var fillMode: FillMode
    private var naturalVideoSize: CGSize = .zero

    init(playerLayer: AVPlayerLayer, fillMode: FillMode) {
        self.playerLayer = playerLayer
        self.fillMode = fillMode
        super.init(frame: .zero)

        self.wantsLayer = true
        self.layer?.isOpaque = true
        self.layer?.backgroundColor = NSColor.black.cgColor
        self.layer?.masksToBounds = true
        self.layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateFillMode(_ mode: FillMode, naturalSize: CGSize) {
        fillMode = mode
        naturalVideoSize = naturalSize
        switch mode {
        case .fill:
            playerLayer.videoGravity = .resizeAspectFill
        case .fit:
            playerLayer.videoGravity = .resizeAspect
        case .stretch:
            playerLayer.videoGravity = .resize
        case .center:
            playerLayer.videoGravity = .resizeAspect
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let scale = window?.screen?.backingScaleFactor ?? window?.backingScaleFactor ?? 1.0
        playerLayer.contentsScale = scale

        if fillMode == .center, naturalVideoSize.width > 0, naturalVideoSize.height > 0 {
            let x = (bounds.width - naturalVideoSize.width) * 0.5
            let y = (bounds.height - naturalVideoSize.height) * 0.5
            playerLayer.frame = CGRect(x: x, y: y, width: naturalVideoSize.width, height: naturalVideoSize.height)
        } else {
            playerLayer.frame = bounds
        }

        CATransaction.commit()
    }
}
