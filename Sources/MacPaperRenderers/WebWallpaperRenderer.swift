import AppKit
import CoreGraphics
import Foundation
import MacPaperCore
import UniformTypeIdentifiers
import WebKit

/// Custom `WKURLSchemeHandler` serving local web wallpaper assets under `macpaper://local/<encoded-id>/<path>`
/// with strict path-traversal containment and crash-safe task cancellation tracking.
public final class MacPaperSchemeHandler: NSObject, WKURLSchemeHandler {
    private let rootURL: URL
    private let resolvedRootPath: String
    private let encodedID: String
    private let ioQueue = DispatchQueue(label: "com.macpaper.web.scheme-io", qos: .userInitiated)
    private let lock = NSLock()
    private var activeTasks: Set<ObjectIdentifier> = []

    public init(rootURL: URL, encodedID: String) {
        let standardized = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        self.rootURL = standardized
        self.resolvedRootPath = standardized.path.hasSuffix("/")
            ? String(standardized.path.dropLast())
            : standardized.path
        self.encodedID = encodedID
        super.init()
    }

    public func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        activeTasks.insert(taskID)
        lock.unlock()

        guard let requestURL = urlSchemeTask.request.url else {
            finishWithError(taskID: taskID, task: urlSchemeTask, statusCode: 400, description: "Missing URL")
            return
        }

        let rangeHeader = urlSchemeTask.request.value(forHTTPHeaderField: "Range")

        ioQueue.async { [weak self] in
            guard let self else { return }
            guard let fileURL = self.resolveSafeFileURL(for: requestURL) else {
                self.finishWithError(taskID: taskID, task: urlSchemeTask, statusCode: 403, description: "Forbidden path")
                return
            }

            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else {
                self.finishWithError(taskID: taskID, task: urlSchemeTask, statusCode: 404, description: "File not found")
                return
            }

            let mimeType = Self.mimeType(for: fileURL)
            let fileSize = values.fileSize ?? 0

            if let rangeHeader, let range = Self.parseByteRange(header: rangeHeader, totalSize: fileSize) {
                self.serveByteRange(
                    fileURL: fileURL,
                    requestURL: requestURL,
                    mimeType: mimeType,
                    range: range,
                    totalSize: fileSize,
                    taskID: taskID,
                    task: urlSchemeTask
                )
                return
            }

            guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe) else {
                self.finishWithError(taskID: taskID, task: urlSchemeTask, statusCode: 500, description: "Failed to read file")
                return
            }

            let headers: [String: String] = [
                "Content-Type": mimeType,
                "Content-Length": String(data.count),
                "Accept-Ranges": "bytes",
                "Cache-Control": "no-cache",
                "Access-Control-Allow-Origin": "*"
            ]

