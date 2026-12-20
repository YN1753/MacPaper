import AppKit
import CryptoKit
import Foundation

public struct AppSemanticVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = max(0, major)
        self.minor = max(0, minor)
        self.patch = max(0, patch)
        let trimmed = prerelease?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.prerelease = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public init?(_ raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("v") || text.hasPrefix("V") {
            text.removeFirst()
        }
        if let plusIdx = text.firstIndex(of: "+") {
            text = String(text[..<plusIdx])
        }
        guard !text.isEmpty else { return nil }

        let corePart: String
        let prePart: String?
        if let dashIdx = text.firstIndex(of: "-") {
            corePart = String(text[..<dashIdx])
            let afterDash = String(text[text.index(after: dashIdx)...])
            prePart = afterDash.isEmpty ? nil : afterDash
        } else {
            corePart = text
            prePart = nil
        }

        let segments = corePart.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(segments.count) else { return nil }

        var nums: [Int] = []
        for seg in segments {
            guard !seg.isEmpty, seg.allSatisfy({ $0.isASCII && $0.isNumber }), let val = Int(seg) else {
                return nil
            }
            nums.append(val)
        }

        self.init(
            major: nums[0],
            minor: nums.count > 1 ? nums[1] : 0,
            patch: nums.count > 2 ? nums[2] : 0,
            prerelease: prePart
        )
    }

    public var description: String {
        if let prerelease {
            return "\(major).\(minor).\(patch)-\(prerelease)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: AppSemanticVersion, rhs: AppSemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil):
            return false
        case (.some, nil):
            // Prerelease is strictly older than release (1.1.0-beta.1 < 1.1.0)
            return true
        case (nil, .some):
            return false
        case (.some(let lPre), .some(let rPre)):
            return comparePrerelease(lPre, rPre)
        }
    }

    private static func comparePrerelease(_ lhs: String, _ rhs: String) -> Bool {
        let lParts = lhs.split(separator: ".")
        let rParts = rhs.split(separator: ".")
        let count = min(lParts.count, rParts.count)
        for i in 0..<count {
            let l = lParts[i]
            let r = rParts[i]
            if l == r { continue }
            let lNum = l.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(l) : nil
            let rNum = r.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(r) : nil
            switch (lNum, rNum) {
            case (.some(let a), .some(let b)):
                return a < b
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                return l < r
            }
        }
        return lParts.count < rParts.count
    }
}

public struct GitHubReleaseAsset: Equatable, Sendable {
    public let name: String
    public let browserDownloadURL: URL
    public let size: Int64
    public let digest: String?

    public init(name: String, browserDownloadURL: URL, size: Int64, digest: String? = nil) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
        self.digest = digest
    }
}

public struct GitHubReleaseInfo: Equatable, Sendable {
    public let tagName: String
    public let version: AppSemanticVersion
    public let name: String
    public let body: String
    public let htmlURL: URL
    public let publishedAt: Date?
    public let zipAsset: GitHubReleaseAsset?
    public let sha256Asset: GitHubReleaseAsset?

    public init(
        tagName: String,
        version: AppSemanticVersion,
        name: String,
        body: String,
        htmlURL: URL,
        publishedAt: Date? = nil,
        zipAsset: GitHubReleaseAsset? = nil,
        sha256Asset: GitHubReleaseAsset? = nil
    ) {
        self.tagName = tagName
        self.version = version
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.zipAsset = zipAsset
        self.sha256Asset = sha256Asset
    }
}

public enum AppUpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate(currentVersion: String, checkedAt: Date)
    case updateAvailable(GitHubReleaseInfo)
    case downloading(GitHubReleaseInfo, progress: Double, receivedBytes: Int64, totalBytes: Int64)
    case verifying(GitHubReleaseInfo)
    case readyToInstall(GitHubReleaseInfo, extractedAppURL: URL)
    case installing(GitHubReleaseInfo)
    case error(String)
}

public enum AppUpdaterError: Error, LocalizedError, Sendable {
    case invalidReleasePayload(String)
    case httpError(Int)
    case missingZipAsset
    case checksumMismatch(expected: String, actual: String)
    case processFailed(String)
    case invalidBundle(String)
    case targetNotWritable(String)

