import AppKit
import Combine
import CoreGraphics
import Foundation
import MacPaperCore
import MacPaperRenderers
import MacPaperSceneEngine
import MacPaperSteam
import SwiftUI
import UniformTypeIdentifiers

enum SidebarSection: Hashable, Identifiable {
    case all
    case favorites
    case type(WallpaperType)
    case workshopBrowse
    case steamSubscriptions
    case downloads
    case playlists
    case performance

    var id: String {
        switch self {
        case .all: return "all"
        case .favorites: return "favorites"
        case .type(let t): return "type-\(t.rawValue)"
        case .workshopBrowse: return "workshop-browse"
        case .steamSubscriptions: return "steam-subscriptions"
        case .downloads: return "downloads"
        case .playlists: return "playlists"
        case .performance: return "performance"
        }
    }

    var title: String {
        switch self {
        case .all: return "已安装壁纸"
        case .favorites: return "收藏"
        case .type(let t): return t.displayName
        case .workshopBrowse: return "浏览创意工坊"
        case .steamSubscriptions: return "Steam 订阅"
        case .downloads: return "下载管理"
        case .playlists: return "播放列表"
        case .performance: return "性能监控"
        }
    }

    var sfSymbol: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .favorites: return "heart"
        case .type(let t): return t.sfSymbol
        case .workshopBrowse: return "safari.fill"
        case .steamSubscriptions: return "icloud.and.arrow.down"
        case .downloads: return "arrow.down.circle"
        case .playlists: return "list.bullet.rectangle"
        case .performance: return "gauge.with.dots.needle.67percent"
        }
    }

    var isGallerySection: Bool {
        switch self {
        case .all, .favorites, .type: return true
        case .workshopBrowse, .steamSubscriptions, .downloads, .playlists, .performance: return false
        }
    }
}

enum WallpaperSortOption: String, CaseIterable, Identifiable {
    case title = "名称"
    case newest = "最近添加"
    case size = "文件大小"
    case type = "类型"

    var id: String { rawValue }
}

enum WorkshopTimeRange: UInt32, CaseIterable, Identifiable {
    case today = 1
    case week = 7
    case month = 30
    case quarter = 90
    case allTime = 0

    var id: UInt32 { rawValue }

    var displayName: String {
        switch self {
        case .today: return "今天"
        case .week: return "本周"
        case .month: return "本月"
        case .quarter: return "近 3 月"
        case .allTime: return "全部时间"
        }
    }
}

struct ConnectedDisplay: Identifiable, Hashable {
    let id: CGDirectDisplayID
    let screenID: String
    let name: String
    let resolutionText: String
    let isPrimary: Bool
    let index: Int

    var displayLabel: String {
        if isPrimary {
            return "\(name)（主显示器 · \(resolutionText)）"
        }
        return "\(name) #\(index)（\(resolutionText)）"
    }
}

@MainActor
final class AppViewModel: ObservableObject {
    let libraryStore: WallpaperLibraryStore
    let coordinator: DesktopWallpaperCoordinator
    let governor: PerformanceGovernor
    let telemetryModel: TelemetryViewModel
    let keychain: KeychainStore
    let steamClient: OptionalSteamMetadataClient
    let steamSession: SteamSessionManager
    let downloadManager: WorkshopDownloadManager
    let updater: AppUpdater

    @Published var selectedSection: SidebarSection = .all
    @Published var searchText: String = ""
    @Published var sortOption: WallpaperSortOption = .title
    @Published var selectedWallpaperID: String?
    @Published var selectedDisplayID: CGDirectDisplayID?
    @Published var showInspector: Bool = true
    @Published var searchFocusTrigger: Int = 0

    @Published private(set) var filteredWallpapers: [WallpaperItem] = []
    @Published private(set) var navigationSubtitle: String = ""
    @Published var connectedDisplays: [ConnectedDisplay] = []
    @Published var statusMessage: String?
    @Published var statusIsError: Bool = false
    @Published var isFetchingSteamMetadata: Bool = false
    @Published var hasConfiguredSteamKey: Bool = false

    // Steam UI state
    @Published var isShowingSteamLogin: Bool = false
    @Published var isShowingUpdateSheet: Bool = false
    @Published var managedWorkshopStorageBytes: Int64 = 0