            guard let response = HTTPURLResponse(
                url: requestURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ) else {
                self.finishWithError(taskID: taskID, task: urlSchemeTask, statusCode: 500, description: "Response error")
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.consumeIfActive(taskID) else { return }
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(data)
                urlSchemeTask.didFinish()
            }
        }
    }

    public func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let taskID = ObjectIdentifier(urlSchemeTask)
        lock.lock()
        activeTasks.remove(taskID)
        lock.unlock()
    }

    public func cancelAllTasks() {
        lock.lock()
        activeTasks.removeAll()
        lock.unlock()
    }

    /// Strict path-traversal validation helper using standardized + symlink-resolved containment.
    public func resolveSafeFileURL(for requestURL: URL) -> URL? {
        guard requestURL.scheme?.lowercased() == "macpaper",
              requestURL.host?.lowercased() == "local" else {
            return nil
        }

        let rawPath = requestURL.path
        guard !rawPath.isEmpty,
              let decodedPath = rawPath.removingPercentEncoding,
              !decodedPath.contains("\0") else {
            return nil
        }

        let slashNormalized = decodedPath.replacingOccurrences(of: "\\", with: "/")
        let rawSegments = slashNormalized.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let firstSegment = rawSegments.first, firstSegment == encodedID else {
            return nil
        }

        let relativeSegments = Array(rawSegments.dropFirst())
        let relativePath = relativeSegments.isEmpty ? "index.html" : relativeSegments.joined(separator: "/")
        let candidate = rootURL
            .appendingPathComponent(relativePath)
            .standardizedFileURL
            .resolvingSymlinksInPath()

        let candidatePath = candidate.path
        guard candidatePath.hasPrefix(resolvedRootPath + "/") || candidatePath == resolvedRootPath else {
            return nil
        }
        return candidate
    }

    private func serveByteRange(
        fileURL: URL,
        requestURL: URL,
        mimeType: String,
        range: Range<Int>,
        totalSize: Int,
        taskID: ObjectIdentifier,
        task: WKURLSchemeTask
    ) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            finishWithError(taskID: taskID, task: task, statusCode: 500, description: "Failed to open file")
            return
        }
        defer { try? handle.close() }

        let length = range.upperBound - range.lowerBound
        do {
            try handle.seek(toOffset: UInt64(range.lowerBound))
            let chunk = try handle.read(upToCount: length) ?? Data()
            let headers: [String: String] = [
                "Content-Type": mimeType,
                "Content-Length": String(chunk.count),
                "Content-Range": "bytes \(range.lowerBound)-\(range.lowerBound + max(0, chunk.count - 1))/\(totalSize)",
                "Accept-Ranges": "bytes",
                "Cache-Control": "no-cache",
                "Access-Control-Allow-Origin": "*"
            ]
            guard let response = HTTPURLResponse(
                url: requestURL,
                statusCode: 206,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            ) else {
                finishWithError(taskID: taskID, task: task, statusCode: 500, description: "Response error")
                return
            }

            DispatchQueue.main.async { [weak self] in
                guard let self, self.consumeIfActive(taskID) else { return }
                task.didReceive(response)
                task.didReceive(chunk)
                task.didFinish()
            }
        } catch {
            finishWithError(taskID: taskID, task: task, statusCode: 500, description: "Read error")
        }
    }

    private func consumeIfActive(_ taskID: ObjectIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeTasks.remove(taskID) != nil
    }

    private func finishWithError(
        taskID: ObjectIdentifier,
        task: WKURLSchemeTask,
        statusCode: Int,
        description: String
    ) {
        let error = NSError(
            domain: "com.macpaper.web.scheme",
            code: statusCode,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
        DispatchQueue.main.async { [weak self] in
            guard let self, self.consumeIfActive(taskID) else { return }
            task.didFailWithError(error)
        }
    }

    private static func parseByteRange(header: String, totalSize: Int) -> Range<Int>? {
        guard totalSize > 0 else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst(6))
        guard let firstRange = spec.split(separator: ",").first else { return nil }
        let bounds = firstRange.split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }

        let startStr = String(bounds[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(bounds[1]).trimmingCharacters(in: .whitespaces)

        if startStr.isEmpty {
            guard let suffix = Int(endStr), suffix > 0 else { return nil }
            let start = max(0, totalSize - suffix)
            return start..<totalSize
        }

        guard let start = Int(startStr), start >= 0, start < totalSize else { return nil }
        let end: Int
        if endStr.isEmpty {
            end = min(totalSize - 1, start + 4_194_303) // 4 MB chunk
        } else if let parsedEnd = Int(endStr) {
            end = min(totalSize - 1, max(start, parsedEnd))
        } else {
            return nil
        }
        return start..<(end + 1)
    }

    private static func mimeType(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "html", "htm": return "text/html; charset=utf-8"
        case "js", "mjs": return "application/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "json": return "application/json; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "wasm": return "application/wasm"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "otf": return "font/otf"
        case "webp": return "image/webp"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "ico": return "image/x-icon"
        case "mp4", "m4v": return "video/mp4"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        case "mp3": return "audio/mpeg"
        case "ogg": return "audio/ogg"
        case "wav": return "audio/wav"
        default:
            if let utType = UTType(filenameExtension: ext),
               let mime = utType.preferredMIMEType {
                return mime
            }
            return "application/octet-stream"
        }
    }
}

