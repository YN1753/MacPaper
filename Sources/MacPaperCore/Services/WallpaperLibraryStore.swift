import Darwin
import Foundation

public enum LibraryStoreError: Error, LocalizedError, Sendable {
    case unsupportedFile(URL)
    case invalidFolder(URL)
    case copyFailed(URL, String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFile(let url):
            return "Unsupported wallpaper file or folder: \(url.lastPathComponent)"
        case .invalidFolder(let url):
            return "The selected folder does not contain a valid wallpaper or project.json: \(url.path)"
        case .copyFailed(let url, let reason):
            return "Failed to import \(url.lastPathComponent): \(reason)"
        }
    }
}

private struct PersistedLibraryState: Codable {
    var externalFolderPaths: [String] = []
    var favoriteIDs: [String] = []
    var playlists: [WallpaperPlaylist] = []
    var presets: [WallpaperPreset] = []
    var displayAssignments: [String: DisplayAssignment] = [:]
    var performanceSettings: PerformanceSettings = PerformanceSettings()

    init(
        externalFolderPaths: [String] = [],
        favoriteIDs: [String] = [],
        playlists: [WallpaperPlaylist] = [],
        presets: [WallpaperPreset] = [],
        displayAssignments: [String: DisplayAssignment] = [:],
        performanceSettings: PerformanceSettings = PerformanceSettings()
    ) {
        self.externalFolderPaths = externalFolderPaths
        self.favoriteIDs = favoriteIDs
        self.playlists = playlists
        self.presets = presets
        self.displayAssignments = displayAssignments
        self.performanceSettings = performanceSettings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.externalFolderPaths = try container.decodeIfPresent([String].self, forKey: .externalFolderPaths) ?? []
        self.favoriteIDs = try container.decodeIfPresent([String].self, forKey: .favoriteIDs) ?? []
        self.playlists = try container.decodeIfPresent([WallpaperPlaylist].self, forKey: .playlists) ?? []
        self.presets = try container.decodeIfPresent([WallpaperPreset].self, forKey: .presets) ?? []
        self.displayAssignments = try container.decodeIfPresent([String: DisplayAssignment].self, forKey: .displayAssignments) ?? [:]
        self.performanceSettings = try container.decodeIfPresent(PerformanceSettings.self, forKey: .performanceSettings) ?? PerformanceSettings()
    }
}

private struct CachedDirectorySize: Sendable {
    let mtime: Date
    let sizeBytes: Int64
}

/// Manages `DispatchSourceFileSystemObject` watchers cleanly across Swift 6 isolation boundaries.
private final class DirectoryWatcherGroup: @unchecked Sendable {
    private var sources: [DispatchSourceFileSystemObject] = []
    private let queue = DispatchQueue(label: "com.macpaper.library-watcher", qos: .utility)

    deinit {
        stopAll()
    }

    func updateWatchedURLs(_ urls: [URL], onChange: @escaping @Sendable () -> Void) {
        stopAll()
        let fm = FileManager.default
        var seen = Set<String>()

        for url in urls {
            let standardized = url.standardizedFileURL
            guard seen.insert(standardized.path).inserted else { continue }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: standardized.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            let fd = open(standardized.path, O_EVTONLY)
            guard fd >= 0 else { continue }

            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .delete, .rename, .extend, .attrib],
                queue: queue
            )
            source.setEventHandler {
                onChange()
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()
            sources.append(source)
        }
    }

    func stopAll() {
        let current = sources
        sources.removeAll()
        for source in current {
            source.cancel()
        }
    }
}

@MainActor
public final class WallpaperLibraryStore: ObservableObject {
    public static let supportedVideoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv"]

    @Published public private(set) var wallpapers: [WallpaperItem] = []
    @Published public private(set) var steamWorkshopRoots: [URL] = []
    @Published public private(set) var externalFolders: [URL] = []
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var isGeneratingSamples: Bool = false
    @Published public private(set) var lastScanDate: Date?
    @Published public private(set) var lastError: String?

    @Published public var favoriteIDs: Set<String> = []
    @Published public var playlists: [WallpaperPlaylist] = []
    @Published public var presets: [WallpaperPreset] = []
    @Published public var displayAssignments: [String: DisplayAssignment] = [:]
    @Published public var performanceSettings: PerformanceSettings = PerformanceSettings()

