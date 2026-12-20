import Foundation

public enum SteamDownloadStatus: Equatable, Sendable {
    case queued
    case resolving
    case downloading
    case validating
    case completed
    case failed(String)
    case cancelled

    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }

    public var failureMessage: String? {
        if case .failed(let message) = self { return message }
        return nil
    }

    public var isActive: Bool {
        switch self {
        case .queued, .resolving, .downloading, .validating:
            return true
        case .completed, .failed, .cancelled:
            return false
        }
    }
}

public struct SteamDownloadTask: Identifiable, Equatable, Sendable {
    public let id: UInt64
    public let workshopID: UInt64
    public var title: String
    public var previewURL: URL?
    public var status: SteamDownloadStatus
    public var progress: Double
    public var downloadedBytes: Int64
    public var totalBytes: Int64
    public var speedBytesPerSecond: Double
    public var etaSeconds: Double?
    public var errorMessage: String?
    public var destinationURL: URL?
    public var completedChunks: Int
    public var totalChunks: Int
    public var currentFileName: String?

    public init(
        workshopID: UInt64,
        title: String,
        previewURL: URL? = nil,
        status: SteamDownloadStatus = .queued,
        totalBytes: Int64 = 0
    ) {
        self.id = workshopID
        self.workshopID = workshopID
        self.title = title
        self.previewURL = previewURL
        self.status = status
        self.progress = 0
        self.downloadedBytes = 0
        self.totalBytes = totalBytes
        self.speedBytesPerSecond = 0
        self.etaSeconds = nil
        self.errorMessage = nil
        self.destinationURL = nil
        self.completedChunks = 0
        self.totalChunks = 0
        self.currentFileName = nil
    }
}

public enum WorkshopDownloadError: Error, LocalizedError, Sendable {
    case missingContentReference(UInt64)
    case httpError(Int, String)
    case emptyResponse(String)
    case checksumMismatch(chunkID: String, expected: UInt32, actual: UInt32)
    case allCDNsFailed(String)
    case fileSizeMismatch(path: String, expected: UInt64, actual: UInt64)

    public var errorDescription: String? {
        switch self {
        case .missingContentReference(let id):
            return "Workshop item \(id) has no downloadable depot manifest or direct file URL."
        case .httpError(let code, let context):
            return "Steam CDN HTTP \(code) while fetching \(context)."
        case .emptyResponse(let context):
            return "Empty response from Steam CDN for \(context)."
        case .checksumMismatch(let chunkID, let expected, let actual):
            return String(format: "Chunk %@ Adler-32 mismatch (expected 0x%08X, got 0x%08X).", chunkID, expected, actual)
        case .allCDNsFailed(let detail):
            return "All Steam CDN servers failed: \(detail)."
        case .fileSizeMismatch(let path, let expected, let actual):
            return "Size mismatch for \(path) (expected \(expected) bytes, got \(actual))."
        }
    }
}

/// Concurrent pure-Swift Steam Workshop CDN downloader for Wallpaper Engine (AppID 431960).
/// Supports up to 3 concurrent wallpapers × 8 concurrent chunk workers, CDN failover,
/// Adler-32 verification, resume cache, legacy `file_url` downloads, and atomic staging.
@MainActor
public final class WorkshopDownloadManager: ObservableObject {
    @Published public private(set) var tasks: [SteamDownloadTask] = []
    @Published public private(set) var tasksByID: [UInt64: SteamDownloadTask] = [:]
    @Published public private(set) var activeCount: Int = 0
    @Published public private(set) var totalProgress: Double = 0

    public func task(for workshopID: UInt64) -> SteamDownloadTask? {
        tasksByID[workshopID]
    }

    public let outputRoot: URL
    public var onDownloadCompleted: ((UInt64, URL) async -> Void)?

    public let maxConcurrentWallpapers: Int
    public let maxConcurrentChunksPerWallpaper: Int