@MainActor
public final class WebWallpaperRenderer: NSObject, WallpaperRenderer, WKNavigationDelegate {
    public let view: NSView
    public var onLoadFailed: ((String) -> Void)?
    public var onReadyForDisplay: (() -> Void)?
    public private(set) var isReadyForDisplay: Bool = false

    private let webView: WKWebView
    private let schemeHandler: MacPaperSchemeHandler
    private let entryURL: URL

    private var isPaused: Bool = false
    private var isMuted: Bool = true
    private var volume: Double = 0.0
    private var playbackRate: Double = 1.0
    private var fpsLimit: Int = 60
    private var fillMode: FillMode = .fill
    private var brightness: Double = 0.0
    private var contrast: Double = 1.0
    private var saturation: Double = 1.0
    private var isPageLoaded: Bool = false
    private var isTornDown: Bool = false
    private var didAttemptCrashReload: Bool = false

    private var pendingProperties: [String: WallpaperPropertyValue] = [:]
    private var lastMouseDispatchTime: CFTimeInterval = 0
    private var lastDispatchedMousePX: CGPoint?
    private var cachedSnapshot: NSImage?
    private var isSnapshotInFlight: Bool = false

    public var currentFPS: Double {
        guard !isPaused, !isTornDown, isPageLoaded else { return 0 }
        return Double(max(1, fpsLimit > 0 ? min(fpsLimit, 60) : 60))
    }