    public let appSupportURL: URL
    public let importedDirectoryURL: URL
    public let samplesDirectoryURL: URL
    public let workshopDirectoryURL: URL
    public let stateFileURL: URL
    public let steamLocator: SteamLibraryLocator

    /// Optional hook plugged in by the app layer (`MacPaperSceneEngine.SampleSceneGenerator`)
    /// so `MacPaperCore` stays completely decoupled from Metal/SceneEngine.
    public var sceneSampleBuilder: SampleWallpaperGenerator.SceneSampleBuilder?

    private let watcher = DirectoryWatcherGroup()
    private var watchedFolderPathSet: Set<String> = []
    private var directorySizeCache: [String: CachedDirectorySize] = [:]
    private var pendingRescan = false
    private var debounceTask: Task<Void, Never>?
    private var saveDebounceTask: Task<Void, Never>?
    private let customSteamRootURL: URL?

    public init(
        appSupportURL: URL? = nil,
        steamRootURL: URL? = nil,
        steamLocator: SteamLibraryLocator = SteamLibraryLocator(),
        sceneSampleBuilder: SampleWallpaperGenerator.SceneSampleBuilder? = nil,
        autoScanOnInit: Bool = false
    ) {
        let resolvedAppSupport = appSupportURL ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacPaper", isDirectory: true)

        self.appSupportURL = resolvedAppSupport.standardizedFileURL
        self.importedDirectoryURL = resolvedAppSupport.appendingPathComponent("Imported", isDirectory: true).standardizedFileURL
        self.samplesDirectoryURL = resolvedAppSupport.appendingPathComponent("Samples", isDirectory: true).standardizedFileURL
        self.workshopDirectoryURL = resolvedAppSupport.appendingPathComponent("Workshop/431960", isDirectory: true).standardizedFileURL
        self.stateFileURL = resolvedAppSupport.appendingPathComponent("library_state.json").standardizedFileURL
        self.steamLocator = steamLocator
        self.customSteamRootURL = steamRootURL
        self.sceneSampleBuilder = sceneSampleBuilder

        ensureManagedDirectories()
        loadState()
        refreshSteamRoots()

        if autoScanOnInit {
            Task { @MainActor [weak self] in
                await self?.scanAllLibraries()
                self?.startWatchingDirectories()
            }
        }
    }

    public var allWatchedFolders: [URL] {
        [workshopDirectoryURL] + steamWorkshopRoots + externalFolders + [importedDirectoryURL, samplesDirectoryURL]
    }

    public func isWorkshopItemInstalled(_ workshopID: String) -> Bool {
        installedWallpaper(forWorkshopID: workshopID) != nil
    }

    public func installedWallpaper(forWorkshopID workshopID: String) -> WallpaperItem? {
        let trimmed = workshopID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return wallpapers.first { $0.workshopID == trimmed || $0.id == "workshop-\(trimmed)" }
    }

    @discardableResult
    public func ingestDownloadedWorkshopItem(at directoryURL: URL, workshopID: String) async -> WallpaperItem? {
        let cleanedID = workshopID.trimmingCharacters(in: .whitespacesAndNewlines)
        let standardized = directoryURL.standardizedFileURL
        guard !cleanedID.isEmpty else { return nil }

        ensureManagedDirectories()

        let parsedItem: WallpaperItem? = await Task.detached(priority: .userInitiated) {
            try? ProjectJSONParser.parseDirectory(standardized, source: .steamLocal, computeDirectorySize: true)
        }.value

        guard let parsed = parsedItem else {
            return nil
        }

        var previewURL = parsed.previewURL
        if previewURL == nil, parsed.type == .video, let entryURL = parsed.entryFileURL {
            let generatedPreview = standardized.appendingPathComponent("preview.jpg")
            let created = await SampleWallpaperGenerator.generateVideoThumbnail(
                from: entryURL,
                outputURL: generatedPreview
            )
            if created {
                previewURL = generatedPreview
            }
        }

        let item = WallpaperItem(
            id: "workshop-\(cleanedID)",
            title: parsed.title,
            type: parsed.type,
            directoryURL: standardized,
            entryFileURL: parsed.entryFileURL,
            previewURL: previewURL,
            descriptionText: parsed.descriptionText,
            tags: parsed.tags,
            contentRating: parsed.contentRating,
            workshopID: cleanedID,
            source: .steamLocal,
            isFavorite: favoriteIDs.contains("workshop-\(cleanedID)"),
            isPreset: parsed.isPreset,
            dependencyID: parsed.dependencyID,
            properties: parsed.properties,
            fileSizeBytes: parsed.fileSizeBytes,
            addedAt: parsed.addedAt
        )

        upsertWallpaper(item, preserveExistingAddedAt: true, sortAfter: true)
        return wallpaper(withID: item.id) ?? item
    }