    // Steam Workshop Browse state
    @Published var browseResults: [SteamWorkshopItem] = []
    @Published var browseTotal: UInt32 = 0
    @Published var browseNextCursor: String = "*"
    @Published var isBrowsingWorkshop: Bool = false
    @Published var browseError: String?
    @Published var browseQueryType: SteamWorkshopQueryType = .trend
    @Published var browseTimeRange: WorkshopTimeRange = .week
    @Published var browseSearchText: String = ""
    @Published var browseTypeFilter: String = "All" // All, Scene, Video, Web
    @Published var browseSelectedTags: Set<String> = []
    @Published var includeQuestionable: Bool = false
    @Published var includeMature: Bool = false
    @Published var pendingSubscriptionIDs: Set<UInt64> = []

    // Web trust prompt state
    @Published var pendingWebTrustItem: WallpaperItem?
    private var pendingWebTrustDisplayID: CGDirectDisplayID?
    private var pendingWebTrustApplyAll: Bool = false

    // Drop target highlight
    @Published var isDropTargeted: Bool = false

    private var screenObserver: NSObjectProtocol?
    private var cancellables: Set<AnyCancellable> = []
    private var hasBootstrapped = false
    private var statusDismissToken: UUID?

    init() {
        let store = WallpaperLibraryStore(
            sceneSampleBuilder: { parentDir in
                try SampleSceneGenerator.generate(in: parentDir)
            },
            autoScanOnInit: false
        )
        let gov = PerformanceGovernor(settings: store.performanceSettings)
        let coord = DesktopWallpaperCoordinator(libraryStore: store, governor: gov)
        let kc = KeychainStore.shared
        let steam = SteamSessionManager(keychain: kc)
        let downloader = WorkshopDownloadManager(
            sessionManager: steam,
            outputRoot: store.workshopDirectoryURL
        )
        let telemetryVM = TelemetryViewModel(telemetryService: SystemTelemetry.shared)

        self.libraryStore = store
        self.governor = gov
        self.coordinator = coord
        self.telemetryModel = telemetryVM
        self.keychain = kc
        self.steamClient = OptionalSteamMetadataClient.shared
        self.steamSession = steam
        self.downloadManager = downloader
        self.updater = AppUpdater()
        self.hasConfiguredSteamKey = self.steamClient.hasConfiguredAPIKey

        // Wire completed Steam CDN downloads straight into Installed Wallpapers.
        // WorkshopDownloadManager awaits this BEFORE flipping task status to .completed.
        downloader.onDownloadCompleted = { [weak self] workshopID, directoryURL in
            guard let self else { return }
            let idString = String(workshopID)
            if let ingested = await self.libraryStore.ingestDownloadedWorkshopItem(at: directoryURL, workshopID: idString) {
                self.selectedWallpaperID = ingested.id
                self.showTransientStatus("已下载并导入 \"\(ingested.title)\"", isError: false)
            } else {
                await self.libraryStore.scanAllLibraries()
                self.showTransientStatus("已下载创意工坊项目 \(idString)", isError: false)
            }
            self.refreshManagedWorkshopStorage()
        }

        // Memoize filteredWallpapers instead of relaying all child objectWillChange storms.
        Publishers.CombineLatest4(
            store.$wallpapers,
            $selectedSection,
            $searchText,
            $sortOption
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] wallpapers, section, query, sort in
            self?.recomputeFilteredWallpapers(
                wallpapers: wallpapers,
                section: section,
                searchText: query,
                sortOption: sort
            )
        }
        .store(in: &cancellables)

        // Lightweight navigation subtitle updater (deduplicated; skips chunk/telemetry storms).
        Publishers.MergeMany(
            $selectedSection.map { _ in () }.eraseToAnyPublisher(),
            $filteredWallpapers.map(\.count).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            $browseTotal.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            steam.$authState.map { _ in () }.eraseToAnyPublisher(),
            steam.$subscriptions.map(\.count).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            downloader.$activeCount.removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            store.$playlists.map(\.count).removeDuplicates().map { _ in () }.eraseToAnyPublisher(),
            telemetryVM.$snapshot.map { Int(round($0.processMemoryMB)) }.removeDuplicates().map { _ in () }.eraseToAnyPublisher()
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.updateNavigationSubtitle()
        }
        .store(in: &cancellables)
        updateNavigationSubtitle()