    public init(
        wallpaperID: String,
        directoryURL: URL,
        entryFileURL: URL,
        initialProperties: [String: WallpaperPropertyValue] = [:],
        volume: Double = 0.0,
        muted: Bool = true,
        paused: Bool = false,
        playbackRate: Double = 1.0,
        fpsLimit: Int = 60,
        initialSize: CGSize = CGSize(width: 1280, height: 720)
    ) {
        let resolvedRoot = directoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let resolvedEntry = entryFileURL.standardizedFileURL.resolvingSymlinksInPath()
        let encodedID = Self.makeSafeToken(from: wallpaperID)

        var relativePath = "index.html"
        if resolvedEntry.path.hasPrefix(resolvedRoot.path + "/") {
            let startIdx = resolvedEntry.path.index(resolvedEntry.path.startIndex, offsetBy: resolvedRoot.path.count + 1)
            relativePath = String(resolvedEntry.path[startIdx...])
        } else {
            relativePath = resolvedEntry.lastPathComponent
        }

        let handler = MacPaperSchemeHandler(rootURL: resolvedRoot, encodedID: encodedID)
        self.schemeHandler = handler

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(handler, forURLScheme: "macpaper")
        config.mediaTypesRequiringUserActionForPlayback = []
        config.suppressesIncrementalRendering = false

        let userContent = WKUserContentController()
        let prelude = WKUserScript(
            source: Self.wallpaperEnginePreludeJS(),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        userContent.addUserScript(prelude)
        config.userContentController = userContent

        let safeSize = CGSize(width: max(1, initialSize.width), height: max(1, initialSize.height))
        let web = WKWebView(frame: NSRect(origin: .zero, size: safeSize), configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        web.allowsBackForwardNavigationGestures = false
        web.allowsMagnification = false
        web.wantsLayer = true
        web.layer?.isOpaque = true
        web.layer?.backgroundColor = NSColor.black.cgColor
        web.layer?.shouldRasterize = false
        web.layer?.drawsAsynchronously = false
        self.webView = web
        self.view = web

        self.entryURL = Self.makeLocalURL(encodedID: encodedID, relativePath: relativePath)
        self.pendingProperties = initialProperties
        self.volume = min(max(volume, 0.0), 1.0)
        self.isMuted = muted
        self.isPaused = paused
        self.playbackRate = min(max(playbackRate, 0.1), 4.0)
        self.fpsLimit = fpsLimit > 0 ? fpsLimit : 60

        super.init()

        web.navigationDelegate = self
        web.load(URLRequest(url: self.entryURL))
    }

    public func setPaused(_ paused: Bool) {
        guard !isTornDown else { return }
        isPaused = paused
        guard isPageLoaded else { return }
        let flag = paused ? "true" : "false"
        evaluateJS("window.__macpaperSetPaused && window.__macpaperSetPaused(\(flag));")
    }

    public func setFPSLimit(_ fps: Int) {
        guard !isTornDown, fps > 0 else { return }
        fpsLimit = fps
        guard isPageLoaded else { return }
        evaluateJS("window.__macpaperApplyGeneral && window.__macpaperApplyGeneral({ fps: \(fps) });")
    }

    public func setVolume(_ volume: Double) {
        self.volume = min(max(volume, 0.0), 1.0)
        applyMediaAudioState()
    }

    public func setMuted(_ muted: Bool) {
        self.isMuted = muted
        applyMediaAudioState()
    }

    public func setPlaybackRate(_ rate: Double) {
        self.playbackRate = min(max(rate, 0.1), 4.0)
        guard isPageLoaded, !isTornDown else { return }
        let clamped = self.playbackRate
        evaluateJS("""
        document.querySelectorAll('video, audio').forEach(function(el) {
            try { el.playbackRate = \(clamped); } catch (_) {}
        });
        """)
    }

    public func setFillMode(_ mode: FillMode) {
        self.fillMode = mode
        guard isPageLoaded, !isTornDown else { return }
        let objectFit: String
        switch mode {
        case .fill: objectFit = "cover"
        case .fit: objectFit = "contain"
        case .stretch: objectFit = "fill"
        case .center: objectFit = "none"
        }
        evaluateJS("""
        document.querySelectorAll('video, img, canvas').forEach(function(el) {
            el.style.objectFit = '\(objectFit)';
        });
        """)
    }

    public func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double) {
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        applyColorFilterJS()
    }

    public func applyProperties(_ properties: [String: WallpaperPropertyValue]) {
        for (key, value) in properties {
            pendingProperties[key] = value
        }
        guard isPageLoaded, !isTornDown else { return }
        pushPropertiesToJS(properties)
    }

    public func updateMouseLocation(normalized point: CGPoint) {
        guard !isPaused, isPageLoaded, !isTornDown else { return }
        // Cap WebContent IPC mouse events to <= 30 Hz and skip sub-pixel jitter.
        let now = CACurrentMediaTime()
        let minInterval: CFTimeInterval = max(1.0 / 30.0, fpsLimit > 0 ? (1.0 / Double(fpsLimit)) : (1.0 / 30.0))
        guard now - lastMouseDispatchTime >= minInterval else { return }

        let width = max(1.0, Double(webView.bounds.width))
        let height = max(1.0, Double(webView.bounds.height))
        let x = min(max(Double(point.x), 0.0), 1.0) * width
        let y = (1.0 - min(max(Double(point.y), 0.0), 1.0)) * height

        if let prev = lastDispatchedMousePX,
           abs(prev.x - x) < 1.0 && abs(prev.y - y) < 1.0 {
            return
        }

        lastMouseDispatchTime = now
        lastDispatchedMousePX = CGPoint(x: x, y: y)

        evaluateJS(String(
            format: "window.__macpaperDispatchMouse && window.__macpaperDispatchMouse(%.2f, %.2f);",
            x,
            y
        ))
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
        guard webView.bounds.width > 1, webView.bounds.height > 1 else {
            completion(cachedSnapshot)
            return
        }
        guard !isSnapshotInFlight else {
            completion(cachedSnapshot)
            return
        }
        isSnapshotInFlight = true
        let config = WKSnapshotConfiguration()
        webView.takeSnapshot(with: config) { [weak self] image, _ in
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
        isReadyForDisplay = false
        onLoadFailed = nil
        onReadyForDisplay = nil
        schemeHandler.cancelAllTasks()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.configuration.userContentController.removeAllUserScripts()
        webView.loadHTMLString("", baseURL: nil)
        cachedSnapshot = nil
    }

    // MARK: - WKNavigationDelegate

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard !isTornDown else { return }
        isPageLoaded = true
        didAttemptCrashReload = false
        if !pendingProperties.isEmpty {
            pushPropertiesToJS(pendingProperties)
        }
        if fpsLimit > 0 {
            setFPSLimit(fpsLimit)
        }
        applyMediaAudioState()
        setPlaybackRate(playbackRate)
        setFillMode(fillMode)
        applyColorFilterJS()
        setPaused(isPaused)
        if !isReadyForDisplay {
            isReadyForDisplay = true
            let cb = onReadyForDisplay
            onReadyForDisplay = nil
            cb?()
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard !isTornDown else { return }
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        onLoadFailed?("Web wallpaper failed to load: \(error.localizedDescription)")
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard !isTornDown else { return }
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        onLoadFailed?("Web wallpaper provisional load failed: \(error.localizedDescription)")
    }

    public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !isTornDown else { return }
        isPageLoaded = false
        isReadyForDisplay = false
        if !didAttemptCrashReload {
            didAttemptCrashReload = true
            webView.reload()
        } else {
            onLoadFailed?("Web wallpaper content process crashed repeatedly.")
        }
    }

    public func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "macpaper" || scheme == "about" || scheme == "data" || scheme == "blob" {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }

    // MARK: - Helpers

    private func pushPropertiesToJS(_ properties: [String: WallpaperPropertyValue]) {
        guard !properties.isEmpty else { return }
        var payload: [String: [String: Any]] = [:]
        for (key, value) in properties {
            payload[key] = ["value": value.toJSONObject()]
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let jsonString = String(data: jsonData, encoding: .utf8) else {
            return
        }
        evaluateJS("window.__macpaperApplyProperties && window.__macpaperApplyProperties(\(jsonString));")
    }

    private func applyMediaAudioState() {
        guard isPageLoaded, !isTornDown else { return }
        let mutedStr = isMuted ? "true" : "false"
        let vol = isMuted ? 0.0 : volume
        evaluateJS("""
        document.querySelectorAll('video, audio').forEach(function(el) {
            try { el.muted = \(mutedStr); el.volume = \(vol); } catch (_) {}
        });
        """)
    }

    private func applyColorFilterJS() {
        guard isPageLoaded, !isTornDown else { return }
        if Self.isNeutralColorAdjustment(brightness: brightness, contrast: contrast, saturation: saturation) {
            evaluateJS("if (document.documentElement) { document.documentElement.style.filter = ''; }")
            return
        }
        let b = max(0.0, 1.0 + brightness)
        let c = max(0.0, contrast)
        let s = max(0.0, saturation)
        let filterCSS = String(format: "brightness(%.3f) contrast(%.3f) saturate(%.3f)", b, c, s)
        evaluateJS("if (document.documentElement) { document.documentElement.style.filter = '\(filterCSS)'; }")
    }

    private func evaluateJS(_ script: String) {
        guard !isTornDown else { return }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    static func makeSafeToken(from raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let result = String(cleaned)
        return result.isEmpty ? "wallpaper" : result
    }

    static func makeLocalURL(encodedID: String, relativePath: String) -> URL {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        let segments = relativePath
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .map { seg in
                String(seg).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(seg)
            }
        let encodedPath = "/" + encodedID + "/" + (segments.isEmpty ? "index.html" : segments.joined(separator: "/"))
        var components = URLComponents()
        components.scheme = "macpaper"
        components.host = "local"
        components.percentEncodedPath = encodedPath
        return components.url ?? URL(string: "macpaper://local/\(encodedID)/index.html")!
    }

    private static func wallpaperEnginePreludeJS() -> String {
        return """
        (function() {
            'use strict';
            if (window.__macpaperInstalled) return;
            window.__macpaperInstalled = true;
            window.__macpaperPaused = false;
            window.__macpaperAudioListeners = [];

            var nativeRAF = window.requestAnimationFrame ? window.requestAnimationFrame.bind(window) : null;
            var nativeCancelRAF = window.cancelAnimationFrame ? window.cancelAnimationFrame.bind(window) : null;
            var nextFakeRAFID = 1;
            var pendingRAFs = new Map();

            if (nativeRAF) {
                window.requestAnimationFrame = function(callback) {
                    if (window.__macpaperPaused) {
                        var id = nextFakeRAFID++;
                        pendingRAFs.set(id, callback);
                        return id;
                    }
                    return nativeRAF(callback);
                };
            }
            if (nativeCancelRAF) {
                window.cancelAnimationFrame = function(id) {
                    if (pendingRAFs.has(id)) {
                        pendingRAFs.delete(id);
                        return;
                    }
                    nativeCancelRAF(id);
                };
            }

            function setCSSAnimationsPaused(paused) {
                var id = '__macpaper-pause-style';
                var existing = document.getElementById(id);
                if (paused) {
                    if (!existing && document.head) {
                        var style = document.createElement('style');
                        style.id = id;
                        style.textContent = '*, *::before, *::after { animation-play-state: paused !important; transition: none !important; }';
                        document.head.appendChild(style);
                    }
                } else if (existing && existing.parentNode) {
                    existing.parentNode.removeChild(existing);
                }
            }

            var defaultListener = {
                applyUserProperties: function(_properties) {},
                applyGeneralProperties: function(_properties) {},
                setPaused: function(_isPaused) {},
                userDirectoryFilesAddedOrChanged: function(_propertyName, _changedFiles) {},
                userDirectoryFilesRemoved: function(_propertyName, _removedFiles) {}
            };

            if (!window.wallpaperPropertyListener) {
                window.wallpaperPropertyListener = defaultListener;
            }

            window.wallpaperRegisterAudioListener = function(callback) {
                if (typeof callback === 'function') {
                    window.__macpaperAudioListeners.push(callback);
                }
            };

            window.wallpaperRequestRandomFileForProperty = function(propertyName, callback) {
                if (typeof callback === 'function') {
                    setTimeout(function() {
                        try { callback(propertyName, ''); } catch (_) {}
                    }, 0);
                }
            };

            window.wallpaperRegisterMediaPropertiesListener = function(_cb) {};
            window.wallpaperRegisterMediaPlaybackListener = function(_cb) {};
            window.wallpaperRegisterMediaThumbnailListener = function(_cb) {};
            window.wallpaperRegisterMediaStatusListener = function(_cb) {};

            window.__macpaperApplyProperties = function(props) {
                var listener = window.wallpaperPropertyListener;
                if (listener && typeof listener.applyUserProperties === 'function') {
                    try { listener.applyUserProperties(props); } catch (_) {}
                }
            };

            window.__macpaperApplyGeneral = function(props) {
                var listener = window.wallpaperPropertyListener;
                if (listener && typeof listener.applyGeneralProperties === 'function') {
                    try { listener.applyGeneralProperties(props); } catch (_) {}
                }
            };

            window.__macpaperSetPaused = function(paused) {
                var nextPaused = !!paused;
                var wasPaused = window.__macpaperPaused;
                window.__macpaperPaused = nextPaused;
                setCSSAnimationsPaused(nextPaused);

                var listener = window.wallpaperPropertyListener;
                if (listener && typeof listener.setPaused === 'function') {
                    try { listener.setPaused(nextPaused); } catch (_) {}
                }
                document.querySelectorAll('video, audio').forEach(function(el) {
                    try {
                        if (nextPaused) {
                            if (!el.paused) {
                                el.dataset.__macpaperWasPlaying = '1';
                                el.pause();
                            }
                        } else if (el.dataset.__macpaperWasPlaying === '1') {
                            delete el.dataset.__macpaperWasPlaying;
                            el.play().catch(function() {});
                        }
                    } catch (_) {}
                });

                if (wasPaused && !nextPaused && nativeRAF && pendingRAFs.size > 0) {
                    var queued = Array.from(pendingRAFs.values());
                    pendingRAFs.clear();
                    queued.forEach(function(cb) {
                        nativeRAF(cb);
                    });
                }
            };

            window.__macpaperDispatchMouse = function(x, y) {
                if (window.__macpaperPaused) return;
                try {
                    var ev = new MouseEvent('mousemove', {
                        clientX: x,
                        clientY: y,
                        screenX: x,
                        screenY: y,
                        bubbles: true,
                        cancelable: true
                    });
                    document.dispatchEvent(ev);
                    window.dispatchEvent(ev);
                } catch (_) {}
            };
        })();
        """
    }
}