    public func wallpaper(withID id: String) -> WallpaperItem? {
        wallpapers.first(where: { $0.id == id })
    }

    public func itemCount(inFolder folderURL: URL) -> Int {
        let prefix = folderURL.standardizedFileURL.path
        return wallpapers.filter { item in
            let itemPath = item.directoryURL.standardizedFileURL.path
            return itemPath == prefix || itemPath.hasPrefix(prefix + "/")
        }.count
    }

    // MARK: - Discovery & Concurrent Scanning

    public func refreshSteamRoots() {
        let root = customSteamRootURL ?? SteamLibraryLocator.defaultMacSteamRoot
        steamWorkshopRoots = steamLocator.discoverLocalWorkshopDirectories(steamRoot: root)
    }

    public func scanAllLibraries() async {
        if isScanning {
            pendingRescan = true
            return
        }
        isScanning = true
        lastError = nil
        defer {
            isScanning = false
            lastScanDate = Date()
        }

        repeat {
            pendingRescan = false
            ensureManagedDirectories()
            refreshSteamRoots()

            var scanTargets: [(URL, WallpaperSource)] = [(workshopDirectoryURL, .steamLocal)]
            for url in steamWorkshopRoots {
                scanTargets.append((url, .steamLocal))
            }
            for url in externalFolders {
                scanTargets.append((url, .externalFolder))
            }
            scanTargets.append((importedDirectoryURL, .imported))
            scanTargets.append((samplesDirectoryURL, .sample))

            let existingAddedDates = Dictionary(uniqueKeysWithValues: wallpapers.map { ($0.id, $0.addedAt) })
            let currentFavorites = favoriteIDs
            let sizeCacheSnapshot = directorySizeCache

            let (discovered, updatedSizeCache) = await Task.detached(priority: .userInitiated) {
                await Self.scanDirectoriesConcurrently(targets: scanTargets, sizeCache: sizeCacheSnapshot)
            }.value

            directorySizeCache = updatedSizeCache

            // Deduplicate by ID (and canonical directory path), preserving favorites & added dates
            var seenIDs = Set<String>()
            var seenPaths = Set<String>()
            var merged: [WallpaperItem] = []
            merged.reserveCapacity(discovered.count)

            for var item in discovered {
                let pathKey = item.directoryURL.standardizedFileURL.path
                guard !seenPaths.contains(pathKey), !seenIDs.contains(item.id) else { continue }
                seenPaths.insert(pathKey)
                seenIDs.insert(item.id)
                item.isFavorite = currentFavorites.contains(item.id)
                if let oldDate = existingAddedDates[item.id] {
                    item.addedAt = oldDate
                }
                merged.append(item)
            }

            Self.sortWallpapers(&merged)
            wallpapers = merged
            updateWatchersIfNeeded()
        } while pendingRescan
    }