        refreshConnectedDisplays()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshConnectedDisplays()
                self?.coordinator.refreshScreens()
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    func bootstrap() {
        guard !hasBootstrapped else { return }
        hasBootstrapped = true

        coordinator.startGovernor()
        telemetryModel.start(coordinator: coordinator)

        Task { @MainActor in
            await libraryStore.scanAllLibraries()
            libraryStore.startWatchingDirectories()
            coordinator.restoreAssignments(from: libraryStore)
            if let restoreError = coordinator.lastError, !restoreError.isEmpty {
                showTransientStatus("恢复上次壁纸失败：\(restoreError)", isError: true)
            }
            if selectedWallpaperID == nil {
                selectedWallpaperID = libraryStore.wallpapers.first?.id
            }
            telemetryModel.captureNow()
            refreshManagedWorkshopStorage()

            // Silently restore a saved Steam session from encrypted local store if present.
            if await steamSession.restoreSessionIfAvailable() {
                await refreshSteamSubscriptions(silent: true)
            }

            if libraryStore.performanceSettings.autoCheckForUpdates {
                await updater.checkForUpdates(userInitiated: false)
            }
        }
    }

    func checkForUpdatesManually() {
        isShowingUpdateSheet = true
        Task { @MainActor in
            await updater.checkForUpdates(userInitiated: true)
        }
    }

    func shutdown() {
        telemetryModel.stop()
        libraryStore.stopWatchingDirectories()
        libraryStore.saveState()
        coordinator.teardownAll()
    }

    // MARK: - Derived Data

    var selectedWallpaper: WallpaperItem? {
        guard let id = selectedWallpaperID else { return nil }
        return libraryStore.wallpaper(withID: id)
    }