    private let sessionManager: SteamSessionManager
    private let urlSession: URLSession
    private var knownItems: [UInt64: SteamWorkshopItem] = [:]
    private var runningJobs: [UInt64: Task<Void, Never>] = [:]
    private var queuedIDs: [UInt64] = []

    public init(
        sessionManager: SteamSessionManager,
        outputRoot: URL? = nil,
        maxConcurrentWallpapers: Int = 3,
        maxConcurrentChunksPerWallpaper: Int = 8,
        urlSession: URLSession? = nil
    ) {
        self.sessionManager = sessionManager
        if let outputRoot {
            self.outputRoot = outputRoot.standardizedFileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.outputRoot = appSupport
                .appendingPathComponent("MacPaper/Workshop/\(SteamConstants.wallpaperEngineAppID)", isDirectory: true)
                .standardizedFileURL
        }
        self.maxConcurrentWallpapers = max(1, maxConcurrentWallpapers)
        self.maxConcurrentChunksPerWallpaper = max(1, maxConcurrentChunksPerWallpaper)

        if let urlSession {
            self.urlSession = urlSession
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            config.httpMaximumConnectionsPerHost = 12
            self.urlSession = URLSession(configuration: config)
        }

        try? FileManager.default.createDirectory(at: self.outputRoot, withIntermediateDirectories: true)
        let rootForPrune = self.outputRoot
        Task.detached(priority: .utility) {
            Self.pruneOrphanedStagingDirectories(under: rootForPrune, olderThan: 24 * 60 * 60)
        }
    }