    public var errorDescription: String? {
        switch self {
        case .invalidReleasePayload(let msg): return "无法解析版本信息：\(msg)"
        case .httpError(let code): return "GitHub 返回 HTTP \(code)"
        case .missingZipAsset: return "该版本未附带可下载的 macOS .zip 安装包"
        case .checksumMismatch(let expected, let actual):
            return "SHA-256 校验失败（期望 \(expected.prefix(12))…，实际 \(actual.prefix(12))…）"
        case .processFailed(let msg): return msg
        case .invalidBundle(let msg): return "安装包校验失败：\(msg)"
        case .targetNotWritable(let path): return "当前应用目录不可写：\(path)"
        }
    }
}

private final class UpdateDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<URL, Error>?
    private var destinationURL: URL?
    private let lock = NSLock()
    private var lastReportUptime: TimeInterval = 0

    init(onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func start(request: URLRequest, session: URLSession) async throws -> URL {
        try await withCheckedThrowingContinuation { cont in
            lock.lock()
            self.continuation = cont
            lock.unlock()
            let task = session.downloadTask(with: request)
            task.resume()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldEmit: Bool
        lock.lock()
        if now - lastReportUptime >= 0.2 || (totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite) {
            lastReportUptime = now
            shouldEmit = true
        } else {
            shouldEmit = false
        }
        lock.unlock()
        if shouldEmit {
            onProgress(totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(.failure(AppUpdaterError.httpError(http.statusCode)))
            return
        }
        let tempCopy = FileManager.default.temporaryDirectory
            .appendingPathComponent("macpaper-dl-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: tempCopy)
            lock.lock()
            self.destinationURL = tempCopy
            lock.unlock()
            finish(.success(tempCopy))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(.failure(error))
        }
    }
}

@MainActor
public final class AppUpdater: ObservableObject {
    nonisolated public static let defaultRepository = "YN1753/MacPage"
    nonisolated public static let expectedBundleIdentifier = "com.macpaper.app"
    private static let lastCheckDefaultsKey = "com.macpaper.updater.lastCheckTimestamp"
    private static let silentCheckInterval: TimeInterval = 6 * 60 * 60

    public let repository: String
    public let currentVersion: String

    @Published public private(set) var state: AppUpdateState = .idle
    @Published public private(set) var lastCheckedAt: Date?
    @Published public private(set) var latestRelease: GitHubReleaseInfo?

    private let session: URLSession
    private var downloadTask: Task<Void, Never>?
    private var activeURLSession: URLSession?
    private var preparedStagingDirectory: URL?

    public init(
        repository: String = AppUpdater.defaultRepository,
        currentVersion: String? = nil,
        session: URLSession = .shared
    ) {
        self.repository = repository
        self.currentVersion = currentVersion
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
            ?? "1.0.0"
        self.session = session

        let ts = UserDefaults.standard.double(forKey: Self.lastCheckDefaultsKey)
        if ts > 0 {
            self.lastCheckedAt = Date(timeIntervalSince1970: ts)
        }
    }

    public var hasAvailableUpdate: Bool {
        switch state {
        case .updateAvailable, .readyToInstall:
            return true
        default:
            return false
        }
    }

    public var canSelfReplaceCurrentBundle: Bool {
        let bundleURL = Bundle.main.bundleURL.standardizedFileURL
        guard bundleURL.pathExtension == "app" else { return false }
        let parentDir = bundleURL.deletingLastPathComponent()
        return FileManager.default.isWritableFile(atPath: parentDir.path)
    }

    public func checkForUpdates(userInitiated: Bool) async {
        if case .checking = state { return }
        if case .downloading = state { return }
        if case .installing = state { return }

        if !userInitiated {
            let lastTs = UserDefaults.standard.double(forKey: Self.lastCheckDefaultsKey)
            if lastTs > 0 && Date().timeIntervalSince1970 - lastTs < Self.silentCheckInterval {
                return
            }
        }

        state = .checking
        let apiURLString = "https://api.github.com/repos/\(repository)/releases/latest"
        guard let apiURL = URL(string: apiURLString) else {
            state = .error("无效的更新仓库地址：\(repository)")
            return
        }

        var request = URLRequest(url: apiURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacPaper/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AppUpdaterError.invalidReleasePayload("非 HTTP 响应")
            }

            let now = Date()
            UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastCheckDefaultsKey)
            lastCheckedAt = now

            if http.statusCode == 404 {
                latestRelease = nil
                state = .upToDate(currentVersion: currentVersion, checkedAt: now)
                return
            }
            guard (200...299).contains(http.statusCode) else {
                throw AppUpdaterError.httpError(http.statusCode)
            }

            let release = try Self.parseReleaseJSON(data)
            latestRelease = release

            let current = AppSemanticVersion(currentVersion) ?? AppSemanticVersion(major: 0, minor: 0, patch: 0)
            if release.version > current {
                state = .updateAvailable(release)
            } else {
                state = .upToDate(currentVersion: currentVersion, checkedAt: now)
            }
        } catch {
            if userInitiated {
                state = .error(error.localizedDescription)
            } else if case .checking = state {
                state = .idle
            }
        }
    }

    public func downloadAndPrepareUpdate(_ release: GitHubReleaseInfo) async {
        guard let zipAsset = release.zipAsset else {
            state = .error(AppUpdaterError.missingZipAsset.localizedDescription)
            return
        }

        cancelDownload()
        cleanupStagingDirectory()

        let expectedTotal = zipAsset.size
        state = .downloading(release, progress: 0, receivedBytes: 0, totalBytes: expectedTotal)

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("macpaper-update-\(UUID().uuidString)", isDirectory: true)
            var downloadedZipURL: URL?

            do {
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 30
                config.timeoutIntervalForResource = 300
                let delegate = UpdateDownloadDelegate { [weak self] received, expected in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if case .downloading(let activeRelease, _, _, _) = self.state,
                           activeRelease.tagName == release.tagName {
                            let total = expected > 0 ? expected : expectedTotal
                            let progress = total > 0 ? min(1.0, max(0.0, Double(received) / Double(total))) : 0
                            self.state = .downloading(
                                release,
                                progress: progress,
                                receivedBytes: received,
                                totalBytes: total
                            )
                        }
                    }
                }
                let dlSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                self.activeURLSession = dlSession
                defer {
                    dlSession.finishTasksAndInvalidate()
                    self.activeURLSession = nil
                }

                var dlRequest = URLRequest(url: zipAsset.browserDownloadURL)
                dlRequest.setValue("MacPaper/\(self.currentVersion)", forHTTPHeaderField: "User-Agent")
                let zipURL = try await delegate.start(request: dlRequest, session: dlSession)
                downloadedZipURL = zipURL

                try Task.checkCancellation()
                self.state = .verifying(release)

                // Resolve expected SHA-256 (asset.digest preferred, companion .sha256 fallback)
                var expectedSHA: String? = Self.normalizeDigest(zipAsset.digest)
                if expectedSHA == nil, let shaAsset = release.sha256Asset {
                    var shaReq = URLRequest(url: shaAsset.browserDownloadURL)
                    shaReq.setValue("MacPaper/\(self.currentVersion)", forHTTPHeaderField: "User-Agent")
                    shaReq.timeoutInterval = 15
                    if let (shaData, shaResp) = try? await self.session.data(for: shaReq),
                       let http = shaResp as? HTTPURLResponse,
                       (200...299).contains(http.statusCode),
                       let shaText = String(data: shaData, encoding: .utf8) {
                        expectedSHA = Self.parseSHA256Text(shaText, expectedFilename: zipAsset.name)
                    }
                }

                try Task.checkCancellation()

                // Verify SHA-256, extract, validate Info.plist & codesign, and strip quarantine off MainActor.
                let extractedAppURL = try await Task.detached(priority: .userInitiated) {
                    if let expectedSHA {
                        let actualSHA = try Self.computeFileSHA256(at: zipURL)
                        guard actualSHA.caseInsensitiveCompare(expectedSHA) == .orderedSame else {
                            throw AppUpdaterError.checksumMismatch(expected: expectedSHA, actual: actualSHA)
                        }
                    }

                    let fm = FileManager.default
                    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

                    let dittoResult = try Self.runProcess("/usr/bin/ditto", arguments: ["-xk", zipURL.path, stagingDir.path])
                    guard dittoResult.status == 0 else {
                        throw AppUpdaterError.processFailed("解压更新包失败：\(dittoResult.stderr)")
                    }

                    guard let appURL = Self.findAppBundle(in: stagingDir) else {
                        throw AppUpdaterError.invalidBundle("压缩包内未找到 .app 应用")
                    }

                    let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
                    guard let plistData = try? Data(contentsOf: plistURL),
                          let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                          let bundleID = plist["CFBundleIdentifier"] as? String,
                          bundleID == Self.expectedBundleIdentifier else {
                        throw AppUpdaterError.invalidBundle("Bundle Identifier 不匹配")
                    }

                    // Strip quarantine so Gatekeeper never blocks the verified self-update.
                    _ = try? Self.runProcess("/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", appURL.path])

                    let signResult = try Self.runProcess(
                        "/usr/bin/codesign",
                        arguments: ["--verify", "--deep", "--strict", appURL.path]
                    )
                    guard signResult.status == 0 else {
                        throw AppUpdaterError.invalidBundle("代码签名校验失败：\(signResult.stderr)")
                    }

                    return appURL
                }.value

                if let downloadedZipURL {
                    try? FileManager.default.removeItem(at: downloadedZipURL)
                }

                try Task.checkCancellation()
                self.preparedStagingDirectory = stagingDir
                self.state = .readyToInstall(release, extractedAppURL: extractedAppURL)
            } catch is CancellationError {
                if let downloadedZipURL {
                    try? FileManager.default.removeItem(at: downloadedZipURL)
                }
                try? FileManager.default.removeItem(at: stagingDir)
                self.state = .updateAvailable(release)
            } catch {
                if let downloadedZipURL {
                    try? FileManager.default.removeItem(at: downloadedZipURL)
                }
                try? FileManager.default.removeItem(at: stagingDir)
                self.state = .error(error.localizedDescription)
            }
            self.downloadTask = nil
        }

        downloadTask = task
        await task.value
    }

    public func installPreparedUpdateAndRelaunch() {
        guard case .readyToInstall(let release, let extractedAppURL) = state else { return }

        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard currentAppURL.pathExtension == "app" else {
            state = .error(AppUpdaterError.targetNotWritable(currentAppURL.path).localizedDescription)
            return
        }
        let parentDir = currentAppURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            state = .error(AppUpdaterError.targetNotWritable(parentDir.path).localizedDescription)
            return
        }

        state = .installing(release)

        let pid = ProcessInfo.processInfo.processIdentifier
        let stagingDir = preparedStagingDirectory ?? extractedAppURL.deletingLastPathComponent()
        let backupURL = parentDir.appendingPathComponent(".\(currentAppURL.lastPathComponent).backup-\(UUID().uuidString.prefix(8))")
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macpaper-updater-\(UUID().uuidString).sh")

        let script = """
        #!/bin/bash
        set -euo pipefail
        PID="$1"
        NEW_APP="$2"
        TARGET_APP="$3"
        BACKUP_APP="$4"
        STAGING_DIR="$5"
        SCRIPT_PATH="$6"

        cleanup() {
          rm -rf "$STAGING_DIR" "$SCRIPT_PATH"
        }
        trap cleanup EXIT

        for _ in $(seq 1 120); do
          if ! kill -0 "$PID" 2>/dev/null; then
            break
          fi
          sleep 0.25
        done

        if [ -e "$TARGET_APP" ]; then
          rm -rf "$BACKUP_APP"
          mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if ! ditto "$NEW_APP" "$TARGET_APP"; then
          if [ -e "$BACKUP_APP" ]; then
            rm -rf "$TARGET_APP"
            mv "$BACKUP_APP" "$TARGET_APP"
          fi
          exit 1
        fi

        rm -rf "$BACKUP_APP"
        xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
        open -n "$TARGET_APP"
        """

        do {
            try Data(script.utf8).write(to: scriptURL, options: [.atomic])
            _ = chmod(scriptURL.path, 0o700)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [
                scriptURL.path,
                String(pid),
                extractedAppURL.path,
                currentAppURL.path,
                backupURL.path,
                stagingDir.path,
                scriptURL.path
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()

            preparedStagingDirectory = nil
            NSApp.terminate(nil)
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            state = .error("启动安装脚本失败：\(error.localizedDescription)")
        }
    }

    public func cancelDownload() {
        downloadTask?.cancel()
        downloadTask = nil
        activeURLSession?.invalidateAndCancel()
        activeURLSession = nil
        if case .downloading(let release, _, _, _) = state {
            state = .updateAvailable(release)
        }
    }

    private func cleanupStagingDirectory() {
        if let dir = preparedStagingDirectory {
            try? FileManager.default.removeItem(at: dir)
            preparedStagingDirectory = nil
        }
    }

    // MARK: - Pure Unit-Testable Parsers

    nonisolated public static func parseReleaseJSON(_ data: Data) throws -> GitHubReleaseInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppUpdaterError.invalidReleasePayload("JSON 格式错误")
        }
        guard let tagName = root["tag_name"] as? String, !tagName.isEmpty else {
            throw AppUpdaterError.invalidReleasePayload("缺少 tag_name")
        }
        guard let version = AppSemanticVersion(tagName) else {
            throw AppUpdaterError.invalidReleasePayload("无法解析版本号：\(tagName)")
        }
        let htmlURLString = (root["html_url"] as? String) ?? "https://github.com/\(defaultRepository)/releases/tag/\(tagName)"
        guard let htmlURL = URL(string: htmlURLString) else {
            throw AppUpdaterError.invalidReleasePayload("无效的 html_url")
        }

        let name = ((root["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? tagName
        let body = (root["body"] as? String) ?? ""

        let publishedAt: Date?
        if let rawDate = root["published_at"] as? String {
            let iso = ISO8601DateFormatter()
            iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            publishedAt = iso.date(from: rawDate) ?? ISO8601DateFormatter().date(from: rawDate)
        } else {
            publishedAt = nil
        }

        var zipCandidates: [GitHubReleaseAsset] = []
        var shaCandidates: [GitHubReleaseAsset] = []

        if let rawAssets = root["assets"] as? [[String: Any]] {
            for asset in rawAssets {
                guard let assetName = asset["name"] as? String,
                      let dlString = asset["browser_download_url"] as? String,
                      let dlURL = URL(string: dlString) else {
                    continue
                }
                let size = (asset["size"] as? NSNumber)?.int64Value ?? 0
                let digest = asset["digest"] as? String
                let parsed = GitHubReleaseAsset(
                    name: assetName,
                    browserDownloadURL: dlURL,
                    size: size,
                    digest: digest
                )
                let lower = assetName.lowercased()
                if lower.hasSuffix(".zip") {
                    zipCandidates.append(parsed)
                } else if lower.hasSuffix(".sha256") || lower.hasSuffix(".sha256sum") {
                    shaCandidates.append(parsed)
                }
            }
        }

        let zipAsset = zipCandidates.first(where: { $0.name.lowercased().contains("arm64") })
            ?? zipCandidates.first
        let sha256Asset: GitHubReleaseAsset?
        if let zipAsset {
            sha256Asset = shaCandidates.first(where: {
                $0.name.lowercased().hasPrefix(zipAsset.name.lowercased())
            }) ?? shaCandidates.first
        } else {
            sha256Asset = shaCandidates.first
        }

        return GitHubReleaseInfo(
            tagName: tagName,
            version: version,
            name: name,
            body: body,
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            zipAsset: zipAsset,
            sha256Asset: sha256Asset
        )
    }

    nonisolated public static func parseSHA256Text(_ text: String, expectedFilename: String?) -> String? {
        let lines = text.components(separatedBy: .newlines)
        let targetName = expectedFilename?.lowercased()
        var fallbackHash: String?

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let first = parts.first else { continue }
            let candidate = String(first).lowercased()
            guard isValidSHA256Hex(candidate) else { continue }

            if let targetName, parts.count >= 2 {
                let rawName = parts.dropFirst().joined(separator: " ")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "* \t"))
                let baseName = (rawName as NSString).lastPathComponent.lowercased()
                if baseName == targetName {
                    return candidate
                }
            }
            if fallbackHash == nil {
                fallbackHash = candidate
            }
        }
        return fallbackHash
    }

    nonisolated private static func normalizeDigest(_ raw: String?) -> String? {
        guard var text = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !text.isEmpty else {
            return nil
        }
        if text.hasPrefix("sha256:") {
            text.removeFirst("sha256:".count)
        }
        return isValidSHA256Hex(text) ? text : nil
    }

    nonisolated private static func isValidSHA256Hex(_ text: String) -> Bool {
        guard text.count == 64 else { return false }
        return text.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 97 && b <= 102)
        }
    }

    nonisolated private static func computeFileSHA256(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while autoreleasepool(invoking: {
            let chunk = handle.readData(ofLength: 1_048_576)
            if chunk.isEmpty { return false }
            hasher.update(data: chunk)
            return true
        }) {}
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        if let direct = items.first(where: { $0.pathExtension == "app" }) {
            return direct
        }
        for item in items {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue,
               let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
               let app = nested.first(where: { $0.pathExtension == "app" }) {
                return app
            }
        }
        return nil
    }

    nonisolated private static func runProcess(_ executablePath: String, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()
        process.waitUntilExit()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let stdout = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stderr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (process.terminationStatus, stdout, stderr)
    }
}