    private func recomputeFilteredWallpapers(
        wallpapers: [WallpaperItem],
        section: SidebarSection,
        searchText: String,
        sortOption: WallpaperSortOption
    ) {
        var items = wallpapers

        switch section {
        case .all:
            break
        case .favorites:
            items = items.filter(\.isFavorite)
        case .type(let type):
            items = items.filter { $0.type == type }
        case .workshopBrowse, .steamSubscriptions, .downloads, .playlists, .performance:
            filteredWallpapers = []
            return
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            items = items.filter { item in
                item.title.lowercased().contains(query)
                    || item.descriptionText.lowercased().contains(query)
                    || item.tags.contains(where: { $0.lowercased().contains(query) })
                    || (item.workshopID?.lowercased().contains(query) ?? false)
                    || item.type.displayName.lowercased().contains(query)
            }
        }

        switch sortOption {
        case .title:
            items.sort {
                if $0.isFavorite != $1.isFavorite { return $0.isFavorite && !$1.isFavorite }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        case .newest:
            items.sort { $0.addedAt > $1.addedAt }
        case .size:
            items.sort { $0.fileSizeBytes > $1.fileSizeBytes }
        case .type:
            items.sort {
                if $0.type.rawValue != $1.type.rawValue { return $0.type.rawValue < $1.type.rawValue }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }

        filteredWallpapers = items
    }

    private func updateNavigationSubtitle() {
        let next: String
        if selectedSection.isGallerySection {
            next = "\(filteredWallpapers.count) 项"
        } else {
            switch selectedSection {
            case .workshopBrowse:
                next = steamSession.isLoggedIn ? "共 \(browseTotal) 项创意工坊壁纸" : "未登录 Steam"
            case .steamSubscriptions:
                next = steamSession.isLoggedIn ? "已同步 \(steamSession.subscriptions.count) 项订阅" : "未登录 Steam"
            case .downloads:
                next = "进行中 \(downloadManager.activeCount) 项"
            case .playlists:
                next = "\(libraryStore.playlists.count) 个播放列表"
            case .performance:
                let snap = telemetryModel.snapshot
                next = "\(snap.chipName) · \(Int(round(snap.processMemoryMB))) MB"
            default:
                next = ""
            }
        }
        if navigationSubtitle != next {
            navigationSubtitle = next
        }
    }

    func targetDisplayID() -> CGDirectDisplayID? {
        if let selectedDisplayID,
           connectedDisplays.contains(where: { $0.id == selectedDisplayID }) {
            return selectedDisplayID
        }
        return connectedDisplays.first?.id
    }

    func targetScreenID() -> String {
        guard let displayID = targetDisplayID(),
              let display = connectedDisplays.first(where: { $0.id == displayID }) else {
            return "all"
        }
        return display.screenID
    }

    func currentAssignment(for item: WallpaperItem) -> DisplayAssignment {
        let screenID = targetScreenID()
        if let displayID = targetDisplayID(),
           let session = coordinator.sessions[displayID],
           session.wallpaper.id == item.id {
            return session.assignment
        }
        if let stored = libraryStore.assignment(for: screenID),
           stored.wallpaperID == item.id {
            return stored
        }
        return DisplayAssignment(
            screenID: screenID,
            wallpaperID: item.id,
            fillMode: .fill,
            volume: 0.0,
            playbackRate: 1.0,
            fpsLimit: libraryStore.performanceSettings.targetFPS,
            brightness: 0.0,
            saturation: 1.0,
            contrast: 1.0,
            propertyOverrides: [:]
        )
    }

    // MARK: - Steam Actions

    func presentSteamLogin() {
        isShowingSteamLogin = true
    }

    func handleSteamLoginSucceeded() {
        guard isShowingSteamLogin else { return }
        isShowingSteamLogin = false
        if libraryStore.wallpapers.isEmpty {
            selectedSection = .steamSubscriptions
        }
        showTransientStatus("已登录 Steam 账号 \(steamSession.accountName ?? "")", isError: false)
        Task { @MainActor in
            await refreshSteamSubscriptions(silent: false)
        }
    }

    // MARK: - Workshop Browse & Subscribe

    func browseWorkshop(reset: Bool = true) async {
        guard steamSession.isLoggedIn else { return }
        if isBrowsingWorkshop { return }
        if !reset && (browseNextCursor.isEmpty || browseNextCursor == "*") {
            return
        }

        isBrowsingWorkshop = true
        browseError = nil
        defer { isBrowsingWorkshop = false }

        var requiredTags = Array(browseSelectedTags).sorted()
        if browseTypeFilter != "All" {
            requiredTags.append(browseTypeFilter)
        }

        var excludedTags: [String] = []
        if !includeQuestionable {
            excludedTags.append("Questionable")
        }
        if !includeMature {
            excludedTags.append("Mature")
        }

        let effectiveDays: UInt32
        switch browseQueryType {
        case .mostSubscribed, .topRated:
            effectiveDays = browseTimeRange == .allTime ? 0 : browseTimeRange.rawValue
        case .trend:
            effectiveDays = browseTimeRange == .allTime ? 7 : browseTimeRange.rawValue
        case .latest, .recentlyUpdated, .textSearch:
            effectiveDays = 0
        }

        let cursorToUse = reset ? "*" : browseNextCursor
        do {
            let result = try await steamSession.queryWorkshop(
                queryType: browseQueryType,
                searchText: browseSearchText.trimmingCharacters(in: .whitespacesAndNewlines),
                requiredTags: requiredTags,
                excludedTags: excludedTags,
                days: effectiveDays,
                cursor: cursorToUse,
                pageSize: 30
            )
            browseTotal = result.total
            browseNextCursor = result.nextCursor
            if reset {
                browseResults = result.items
            } else {
                let existing = Set(browseResults.map(\.workshopID))
                let fresh = result.items.filter { !existing.contains($0.workshopID) }
                browseResults.append(contentsOf: fresh)
            }
        } catch {
            browseError = error.localizedDescription
        }
    }

    func loadMoreWorkshop() async {
        await browseWorkshop(reset: false)
    }

    func toggleSubscription(for item: SteamWorkshopItem) {
        guard steamSession.isLoggedIn else {
            presentSteamLogin()
            return
        }
        let id = item.workshopID
        guard !pendingSubscriptionIDs.contains(id) else { return }
        pendingSubscriptionIDs.insert(id)

        let wasSubscribed = steamSession.isSubscribed(id)
        Task { @MainActor in
            defer { pendingSubscriptionIDs.remove(id) }
            do {
                if wasSubscribed {
                    try await steamSession.unsubscribe(workshopID: id)
                    showTransientStatus("已取消订阅 \"\(item.title)\"", isError: false)
                } else {
                    try await steamSession.subscribe(workshopID: id, itemHint: item)
                    showTransientStatus("已订阅 \"\(item.title)\"", isError: false)
                }
            } catch {
                showTransientStatus("操作失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func refreshSteamSubscriptions(silent: Bool = false) async {
        guard steamSession.isLoggedIn else { return }
        do {
            _ = try await steamSession.fetchSubscriptions()
            _ = try? await steamSession.fetchFavorites()
            if !silent {
                showTransientStatus("已同步 \(steamSession.subscriptions.count) 个订阅壁纸", isError: false)
            }
        } catch {
            if !silent {
                showTransientStatus("同步失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func signOutSteam() {
        Task { @MainActor in
            await steamSession.signOut()
            showTransientStatus("已退出 Steam 登录", isError: false)
        }
    }

    func downloadWorkshopItem(_ item: SteamWorkshopItem) {
        guard steamSession.isLoggedIn else {
            presentSteamLogin()
            return
        }
        downloadManager.enqueue(item)
        showTransientStatus("已加入下载队列：\"\(item.title)\"", isError: false)
    }

    func downloadByWorkshopInput(_ input: String) {
        guard steamSession.isLoggedIn else {
            presentSteamLogin()
            return
        }
        guard let workshopID = SteamSessionManager.parseWorkshopID(from: input) else {
            showTransientStatus("无法识别创意工坊 ID 或链接", isError: true)
            return
        }
        downloadManager.enqueue(workshopID: workshopID)
        selectedSection = .downloads
        showTransientStatus("正在解析创意工坊项目 \(workshopID)…", isError: false)
    }

    func applyInstalledWorkshopItem(workshopID: UInt64) {
        let idStr = String(workshopID)
        if let item = libraryStore.installedWallpaper(forWorkshopID: idStr) {
            applyWallpaper(item)
            return
        }
        // Fallback: if task completed on disk but library ingest hasn't caught up yet, ingest now.
        if let destURL = downloadManager.task(for: workshopID)?.destinationURL {
            Task { @MainActor in
                if let ingested = await libraryStore.ingestDownloadedWorkshopItem(at: destURL, workshopID: idStr) {
                    applyWallpaper(ingested)
                } else {
                    showTransientStatus("未能解析已下载壁纸目录（ID \(idStr)）", isError: true)
                }
            }
        } else {
            showTransientStatus("未在本地库中找到项目 \(idStr)", isError: true)
        }
    }

    func refreshManagedWorkshopStorage() {
        let url = libraryStore.workshopDirectoryURL
        Task.detached(priority: .utility) {
            let bytes = ProjectJSONParser.directorySize(of: url)
            await MainActor.run { [weak self] in
                self?.managedWorkshopStorageBytes = bytes
            }
        }
    }

    func revealWorkshopDirectory() {
        NSWorkspace.shared.activateFileViewerSelecting([libraryStore.workshopDirectoryURL])
    }

    // MARK: - Playback & Wallpaper Actions

    func requestSearchFocus() {
        if !selectedSection.isGallerySection && selectedSection != .steamSubscriptions {
            selectedSection = .all
        }
        searchFocusTrigger &+= 1
    }

    func applyWallpaper(_ item: WallpaperItem, to displayID: CGDirectDisplayID? = nil, allDisplays: Bool = false) {
        if item.type == .web && !libraryStore.isWebWallpaperTrusted(item.id) {
            pendingWebTrustItem = item
            pendingWebTrustDisplayID = displayID ?? targetDisplayID()
            pendingWebTrustApplyAll = allDisplays
            return
        }

        performApply(item, to: displayID, allDisplays: allDisplays)
    }

    func trustAndApplyPendingWeb() {
        guard let item = pendingWebTrustItem else { return }
        let displayID = pendingWebTrustDisplayID
        let allDisplays = pendingWebTrustApplyAll
        pendingWebTrustItem = nil
        pendingWebTrustDisplayID = nil
        pendingWebTrustApplyAll = false

        libraryStore.markWebWallpaperTrusted(item.id, trusted: true)
        performApply(item, to: displayID, allDisplays: allDisplays)
    }

    func cancelPendingWebTrust() {
        pendingWebTrustItem = nil
        pendingWebTrustDisplayID = nil
        pendingWebTrustApplyAll = false
    }

    private func performApply(_ item: WallpaperItem, to displayID: CGDirectDisplayID?, allDisplays: Bool) {
        if allDisplays {
            let ok = coordinator.apply(wallpaper: item, toAllDisplaysWith: 0.6)
            if ok {
                selectedWallpaperID = item.id
                showTransientStatus("已将 \"\(item.title)\" 应用到全部显示器", isError: false)
            } else {
                let reason = coordinator.lastError ?? "未知错误"
                showTransientStatus("应用壁纸失败：\(reason)", isError: true)
            }
        } else if let target = displayID ?? targetDisplayID() {
            let ok = coordinator.apply(wallpaper: item, to: target, assignment: nil, crossfadeDuration: 0.6)
            if ok {
                selectedWallpaperID = item.id
                let name = connectedDisplays.first(where: { $0.id == target })?.name ?? "显示器"
                showTransientStatus("已将 \"\(item.title)\" 应用到 \(name)", isError: false)
            } else {
                let reason = coordinator.lastError ?? "未知错误"
                showTransientStatus("应用壁纸失败：\(reason)", isError: true)
            }
        } else {
            showTransientStatus("未检测到可用显示器", isError: true)
        }
    }

    func clearDisplay(_ displayID: CGDirectDisplayID) {
        coordinator.clearDisplay(displayID)
        if let display = connectedDisplays.first(where: { $0.id == displayID }) {
            libraryStore.removeAssignment(for: display.screenID)
        }
    }

    func updateAssignment(_ assignment: DisplayAssignment, applyToAllMatchingSessions: Bool = false) {
        libraryStore.displayAssignments[assignment.screenID] = assignment
        libraryStore.scheduleSaveState()

        if applyToAllMatchingSessions {
            for session in coordinator.sessions.values where session.wallpaper.id == assignment.wallpaperID {
                var synced = assignment
                synced.screenID = session.screenID
                libraryStore.displayAssignments[session.screenID] = synced
                coordinator.updateAssignment(synced, for: session.displayID)
            }
        } else if let displayID = targetDisplayID(),
                  let session = coordinator.sessions[displayID],
                  session.wallpaper.id == assignment.wallpaperID {
            coordinator.updateAssignment(assignment, for: displayID)
        }
    }

    func updateProperty(key: String, value: WallpaperPropertyValue, for item: WallpaperItem) {
        var assignment = currentAssignment(for: item)
        assignment.propertyOverrides[key] = value
        libraryStore.displayAssignments[assignment.screenID] = assignment
        libraryStore.scheduleSaveState()

        for session in coordinator.sessions.values where session.wallpaper.id == item.id {
            coordinator.updateProperties([key: value], for: session.displayID)
        }
    }

    func resetProperties(for item: WallpaperItem) {
        var assignment = currentAssignment(for: item)
        assignment.propertyOverrides = [:]
        libraryStore.displayAssignments[assignment.screenID] = assignment
        libraryStore.scheduleSaveState()

        let defaults = item.defaultPropertyValues
        for session in coordinator.sessions.values where session.wallpaper.id == item.id {
            coordinator.updateProperties(defaults, for: session.displayID)
        }
    }

    func toggleFavorite(_ item: WallpaperItem) {
        libraryStore.toggleFavorite(wallpaperID: item.id)
    }

    func removeWallpaper(_ item: WallpaperItem) {
        for session in coordinator.sessions.values where session.wallpaper.id == item.id {
            coordinator.clearDisplay(session.displayID)
        }
        if selectedWallpaperID == item.id {
            selectedWallpaperID = nil
        }
        let workshopPrefix = libraryStore.workshopDirectoryURL.standardizedFileURL.path + "/"
        let itemPath = item.directoryURL.standardizedFileURL.path
        let managed = (item.source == .imported) || itemPath.hasPrefix(workshopPrefix)
        Task { @MainActor in
            await libraryStore.removeWallpaper(item, deleteFilesIfManaged: managed)
            refreshManagedWorkshopStorage()
        }
    }

    func revealInFinder(_ item: WallpaperItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.directoryURL])
    }

    // MARK: - Library Operations

    func rescanLibraries() {
        Task { @MainActor in
            await libraryStore.scanAllLibraries()
            refreshManagedWorkshopStorage()
            showTransientStatus("已扫描 \(libraryStore.wallpapers.count) 个壁纸", isError: false)
        }
    }

    func generateSamples() {
        Task { @MainActor in
            do {
                let items = try await libraryStore.generateSamplePack()
                if let first = items.first {
                    selectedWallpaperID = first.id
                }
                showTransientStatus("已生成 \(items.count) 个原生 Apple Silicon 样例壁纸", isError: false)
            } catch {
                showTransientStatus("生成样例失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func importViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "导入壁纸或视频"
        panel.message = "选择包含 project.json 的壁纸目录，或视频文件（.mp4, .mov, .m4v, .webm, .mkv）。"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true

        var types: [UTType] = [.movie, .mpeg4Movie, .quickTimeMovie, .video, .folder]
        for ext in ["mkv", "webm", "m4v"] {
            if let custom = UTType(filenameExtension: ext), !types.contains(custom) {
                types.append(custom)
            }
        }
        panel.allowedContentTypes = types

        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        handleImportedURLs(panel.urls)
    }

    func handleImportedURLs(_ urls: [URL]) {
        Task { @MainActor in
            do {
                let imported = try await libraryStore.importURLs(urls)
                if let first = imported.first {
                    selectedWallpaperID = first.id
                }
                showTransientStatus("已导入 \(imported.count) 个壁纸", isError: false)
            } catch {
                showTransientStatus("导入失败：\(error.localizedDescription)", isError: true)
            }
        }
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        var matched = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            matched = true
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { [weak self] item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                guard let url else { return }
                Task { @MainActor in
                    self?.handleImportedURLs([url])
                }
            }
        }
        return matched
    }

    func addExternalFolderViaPanel() {
        let panel = NSOpenPanel()
        panel.title = "添加外部壁纸文件夹"
        panel.message = "选择本地 Steam Workshop 431960、Windows 备份盘或 NAS 壁纸目录。"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            let added = await libraryStore.addExternalFolder(url)
            if added {
                let found = libraryStore.itemCount(inFolder: url)
                if found > 0 {
                    showTransientStatus("已添加目录 \"\(url.lastPathComponent)\"，发现 \(found) 个壁纸", isError: false)
                } else {
                    showTransientStatus("已添加目录 \"\(url.lastPathComponent)\"（暂未发现 project.json）", isError: false)
                }
            } else {
                showTransientStatus("目录已存在或未包含有效壁纸", isError: true)
            }
        }
    }

    func removeExternalFolder(_ url: URL) {
        Task { @MainActor in
            await libraryStore.removeExternalFolder(url)
            refreshManagedWorkshopStorage()
        }
    }

    // MARK: - Optional BYO Steam Metadata

    func saveOptionalSteamAPIKey(_ key: String) -> Bool {
        let ok = keychain.saveAPIKey(key)
        hasConfiguredSteamKey = steamClient.hasConfiguredAPIKey
        return ok
    }

    func deleteOptionalSteamAPIKey() -> Bool {
        let ok = keychain.deleteAPIKey()
        hasConfiguredSteamKey = steamClient.hasConfiguredAPIKey
        return ok
    }

    func fetchOptionalSteamMetadata(for item: WallpaperItem) {
        guard let workshopID = item.workshopID, !workshopID.isEmpty else { return }
        guard steamClient.hasConfiguredAPIKey else {
            showTransientStatus("请先在设置中配置可选的个人 Steam API Key", isError: true)
            return
        }
        isFetchingSteamMetadata = true
        Task { @MainActor in
            defer { isFetchingSteamMetadata = false }
            do {
                if let meta = try await steamClient.fetchMetadata(workshopID: workshopID) {
                    libraryStore.applySteamMetadata([workshopID: meta])
                    showTransientStatus("已更新元数据：\"\(meta.title ?? item.title)\"", isError: false)
                } else {
                    showTransientStatus("未返回创意工坊 \(workshopID) 的详情", isError: true)
                }
            } catch {
                showTransientStatus(error.localizedDescription, isError: true)
            }
        }
    }

    // MARK: - Displays

    func refreshConnectedDisplays() {
        let screens = NSScreen.screens
        let displays: [ConnectedDisplay] = screens.enumerated().compactMap { idx, screen in
            guard let id = screen.displayID else { return nil }
            let scale = screen.backingScaleFactor
            let pxW = Int(screen.frame.width * scale)
            let pxH = Int(screen.frame.height * scale)
            return ConnectedDisplay(
                id: id,
                screenID: screen.macPaperScreenID,
                name: screen.localizedName,
                resolutionText: "\(pxW)×\(pxH)",
                isPrimary: idx == 0,
                index: idx + 1
            )
        }
        connectedDisplays = displays
        if selectedDisplayID == nil || !displays.contains(where: { $0.id == selectedDisplayID }) {
            selectedDisplayID = displays.first?.id
        }
    }

    func showTransientStatus(_ message: String, isError: Bool = false) {
        let token = UUID()
        statusDismissToken = token
        statusIsError = isError
        statusMessage = message
        let delay: Duration = isError ? .seconds(6) : .seconds(4)
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            if statusDismissToken == token {
                statusMessage = nil
                statusIsError = false
            }
        }
    }
}