    private nonisolated static func pruneOrphanedStagingDirectories(under outputRoot: URL, olderThan maxAge: TimeInterval) {
        let stagingParent = outputRoot.appendingPathComponent(".staging", isDirectory: true)
        let fm = FileManager.default
        guard let children = try? fm.contentsOfDirectory(at: stagingParent, includingPropertiesForKeys: [.contentModificationDateKey], options: []) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-maxAge)
        for child in children {
            let values = try? child.resourceValues(forKeys: [.contentModificationDateKey])
            let modified = values?.contentModificationDate ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: child)
            }
        }
    }

    // MARK: - Queue Controls

    public func enqueue(_ item: SteamWorkshopItem) {
        knownItems[item.workshopID] = item
        if let idx = tasks.firstIndex(where: { $0.workshopID == item.workshopID }) {
            switch tasks[idx].status {
            case .queued, .resolving, .downloading, .validating:
                return
            case .completed, .failed, .cancelled:
                tasks[idx].title = item.title
                tasks[idx].previewURL = item.previewURL
                tasks[idx].totalBytes = Int64(item.fileSize)
                tasks[idx].downloadedBytes = 0
                tasks[idx].progress = 0
                tasks[idx].speedBytesPerSecond = 0
                tasks[idx].etaSeconds = nil
                tasks[idx].errorMessage = nil
                tasks[idx].status = .queued
            }
        } else {
            tasks.append(SteamDownloadTask(
                workshopID: item.workshopID,
                title: item.title,
                previewURL: item.previewURL,
                status: .queued,
                totalBytes: Int64(item.fileSize)
            ))
        }

        if !queuedIDs.contains(item.workshopID) && runningJobs[item.workshopID] == nil {
            queuedIDs.append(item.workshopID)
        }
        if let updated = tasks.first(where: { $0.workshopID == item.workshopID }) {
            tasksByID[item.workshopID] = updated
        }
        recomputeAggregates()
        pumpQueue()
    }

    public func enqueue(workshopID: UInt64) {
        if let known = knownItems[workshopID] {
            enqueue(known)
        } else {
            let placeholder = SteamWorkshopItem(workshopID: workshopID, title: "Workshop #\(workshopID)")
            enqueue(placeholder)
        }
    }

    public func cancel(workshopID: UInt64) {
        queuedIDs.removeAll { $0 == workshopID }
        if let job = runningJobs.removeValue(forKey: workshopID) {
            job.cancel()
        }
        updateTask(workshopID) { task in
            if task.status != .completed {
                task.status = .cancelled
                task.speedBytesPerSecond = 0
                task.etaSeconds = nil
            }
        }
        recomputeAggregates()
        pumpQueue()
    }

    public func retry(workshopID: UInt64) {
        if let known = knownItems[workshopID] {
            enqueue(known)
        } else {
            enqueue(workshopID: workshopID)
        }
    }

    public func clearCompleted() {
        tasks.removeAll { task in
            switch task.status {
            case .completed, .cancelled:
                tasksByID.removeValue(forKey: task.workshopID)
                return true
            default:
                return false
            }
        }
        recomputeAggregates()
    }

    public func clearFailed() {
        tasks.removeAll { task in
            if task.status.isFailed {
                tasksByID.removeValue(forKey: task.workshopID)
                return true
            }
            return false
        }
        recomputeAggregates()
    }

    public func removeTask(workshopID: UInt64) {
        queuedIDs.removeAll { $0 == workshopID }
        if let job = runningJobs.removeValue(forKey: workshopID) {
            job.cancel()
        }
        tasks.removeAll { $0.workshopID == workshopID }
        tasksByID.removeValue(forKey: workshopID)
        cleanupStagingDirectory(for: workshopID)
        recomputeAggregates()
        pumpQueue()
    }

    private func cleanupStagingDirectory(for workshopID: UInt64) {
        let stagingRoot = outputRoot
            .appendingPathComponent(".staging", isDirectory: true)
            .appendingPathComponent(String(workshopID), isDirectory: true)
        try? FileManager.default.removeItem(at: stagingRoot)
    }

    private func cleanupStagingIfChunksEmpty(for workshopID: UInt64) {
        let stagingRoot = outputRoot
            .appendingPathComponent(".staging", isDirectory: true)
            .appendingPathComponent(String(workshopID), isDirectory: true)
        let chunkDir = stagingRoot.appendingPathComponent(".chunks", isDirectory: true)
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: chunkDir.path)) ?? []
        if contents.isEmpty {
            try? FileManager.default.removeItem(at: stagingRoot)
        }
    }

    // MARK: - Scheduling

    private func pumpQueue() {
        while runningJobs.count < maxConcurrentWallpapers, !queuedIDs.isEmpty {
            let nextID = queuedIDs.removeFirst()
            guard runningJobs[nextID] == nil else { continue }
            let job = Task { [weak self] in
                guard let self else { return }
                await self.executeDownload(workshopID: nextID)
            }
            runningJobs[nextID] = job
        }
        recomputeAggregates()
    }

    private func executeDownload(workshopID: UInt64) async {
        defer {
            runningJobs.removeValue(forKey: workshopID)
            recomputeAggregates()
            pumpQueue()
        }

        do {
            updateTask(workshopID) {
                $0.status = .resolving
                $0.errorMessage = nil
                $0.progress = 0
                $0.speedBytesPerSecond = 0
                $0.etaSeconds = nil
            }

            // 1. Resolve fresh Workshop item details if needed.
            var item = knownItems[workshopID]
            if item == nil || (item!.hcontentFile == 0 && item!.fileURL == nil) {
                let details = try await sessionManager.fetchItemDetails(workshopIDs: [workshopID])
                if let resolved = details.first {
                    item = resolved
                    knownItems[workshopID] = resolved
                    updateTask(workshopID) {
                        $0.title = resolved.title
                        $0.previewURL = resolved.previewURL
                        if resolved.fileSize > 0 {
                            $0.totalBytes = Int64(resolved.fileSize)
                        }
                    }
                }
            }

            guard let resolvedItem = item else {
                throw WorkshopDownloadError.missingContentReference(workshopID)
            }
            try Task.checkCancellation()

            // 2. Legacy direct `file_url` fallback when no depot manifest exists.
            if resolvedItem.hcontentFile == 0 {
                if let directURL = resolvedItem.fileURL {
                    let finalURL = try await downloadLegacyFile(workshopID: workshopID, url: directURL)
                    await onDownloadCompleted?(workshopID, finalURL)
                    updateTask(workshopID) {
                        $0.status = .completed
                        $0.progress = 1.0
                        $0.speedBytesPerSecond = 0
                        $0.etaSeconds = 0
                        $0.destinationURL = finalURL
                    }
                    return
                }
                throw WorkshopDownloadError.missingContentReference(workshopID)
            }

            // 3. Depot manifest path: fetch key, servers, manifest request code.
            let appID = SteamConstants.wallpaperEngineAppID
            let depotID = SteamConstants.wallpaperEngineDepotID
            let depotKey = try await sessionManager.getDepotKey(depotID: depotID, appID: appID)
            let servers = try await sessionManager.getContentServers()

            var activeItem = resolvedItem
            var manifestData: Data
            do {
                let requestCode = try await sessionManager.getManifestRequestCode(
                    appID: appID,
                    depotID: depotID,
                    manifestID: activeItem.hcontentFile
                )
                try Task.checkCancellation()
                manifestData = try await fetchManifestData(
                    depotID: depotID,
                    manifestID: activeItem.hcontentFile,
                    requestCode: requestCode,
                    servers: servers
                )
            } catch let error as WorkshopDownloadError {
                // Retry once with refreshed item details if manifest ID was rotated (401/404).
                if case .allCDNsFailed(let detail) = error, detail.contains("HTTP 404") || detail.contains("HTTP 401") {
                    if let refreshed = try? await sessionManager.fetchItemDetails(workshopIDs: [workshopID]).first,
                       refreshed.hcontentFile != 0 {
                        activeItem = refreshed
                        knownItems[workshopID] = refreshed
                        let requestCode = try await sessionManager.getManifestRequestCode(
                            appID: appID,
                            depotID: depotID,
                            manifestID: activeItem.hcontentFile
                        )
                        try Task.checkCancellation()
                        manifestData = try await fetchManifestData(
                            depotID: depotID,
                            manifestID: activeItem.hcontentFile,
                            requestCode: requestCode,
                            servers: servers
                        )
                    } else {
                        throw error
                    }
                } else {
                    throw error
                }
            }

            let manifest = try DepotManifest.parse(archiveOrRawData: manifestData, depotKey: depotKey)

            // 4. Validate all manifest paths BEFORE creating any staging directories.
            let stagingRoot = outputRoot
                .appendingPathComponent(".staging", isDirectory: true)
                .appendingPathComponent(String(workshopID), isDirectory: true)
            let chunkCacheDir = stagingRoot.appendingPathComponent(".chunks", isDirectory: true)

            var validatedEntries: [(file: DepotManifestFile, destURL: URL)] = []
            for file in manifest.files {
                let destURL = try DepotManifest.validatedDestinationURL(for: file.normalizedRelativePath, under: stagingRoot)
                validatedEntries.append((file, destURL))
            }

            let fm = FileManager.default
            try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: chunkCacheDir, withIntermediateDirectories: true)

            // 5. Collect unique chunks for concurrent download & resume.
            var uniqueChunks: [String: DepotManifestChunk] = [:]
            var totalBytes: Int64 = 0
            for (file, _) in validatedEntries where !file.isDirectory {
                totalBytes += Int64(file.size)
                for chunk in file.chunks {
                    uniqueChunks[chunk.chunkIDHex] = chunk
                }
            }
            let chunkList = Array(uniqueChunks.values)
            let totalChunkCount = chunkList.count

            updateTask(workshopID) {
                $0.status = .downloading
                $0.totalBytes = max(totalBytes, $0.totalBytes)
                $0.totalChunks = totalChunkCount
                $0.completedChunks = 0
            }

            // Ensure directories exist.
            for (file, destURL) in validatedEntries {
                if file.isDirectory {
                    try fm.createDirectory(at: destURL, withIntermediateDirectories: true)
                } else {
                    try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                }
            }

            let speedTracker = DownloadSpeedTracker()
            var completedChunkCount = 0
            var downloadedByteCount: Int64 = 0
            var lastUIEmit = Date.distantPast
            let workerLimit = maxConcurrentChunksPerWallpaper
            let session = urlSession
            let tokenProvider = makeTokenProvider(depotID: depotID, appID: appID)
            let cachedTokenProvider = makeCachedTokenProvider(depotID: depotID)

            try await withThrowingTaskGroup(of: (chunkID: String, bytes: Int64).self) { group in
                var index = 0
                func submitNext() {
                    guard index < chunkList.count else { return }
                    let chunk = chunkList[index]
                    index += 1
                    group.addTask {
                        try Task.checkCancellation()
                        let chunkFileURL = chunkCacheDir.appendingPathComponent("\(chunk.chunkIDHex).bin")

                        // Resume: reuse existing validated chunk from staging cache.
                        if let existing = try? Data(contentsOf: chunkFileURL),
                           SteamCrypto.adler32(existing, seed: 0) == chunk.checksum {
                            return (chunk.chunkIDHex, Int64(existing.count))
                        }

                        let decrypted = try await Self.fetchAndDecodeChunk(
                            chunk: chunk,
                            depotID: depotID,
                            depotKey: depotKey,
                            servers: servers,
                            urlSession: session,
                            cachedTokenProvider: cachedTokenProvider,
                            tokenProvider: tokenProvider
                        )
                        try decrypted.write(to: chunkFileURL, options: .atomic)
                        return (chunk.chunkIDHex, Int64(decrypted.count))
                    }
                }

                for _ in 0..<min(workerLimit, chunkList.count) {
                    submitNext()
                }

                while let finished = try await group.next() {
                    try Task.checkCancellation()
                    completedChunkCount += 1
                    downloadedByteCount += finished.bytes
                    let stats = speedTracker.record(bytes: finished.bytes, totalDownloaded: downloadedByteCount, totalExpected: totalBytes)
                    let now = Date()
                    // Throttle UI publishes to <= 5 Hz (plus immediate emit on last chunk).
                    if now.timeIntervalSince(lastUIEmit) >= 0.2 || completedChunkCount == totalChunkCount {
                        lastUIEmit = now
                        updateTask(workshopID) {
                            $0.completedChunks = completedChunkCount
                            $0.downloadedBytes = downloadedByteCount
                            $0.progress = totalBytes > 0
                                ? min(0.95, Double(downloadedByteCount) / Double(totalBytes))
                                : (totalChunkCount > 0 ? 0.95 * Double(completedChunkCount) / Double(totalChunkCount) : 0.95)
                            $0.speedBytesPerSecond = stats.speed
                            $0.etaSeconds = stats.eta
                        }
                    }
                    submitNext()
                }
            }

            // 6. Assemble files off @MainActor and validate exact sizes.
            updateTask(workshopID) {
                $0.status = .validating
                $0.speedBytesPerSecond = 0
                $0.etaSeconds = nil
            }

            let outputRootCopy = outputRoot
            let finalURL = try await Task.detached(priority: .userInitiated) { [validatedEntries] () -> URL in
                let bgFM = FileManager.default
                for (file, destURL) in validatedEntries where !file.isDirectory {
                    try Task.checkCancellation()
                    if file.size == 0 || file.chunks.isEmpty {
                        try Data().write(to: destURL, options: .atomic)
                        continue
                    }

                    bgFM.createFile(atPath: destURL.path, contents: nil)
                    let handle = try FileHandle(forWritingTo: destURL)
                    defer { try? handle.close() }

                    let orderedChunks = file.chunks.sorted { $0.offset < $1.offset }
                    for chunk in orderedChunks {
                        try Task.checkCancellation()
                        let chunkFileURL = chunkCacheDir.appendingPathComponent("\(chunk.chunkIDHex).bin")
                        let data = try Data(contentsOf: chunkFileURL)
                        try handle.seek(toOffset: chunk.offset)
                        try handle.write(contentsOf: data)
                    }

                    let attrs = try bgFM.attributesOfItem(atPath: destURL.path)
                    let actualSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                    guard actualSize == file.size else {
                        throw WorkshopDownloadError.fileSizeMismatch(path: file.normalizedRelativePath, expected: file.size, actual: actualSize)
                    }
                }

                // Remove chunk cache before moving staging directory atomically into place.
                try? bgFM.removeItem(at: chunkCacheDir)

                let destDir = outputRootCopy.appendingPathComponent(String(workshopID), isDirectory: true)
                try bgFM.createDirectory(at: outputRootCopy, withIntermediateDirectories: true)
                if bgFM.fileExists(atPath: destDir.path) {
                    try bgFM.removeItem(at: destDir)
                }
                try bgFM.moveItem(at: stagingRoot, to: destDir)
                return destDir
            }.value

            // Ingest into library BEFORE marking `.completed` so "Apply" never races ingestion.
            await onDownloadCompleted?(workshopID, finalURL)

            updateTask(workshopID) {
                $0.status = .completed
                $0.progress = 1.0
                $0.downloadedBytes = max(totalBytes, downloadedByteCount)
                $0.currentFileName = nil
                $0.speedBytesPerSecond = 0
                $0.etaSeconds = 0
                $0.destinationURL = finalURL
            }
        } catch is CancellationError {
            cleanupStagingDirectory(for: workshopID)
            updateTask(workshopID) {
                $0.status = .cancelled
                $0.speedBytesPerSecond = 0
                $0.etaSeconds = nil
            }
        } catch {
            cleanupStagingIfChunksEmpty(for: workshopID)
            updateTask(workshopID) {
                $0.status = .failed(error.localizedDescription)
                $0.errorMessage = error.localizedDescription
                $0.speedBytesPerSecond = 0
                $0.etaSeconds = nil
            }
        }
    }

    // MARK: - Testable CDN Helpers

    /// Formats a Valve CDN auth token as a URL query string without duplicating `?` or `token=`.
    public nonisolated static func formatCDNTokenQuery(_ token: String?) -> String {
        guard let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return ""
        }
        if trimmed.hasPrefix("?") {
            return trimmed
        }
        if trimmed.contains("=") {
            return "?\(trimmed)"
        }
        return "?t=\(trimmed)"
    }

    /// Valve CDN chunk decode pipeline:
    /// 1. AES-256 symmetric decrypt (ECB-wrapped IV + CBC PKCS#7)
    /// 2. Decompress (`PK\x03\x04` Deflate, `VZa` LZMA1, or `VSZa` Zstd)
    /// 3. Verify expected uncompressed size & Steam Adler-32 checksum (seed 0)
    public nonisolated static func decodeEncryptedChunk(
        _ raw: Data,
        depotKey: Data,
        expectedSize: Int,
        expectedChecksum: UInt32
    ) throws -> Data {
        let decrypted = try SteamCrypto.decryptBuffer(raw, key: depotKey)
        let decompressed = try SteamDecompressor.decompressChunk(
            decrypted,
            expectedSize: expectedSize > 0 ? expectedSize : nil
        )
        if expectedSize > 0 && decompressed.count != expectedSize {
            throw WorkshopDownloadError.fileSizeMismatch(
                path: "chunk",
                expected: UInt64(expectedSize),
                actual: UInt64(decompressed.count)
            )
        }
        let actualAdler = SteamCrypto.adler32(decompressed, seed: 0)
        guard actualAdler == expectedChecksum else {
            throw WorkshopDownloadError.checksumMismatch(
                chunkID: "chunk",
                expected: expectedChecksum,
                actual: actualAdler
            )
        }
        return decompressed
    }

    // MARK: - CDN Fetchers

    private func makeTokenProvider(depotID: UInt32, appID: UInt32) -> @Sendable (String) async -> String? {
        { [weak self] host in
            guard let self else { return nil }
            let resp = try? await self.sessionManager.getCDNAuthToken(depotID: depotID, hostName: host, appID: appID)
            return resp?.token.isEmpty == false ? resp?.token : nil
        }
    }

    private func makeCachedTokenProvider(depotID: UInt32) -> @Sendable (String) async -> String? {
        { [weak self] host in
            guard let self else { return nil }
            return await self.sessionManager.cachedCDNAuthToken(depotID: depotID, hostName: host)
        }
    }

    private func fetchManifestData(
        depotID: UInt32,
        manifestID: UInt64,
        requestCode: UInt64,
        servers: [SteamContentServer]
    ) async throws -> Data {
        var lastError = "No servers tried."
        for server in servers.prefix(6) {
            try Task.checkCancellation()
            let host = server.effectiveHost
            let token = (try? await sessionManager.getCDNAuthToken(
                depotID: depotID,
                hostName: server.vhost.isEmpty ? host : server.vhost
            ))?.token
            let query = Self.formatCDNTokenQuery(token)
            let urlString = "\(server.scheme)://\(host)/depot/\(depotID)/manifest/\(manifestID)/5/\(requestCode)\(query)"
            guard let url = URL(string: urlString) else { continue }
            do {
                let (data, response) = try await urlSession.data(from: url)
                guard let http = response as? HTTPURLResponse else {
                    throw WorkshopDownloadError.emptyResponse("manifest \(manifestID)")
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw WorkshopDownloadError.httpError(http.statusCode, "manifest \(manifestID)")
                }
                guard !data.isEmpty else {
                    throw WorkshopDownloadError.emptyResponse("manifest \(manifestID)")
                }
                return data
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = "\(host): \(error.localizedDescription)"
            }
        }
        throw WorkshopDownloadError.allCDNsFailed(lastError)
    }

    private static func fetchAndDecodeChunk(
        chunk: DepotManifestChunk,
        depotID: UInt32,
        depotKey: Data,
        servers: [SteamContentServer],
        urlSession: URLSession,
        cachedTokenProvider: @Sendable (String) async -> String?,
        tokenProvider: @Sendable (String) async -> String?
    ) async throws -> Data {
        var lastError = "No servers available."
        let maxAttempts = min(max(servers.count, 1), 6)
        let startIndex = (chunk.chunkIDHex.hashValue & Int.max) % max(servers.count, 1)

        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            let server = servers[(startIndex + attempt) % servers.count]
            let host = server.effectiveHost
            let vhost = server.vhost.isEmpty ? host : server.vhost

            var token: String? = await cachedTokenProvider(vhost)
            var urlString = "\(server.scheme)://\(host)/depot/\(depotID)/chunk/\(chunk.chunkIDHex)"
            if let existingToken = token {
                urlString += Self.formatCDNTokenQuery(existingToken)
            } else if attempt > 0, let fetched = await tokenProvider(vhost) {
                token = fetched
                urlString += Self.formatCDNTokenQuery(fetched)
            }

            guard let url = URL(string: urlString) else { continue }
            do {
                var (raw, response) = try await urlSession.data(from: url)
                guard var http = response as? HTTPURLResponse else {
                    throw WorkshopDownloadError.emptyResponse("chunk \(chunk.chunkIDHex)")
                }
                if (http.statusCode == 401 || http.statusCode == 403), token == nil {
                    if let fetched = await tokenProvider(vhost),
                       let authedURL = URL(string: "\(server.scheme)://\(host)/depot/\(depotID)/chunk/\(chunk.chunkIDHex)\(Self.formatCDNTokenQuery(fetched))") {
                        (raw, response) = try await urlSession.data(from: authedURL)
                        if let authedHTTP = response as? HTTPURLResponse {
                            http = authedHTTP
                        }
                    }
                }
                guard (200..<300).contains(http.statusCode) else {
                    throw WorkshopDownloadError.httpError(http.statusCode, "chunk \(chunk.chunkIDHex)")
                }
                guard !raw.isEmpty else {
                    throw WorkshopDownloadError.emptyResponse("chunk \(chunk.chunkIDHex)")
                }

                // Steam chunk pipeline: AES-256 decrypt FIRST -> decompress (PKZIP / VZa / VSZa) -> verify size & Adler-32 (seed 0).
                return try Self.decodeEncryptedChunk(
                    raw,
                    depotKey: depotKey,
                    expectedSize: Int(chunk.originalSize),
                    expectedChecksum: chunk.checksum
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = "\(host): \(error.localizedDescription)"
            }
        }
        throw WorkshopDownloadError.allCDNsFailed(lastError)
    }

    private func downloadLegacyFile(workshopID: UInt64, url: URL) async throws -> URL {
        updateTask(workshopID) {
            $0.status = .downloading
            $0.currentFileName = url.lastPathComponent
        }
        let (tempURL, response) = try await urlSession.download(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw WorkshopDownloadError.httpError(code, url.lastPathComponent)
        }

        let fm = FileManager.default
        let stagingRoot = outputRoot
            .appendingPathComponent(".staging", isDirectory: true)
            .appendingPathComponent(String(workshopID), isDirectory: true)
        if fm.fileExists(atPath: stagingRoot.path) {
            try fm.removeItem(at: stagingRoot)
        }
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let rawName = response.suggestedFilename ?? url.lastPathComponent
        let safeName = rawName.isEmpty ? "workshop_file.bin" : rawName
        let destFile = try DepotManifest.validatedDestinationURL(for: safeName, under: stagingRoot)
        try fm.moveItem(at: tempURL, to: destFile)

        let finalURL = outputRoot.appendingPathComponent(String(workshopID), isDirectory: true)
        try fm.createDirectory(at: outputRoot, withIntermediateDirectories: true)
        if fm.fileExists(atPath: finalURL.path) {
            try fm.removeItem(at: finalURL)
        }
        try fm.moveItem(at: stagingRoot, to: finalURL)
        return finalURL
    }

    // MARK: - State updates

    private func updateTask(_ workshopID: UInt64, mutate: (inout SteamDownloadTask) -> Void) {
        guard let idx = tasks.firstIndex(where: { $0.workshopID == workshopID }) else { return }
        mutate(&tasks[idx])
        tasksByID[workshopID] = tasks[idx]
        recomputeAggregates()
    }

    private func recomputeAggregates() {
        var active = 0
        var sum = 0.0
        var countable = 0
        for task in tasks {
            switch task.status {
            case .queued, .resolving, .downloading, .validating:
                active += 1
                sum += task.progress
                countable += 1
            case .completed:
                sum += 1.0
                countable += 1
            case .failed, .cancelled:
                break
            }
        }
        activeCount = active
        totalProgress = countable > 0 ? sum / Double(countable) : 0
    }
}

private final class DownloadSpeedTracker: @unchecked Sendable {
    private var lastSampleTime = Date()
    private var bytesSinceSample: Int64 = 0
    private var smoothedSpeed: Double = 0

    func record(bytes: Int64, totalDownloaded: Int64, totalExpected: Int64) -> (speed: Double, eta: Double?) {
        let now = Date()
        bytesSinceSample += bytes
        let dt = now.timeIntervalSince(lastSampleTime)
        if dt >= 0.4 {
            let instant = Double(bytesSinceSample) / dt
            smoothedSpeed = smoothedSpeed <= 0 ? instant : (smoothedSpeed * 0.6 + instant * 0.4)
            bytesSinceSample = 0
            lastSampleTime = now
        }
        let eta: Double?
        if smoothedSpeed > 1 && totalExpected > totalDownloaded {
            eta = Double(totalExpected - totalDownloaded) / smoothedSpeed
        } else {
            eta = nil
        }
        return (smoothedSpeed, eta)
    }
}