    nonisolated private static func scanDirectoriesConcurrently(
        targets: [(URL, WallpaperSource)],
        sizeCache: [String: CachedDirectorySize]
    ) async -> ([WallpaperItem], [String: CachedDirectorySize]) {
        let candidateDirs = collectCandidateWallpaperDirectories(from: targets)
        guard !candidateDirs.isEmpty else { return ([], [:]) }

        return await withTaskGroup(of: (WallpaperItem, String, CachedDirectorySize)?.self) { group in
            for (dirURL, source) in candidateDirs {
                group.addTask {
                    let pathKey = dirURL.standardizedFileURL.path
                    let mtime = (try? dirURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    if let cached = sizeCache[pathKey], cached.mtime == mtime {
                        guard var item = try? ProjectJSONParser.parseDirectory(dirURL, source: source, computeDirectorySize: false) else {
                            return nil
                        }
                        item.fileSizeBytes = cached.sizeBytes
                        return (item, pathKey, cached)
                    }
                    guard let item = try? ProjectJSONParser.parseDirectory(dirURL, source: source, computeDirectorySize: true) else {
                        return nil
                    }
                    return (item, pathKey, CachedDirectorySize(mtime: mtime, sizeBytes: item.fileSizeBytes))
                }
            }
            var items: [WallpaperItem] = []
            var nextCache: [String: CachedDirectorySize] = [:]
            for await entry in group {
                if let (item, pathKey, cached) = entry {
                    items.append(item)
                    nextCache[pathKey] = cached
                }
            }
            return (items, nextCache)
        }
    }

    nonisolated private static func collectCandidateWallpaperDirectories(
        from targets: [(URL, WallpaperSource)]
    ) -> [(URL, WallpaperSource)] {
        let fm = FileManager.default
        var results: [(URL, WallpaperSource)] = []
        var seenPaths = Set<String>()

        func appendCandidate(_ dirURL: URL, source: WallpaperSource) {
            let standardized = dirURL.standardizedFileURL
            if seenPaths.insert(standardized.path).inserted {
                results.append((standardized, source))
            }
        }

        for (root, source) in targets {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
                continue
            }

            if fm.fileExists(atPath: root.appendingPathComponent("project.json").path) {
                appendCandidate(root, source: source)
                continue
            }

            guard let children = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }

            for child in children {
                var childIsDir: ObjCBool = false
                guard fm.fileExists(atPath: child.path, isDirectory: &childIsDir), childIsDir.boolValue else {
                    continue
                }
                if fm.fileExists(atPath: child.appendingPathComponent("project.json").path) {
                    appendCandidate(child, source: source)
                } else if source == .externalFolder,
                          let nested = try? fm.contentsOfDirectory(
                              at: child,
                              includingPropertiesForKeys: [.isDirectoryKey],
                              options: [.skipsHiddenFiles]
                          ) {
                    // Support 1 extra level of nesting for copied Windows Steam/Wallpaper Engine trees
                    for sub in nested {
                        if fm.fileExists(atPath: sub.appendingPathComponent("project.json").path) {
                            appendCandidate(sub, source: source)
                        }
                    }
                }
            }
        }
        return results
    }

    // MARK: - Live Directory Watching

    public func startWatchingDirectories() {
        let folders = allWatchedFolders
        watchedFolderPathSet = Set(folders.map { $0.standardizedFileURL.path })
        watcher.updateWatchedURLs(folders) { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedScan()
            }
        }
    }

    private func updateWatchersIfNeeded() {
        let nextSet = Set(allWatchedFolders.map { $0.standardizedFileURL.path })
        if nextSet != watchedFolderPathSet {
            startWatchingDirectories()
        }
    }

    public func stopWatchingDirectories() {
        debounceTask?.cancel()
        debounceTask = nil
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        watchedFolderPathSet.removeAll()
        watcher.stopAll()
    }

    private func scheduleDebouncedScan() {
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await self?.scanAllLibraries()
        }
    }

    // MARK: - Folder Management

    @discardableResult
    public func addExternalFolder(_ url: URL) async -> Bool {
        let standardized = url.standardizedFileURL
        guard SteamLibraryLocator.isValidWallpaperOrContainerFolder(standardized) else {
            lastError = "Selected path is not a valid folder: \(standardized.path)"
            return false
        }
        if !externalFolders.contains(where: { $0.standardizedFileURL.path == standardized.path }) {
            externalFolders.append(standardized)
            saveState()
        }
        await scanAllLibraries()
        return true
    }

    public func removeExternalFolder(_ url: URL) async {
        let targetPath = url.standardizedFileURL.path
        externalFolders.removeAll { $0.standardizedFileURL.path == targetPath }
        saveState()
        await scanAllLibraries()
    }

    // MARK: - Importing Wallpapers & Videos

    public func importURLs(_ urls: [URL]) async throws -> [WallpaperItem] {
        var imported: [WallpaperItem] = []
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                continue
            }
            if isDir.boolValue {
                let item = try await importWallpaperFolder(at: url)
                imported.append(item)
            } else if Self.supportedVideoExtensions.contains(url.pathExtension.lowercased()) {
                let item = try await importVideo(at: url)
                imported.append(item)
            } else {
                throw LibraryStoreError.unsupportedFile(url)
            }
        }
        await scanAllLibraries()
        return imported
    }

    public func importVideo(at videoURL: URL, title: String? = nil) async throws -> WallpaperItem {
        let ext = videoURL.pathExtension.lowercased()
        guard Self.supportedVideoExtensions.contains(ext) else {
            throw LibraryStoreError.unsupportedFile(videoURL)
        }

        ensureManagedDirectories()
        let baseName = videoURL.deletingPathExtension().lastPathComponent
        let sanitizedSlug = Self.sanitizeSlug(baseName)
        let folderName = "\(sanitizedSlug)-\(String(ProjectJSONParser.stableHash(videoURL.path).prefix(6)))"
        let destFolder = importedDirectoryURL.appendingPathComponent(folderName, isDirectory: true)

        let fm = FileManager.default
        if !fm.fileExists(atPath: destFolder.path) {
            try fm.createDirectory(at: destFolder, withIntermediateDirectories: true)
        }

        let destVideoURL = destFolder.appendingPathComponent(videoURL.lastPathComponent)
        let srcPath = videoURL.standardizedFileURL.path
        let dstPath = destVideoURL.standardizedFileURL.path
        if srcPath != dstPath {
            if fm.fileExists(atPath: destVideoURL.path) {
                try fm.removeItem(at: destVideoURL)
            }
            do {
                try fm.copyItem(at: videoURL, to: destVideoURL)
            } catch {
                throw LibraryStoreError.copyFailed(videoURL, error.localizedDescription)
            }
        }

        let previewURL = destFolder.appendingPathComponent("preview.jpg")
        let didCreatePreview = await SampleWallpaperGenerator.generateVideoThumbnail(
            from: destVideoURL,
            outputURL: previewURL
        )

        let resolvedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
            : baseName

        var projectJSON: [String: Any] = [
            "title": resolvedTitle,
            "type": "video",
            "file": videoURL.lastPathComponent,
            "description": "Imported local video wallpaper.",
            "tags": ["Imported", "Video"],
            "contentrating": "Everyone"
        ]
        if didCreatePreview {
            projectJSON["preview"] = "preview.jpg"
        }

        let projectData = try JSONSerialization.data(withJSONObject: projectJSON, options: [.prettyPrinted, .sortedKeys])
        try projectData.write(to: destFolder.appendingPathComponent("project.json"), options: .atomic)

        let item = try ProjectJSONParser.parseDirectory(destFolder, source: .imported, computeDirectorySize: true)
        upsertWallpaper(item, preserveExistingAddedAt: true, sortAfter: true)
        return wallpaper(withID: item.id) ?? item
    }

    public func importWallpaperFolder(at folderURL: URL) async throws -> WallpaperItem {
        let fm = FileManager.default
        let projectURL = folderURL.appendingPathComponent("project.json")
        guard fm.fileExists(atPath: projectURL.path) else {
            throw LibraryStoreError.invalidFolder(folderURL)
        }

        // Validate before copying
        let parsed = try ProjectJSONParser.parseDirectory(folderURL, source: .imported, computeDirectorySize: false)

        ensureManagedDirectories()
        let folderName = "\(Self.sanitizeSlug(parsed.title))-\(String(ProjectJSONParser.stableHash(folderURL.path).prefix(6)))"
        let destFolder = importedDirectoryURL.appendingPathComponent(folderName, isDirectory: true)
        let srcFolderPath = folderURL.standardizedFileURL.path
        let dstFolderPath = destFolder.standardizedFileURL.path
        if srcFolderPath != dstFolderPath
            && !dstFolderPath.hasPrefix(srcFolderPath + "/")
            && !srcFolderPath.hasPrefix(dstFolderPath + "/") {
            if fm.fileExists(atPath: destFolder.path) {
                try fm.removeItem(at: destFolder)
            }
            do {
                try fm.copyItem(at: folderURL, to: destFolder)
            } catch {
                throw LibraryStoreError.copyFailed(folderURL, error.localizedDescription)
            }
        }

        let item = try ProjectJSONParser.parseDirectory(destFolder, source: .imported, computeDirectorySize: true)
        upsertWallpaper(item, preserveExistingAddedAt: true, sortAfter: true)
        return wallpaper(withID: item.id) ?? item
    }

    public func removeWallpaper(_ item: WallpaperItem, deleteFilesIfManaged: Bool = false) async {
        if deleteFilesIfManaged {
            let itemPath = item.directoryURL.standardizedFileURL.path
            let isInsideManaged = itemPath.hasPrefix(importedDirectoryURL.path + "/")
                || itemPath.hasPrefix(samplesDirectoryURL.path + "/")
                || itemPath.hasPrefix(workshopDirectoryURL.path + "/")
            if isInsideManaged {
                try? FileManager.default.removeItem(at: item.directoryURL)
            }
        }
        favoriteIDs.remove(item.id)
        wallpapers.removeAll { $0.id == item.id }
        for idx in playlists.indices {
            playlists[idx].wallpaperIDs.removeAll { $0 == item.id }
        }
        presets.removeAll { $0.wallpaperID == item.id }
        let staleScreens = displayAssignments.filter { $0.value.wallpaperID == item.id }.map(\.key)
        for screenID in staleScreens {
            displayAssignments.removeValue(forKey: screenID)
        }
        directorySizeCache.removeValue(forKey: item.directoryURL.standardizedFileURL.path)
        saveState()
    }

    // MARK: - Sample Pack Generation

    @discardableResult
    public func generateSamplePack() async throws -> [WallpaperItem] {
        guard !isGeneratingSamples else { return [] }
        isGeneratingSamples = true
        lastError = nil
        defer { isGeneratingSamples = false }

        ensureManagedDirectories()
        let items = try await SampleWallpaperGenerator.generateAllSamples(
            in: samplesDirectoryURL,
            sceneSampleBuilder: sceneSampleBuilder
        )
        await scanAllLibraries()
        return items
    }

    // MARK: - Favorites, Playlists, Presets, Assignments, Settings

    public func toggleFavorite(wallpaperID: String) {
        let nowFavorite = !favoriteIDs.contains(wallpaperID)
        setFavorite(nowFavorite, for: wallpaperID)
    }

    public func setFavorite(_ isFavorite: Bool, for wallpaperID: String) {
        if isFavorite {
            favoriteIDs.insert(wallpaperID)
        } else {
            favoriteIDs.remove(wallpaperID)
        }
        if let idx = wallpapers.firstIndex(where: { $0.id == wallpaperID }) {
            wallpapers[idx].isFavorite = isFavorite
        }
        saveState()
    }

    public func addPlaylist(_ playlist: WallpaperPlaylist) {
        playlists.append(playlist)
        saveState()
    }

    public func updatePlaylist(_ playlist: WallpaperPlaylist) {
        if let idx = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[idx] = playlist
        } else {
            playlists.append(playlist)
        }
        saveState()
    }

    public func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        saveState()
    }

    public func savePreset(_ preset: WallpaperPreset) {
        if let idx = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[idx] = preset
        } else {
            presets.append(preset)
        }
        saveState()
    }

    public func deletePreset(id: String) {
        presets.removeAll { $0.id == id }
        saveState()
    }

    public func assignment(for screenID: String) -> DisplayAssignment? {
        displayAssignments[screenID]
    }

    public func setAssignment(_ assignment: DisplayAssignment) {
        displayAssignments[assignment.screenID] = assignment
        saveState()
    }

    public func removeAssignment(for screenID: String) {
        displayAssignments.removeValue(forKey: screenID)
        saveState()
    }

    public func updatePerformanceSettings(_ transform: (inout PerformanceSettings) -> Void) {
        var copy = performanceSettings
        transform(&copy)
        performanceSettings = copy
        saveState()
    }

    public func markWebWallpaperTrusted(_ wallpaperID: String, trusted: Bool = true) {
        updatePerformanceSettings { settings in
            if trusted {
                settings.trustedWebWallpaperIDs.insert(wallpaperID)
            } else {
                settings.trustedWebWallpaperIDs.remove(wallpaperID)
            }
        }
    }

    public func isWebWallpaperTrusted(_ wallpaperID: String) -> Bool {
        performanceSettings.trustedWebWallpaperIDs.contains(wallpaperID)
    }

    public func applySteamMetadata(_ metadataByID: [String: SteamWorkshopMetadata]) {
        var updated = wallpapers
        for idx in updated.indices {
            guard let workshopID = updated[idx].workshopID,
                  let meta = metadataByID[workshopID] else { continue }
            if let title = meta.title, !title.isEmpty {
                updated[idx].title = title
            }
            if let desc = meta.descriptionText, !desc.isEmpty {
                updated[idx].descriptionText = desc
            }
            if !meta.tags.isEmpty {
                updated[idx].tags = meta.tags
            }
        }
        wallpapers = updated
    }

    // MARK: - Persistence

    /// Schedules a debounced (300ms) atomic save of `library_state.json`.
    /// Ideal for rapid slider/adjustment updates.
    public func scheduleSaveState() {
        saveDebounceTask?.cancel()
        saveDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            self?.saveState()
        }
    }

    public func saveState() {
        saveDebounceTask?.cancel()
        saveDebounceTask = nil
        ensureManagedDirectories()
        let state = PersistedLibraryState(
            externalFolderPaths: externalFolders.map { $0.standardizedFileURL.path },
            favoriteIDs: Array(favoriteIDs).sorted(),
            playlists: playlists,
            presets: presets,
            displayAssignments: displayAssignments,
            performanceSettings: performanceSettings
        )
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(state)
            try data.write(to: stateFileURL, options: .atomic)
        } catch {
            lastError = "Failed to save library state: \(error.localizedDescription)"
        }
    }

    public func loadState() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stateFileURL.path),
              let data = try? Data(contentsOf: stateFileURL) else {
            return
        }
        do {
            let state = try JSONDecoder().decode(PersistedLibraryState.self, from: data)
            externalFolders = state.externalFolderPaths.map { URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL }
            favoriteIDs = Set(state.favoriteIDs)
            playlists = state.playlists
            presets = state.presets
            displayAssignments = state.displayAssignments
            performanceSettings = state.performanceSettings
        } catch {
            let backupName = "library_state.corrupt-\(Int(Date().timeIntervalSince1970)).json"
            let backupURL = appSupportURL.appendingPathComponent(backupName)
            try? fm.copyItem(at: stateFileURL, to: backupURL)
            lastError = "Corrupt library_state.json backed up to \(backupName): \(error.localizedDescription)"
        }
    }

    // MARK: - Helpers

    private func ensureManagedDirectories() {
        let fm = FileManager.default
        for dir in [appSupportURL, importedDirectoryURL, samplesDirectoryURL, workshopDirectoryURL] {
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
    }

    private func upsertWallpaper(
        _ item: WallpaperItem,
        preserveExistingAddedAt: Bool = false,
        sortAfter: Bool = false
    ) {
        var next = item
        next.isFavorite = favoriteIDs.contains(item.id)
        if let idx = wallpapers.firstIndex(where: { $0.id == item.id }) {
            if preserveExistingAddedAt {
                next.addedAt = wallpapers[idx].addedAt
            }
            wallpapers[idx] = next
        } else {
            wallpapers.append(next)
        }
        if sortAfter {
            Self.sortWallpapers(&wallpapers)
        }
    }

    private static func sortWallpapers(_ items: inout [WallpaperItem]) {
        items.sort {
            if $0.isFavorite != $1.isFavorite { return $0.isFavorite && !$1.isFavorite }
            return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
        }
    }

    private static func sanitizeSlug(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = raw
            .lowercased()
            .components(separatedBy: allowed.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
        return cleaned.isEmpty ? "wallpaper" : String(cleaned.prefix(48))
    }
}
