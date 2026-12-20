import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import MacPaperCore
import ServiceManagement
import UniformTypeIdentifiers

public enum WallpaperRendererError: Error, LocalizedError, Sendable {
    case missingEntryFile(String)
    case unsupportedWallpaperType(WallpaperType)
    case screenNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .missingEntryFile(let title):
            return "Wallpaper '\(title)' is missing a playable entry file."
        case .unsupportedWallpaperType(let type):
            return "Wallpaper type '\(type.displayName)' is not supported for live playback."
        case .screenNotFound(let screenID):
            return "Display '\(screenID)' is not currently connected."
        }
    }
}

private final class CoordinatorCleanupBox: @unchecked Sendable {
    var fpsTimer: Timer?
    var mouseTrailingTimer: Timer?
    var playlistTimers: [String: Timer] = [:]
    var pendingTransitionWorkItems: [CGDirectDisplayID: DispatchWorkItem] = [:]
    var globalMouseMonitor: Any?
    var defaultObservers: [NSObjectProtocol] = []
    var workspaceObservers: [NSObjectProtocol] = []

    func invalidateAll() {
        fpsTimer?.invalidate()
        fpsTimer = nil
        mouseTrailingTimer?.invalidate()
        mouseTrailingTimer = nil
        for timer in playlistTimers.values {
            timer.invalidate()
        }
        playlistTimers.removeAll()
        for item in pendingTransitionWorkItems.values {
            item.cancel()
        }
        pendingTransitionWorkItems.removeAll()
        if let monitor = globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            globalMouseMonitor = nil
        }
        let defaultCenter = NotificationCenter.default
        let wsCenter = NSWorkspace.shared.notificationCenter
        for obs in defaultObservers {
            defaultCenter.removeObserver(obs)
        }
        for obs in workspaceObservers {
            wsCenter.removeObserver(obs)
        }
        defaultObservers.removeAll()
        workspaceObservers.removeAll()
    }

    deinit {
        invalidateAll()
    }
}

private struct PlaylistTimerSignature: Equatable {
    let switchMode: PlaylistSwitchMode
    let intervalMinutes: Double
    let isEnabled: Bool
}

@MainActor
public final class DisplaySession: Identifiable {
    nonisolated public var id: CGDirectDisplayID { displayID }
    public let sessionToken: UUID = UUID()
    public let displayID: CGDirectDisplayID
    public let screenID: String
    public let window: DesktopWindow
    public var wallpaper: WallpaperItem
    public var renderer: any WallpaperRenderer
    public var assignment: DisplayAssignment
    public var isManuallyPaused: Bool
    public var governorState: GovernorState

    public var currentFPS: Double {
        renderer.currentFPS
    }

    public var isInteractive: Bool {
        wallpaper.type == .scene || wallpaper.type == .web
    }

    public init(
        displayID: CGDirectDisplayID,
        screenID: String,
        window: DesktopWindow,
        wallpaper: WallpaperItem,
        renderer: any WallpaperRenderer,
        assignment: DisplayAssignment,
        isManuallyPaused: Bool = false,
        governorState: GovernorState = .active(fps: 60)
    ) {
        self.displayID = displayID
        self.screenID = screenID
        self.window = window
        self.wallpaper = wallpaper
        self.renderer = renderer
        self.assignment = assignment
        self.isManuallyPaused = isManuallyPaused
        self.governorState = governorState
    }
}

@MainActor
public final class DesktopWallpaperCoordinator: ObservableObject {
    @Published public private(set) var sessions: [CGDirectDisplayID: DisplaySession] = [:]
    @Published public private(set) var displayFPS: [String: Double] = [:]
    @Published public private(set) var activeDisplayIDs: [CGDirectDisplayID] = []
    @Published public private(set) var isAllPaused: Bool = false
    @Published public private(set) var isAllMuted: Bool = false
    @Published public private(set) var isLaunchAtLoginEnabled: Bool = false
    @Published public private(set) var lastError: String?

    public let governor: PerformanceGovernor
    public weak var libraryStore: WallpaperLibraryStore?

    private let cleanupBox = CoordinatorCleanupBox()
    private var lastMouseSampleTimes: [CGDirectDisplayID: CFTimeInterval] = [:]
    private var playlistIndices: [String: Int] = [:]
    private var currentPlaylists: [WallpaperPlaylist] = []
    private var timerSignatures: [String: PlaylistTimerSignature] = [:]
    private var cancellables: Set<AnyCancellable> = []

    private let snapshotDirectoryURL: URL

    public init(
        libraryStore: WallpaperLibraryStore? = nil,
        governor: PerformanceGovernor? = nil
    ) {
        self.governor = governor ?? PerformanceGovernor()
        self.libraryStore = libraryStore

        let baseDir = libraryStore?.appSupportURL
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("MacPaper", isDirectory: true)
        self.snapshotDirectoryURL = baseDir.appendingPathComponent("Snapshots", isDirectory: true)

        refreshScreens()
        refreshLaunchAtLoginStatus()
        bindGovernor()
        registerSystemObservers()
        updateFPSSamplingTimerState()

        if let libraryStore {
            attach(libraryStore: libraryStore)
        }
    }

    // MARK: - Binding

    public func attach(libraryStore: WallpaperLibraryStore) {
        self.libraryStore = libraryStore
        cancellables.removeAll()

        governor.settings = libraryStore.performanceSettings
        syncPlaylists(libraryStore.playlists)

        libraryStore.$playlists
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playlists in
                self?.syncPlaylists(playlists)
            }
            .store(in: &cancellables)

        libraryStore.$performanceSettings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] settings in
                guard let self else { return }
                self.governor.settings = settings
                self.governor.evaluateNow()
                self.enforceAllSessionStates()
            }
            .store(in: &cancellables)
    }

    public func startGovernor() {
        governor.start()
        enforceAllSessionStates()
    }

    public func stopGovernor() {
        governor.stop()
    }

    // MARK: - Wallpaper Application

    @discardableResult
    public func apply(
        wallpaper: WallpaperItem,
        to screenID: String,
        assignment: DisplayAssignment? = nil,
        crossfadeDuration: TimeInterval = 0.6
    ) -> Bool {
        if screenID == "all" {
            return apply(wallpaper: wallpaper, toAllDisplaysWith: crossfadeDuration)
        }
        guard let screen = screen(forScreenID: screenID), let displayID = screen.displayID else {
            lastError = WallpaperRendererError.screenNotFound(screenID).localizedDescription
            return false
        }
        return apply(
            wallpaper: wallpaper,
            to: displayID,
            assignment: assignment,
            crossfadeDuration: crossfadeDuration
        )
    }

    @discardableResult
    public func apply(
        wallpaper: WallpaperItem,
        toAllDisplaysWith crossfadeDuration: TimeInterval = 0.6
    ) -> Bool {
        var success = false
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            if apply(wallpaper: wallpaper, to: displayID, assignment: nil, crossfadeDuration: crossfadeDuration) {
                success = true
            }
        }
        return success
    }

    @discardableResult
    public func apply(
        wallpaper: WallpaperItem,
        to displayID: CGDirectDisplayID,
        assignment customAssignment: DisplayAssignment? = nil,
        crossfadeDuration: TimeInterval = 0.6
    ) -> Bool {
        guard let screen = screen(forDisplayID: displayID) else {
            lastError = WallpaperRendererError.screenNotFound(String(displayID)).localizedDescription
            return false
        }

        let screenID = screen.macPaperScreenID
        let existingSession = sessions[displayID]

        // Cancel any delayed transition timer from a previous apply on this display.
        cleanupBox.pendingTransitionWorkItems.removeValue(forKey: displayID)?.cancel()

        // Only reuse an existing saved assignment if it belongs to the SAME wallpaper.
        let resolvedAssignment: DisplayAssignment
        if let customAssignment {
            var copy = customAssignment
            copy.screenID = screenID
            copy.wallpaperID = wallpaper.id
            resolvedAssignment = copy
        } else if let saved = libraryStore?.assignment(for: screenID), saved.wallpaperID == wallpaper.id {
            resolvedAssignment = saved
        } else {
            resolvedAssignment = DisplayAssignment(
                screenID: screenID,
                wallpaperID: wallpaper.id,
                fpsLimit: governor.settings.targetFPS
            )
        }

        let govState = governor.perDisplayStates[displayID] ?? .active(fps: governor.settings.targetFPS)
        let shouldPause = isAllPaused || govState.isPaused
        let targetFPS = effectiveTargetFPS(for: resolvedAssignment, governorState: govState)
        let isPrimaryAudio = isPrimaryAudioDisplay(for: wallpaper.id, candidateDisplayID: displayID)
        let initialMuted = isAllMuted || !isPrimaryAudio || resolvedAssignment.volume <= 0.001 || govState.isMuted || shouldPause

        let newRenderer: any WallpaperRenderer
        do {
            newRenderer = try makeRenderer(
                for: wallpaper,
                screen: screen,
                assignment: resolvedAssignment,
                effectiveFPS: targetFPS > 0 ? targetFPS : resolvedAssignment.fpsLimit,
                muted: initialMuted,
                paused: shouldPause
            )
        } catch {
            lastError = error.localizedDescription
            return false
        }

        lastError = nil

        let desktopWindow: DesktopWindow
        if let existingWindow = existingSession?.window {
            existingWindow.bind(to: screen)
            desktopWindow = existingWindow
        } else {
            desktopWindow = DesktopWindow(screen: screen)
        }

        desktopWindow.onScreenScaleChanged = { [weak self] scale, size in
            Task { @MainActor in
                if let sceneRenderer = self?.sessions[displayID]?.renderer as? SceneWallpaperRenderer {
                    sceneRenderer.updateDrawableScale(scale, size: size)
                }
            }
        }
        desktopWindow.onActiveSpaceChanged = { [weak self] in
            Task { @MainActor in
                self?.governor.evaluateNow()
            }
        }

        let previousRenderer = existingSession?.renderer
        let session = DisplaySession(
            displayID: displayID,
            screenID: screenID,
            window: desktopWindow,
            wallpaper: wallpaper,
            renderer: newRenderer,
            assignment: resolvedAssignment,
            isManuallyPaused: false,
            governorState: govState
        )
        let token = session.sessionToken

        // Guard every async renderer callback with sessionToken so a fading-out renderer never clobbers the active one.
        if let videoRenderer = newRenderer as? VideoWallpaperRenderer {
            videoRenderer.onVideoDidEnd = { [weak self] in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    self.handleVideoDidEnd(on: displayID)
                }
            }
            videoRenderer.onPlaybackFailed = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    self.lastError = message
                }
            }
        } else if let webVideoRenderer = newRenderer as? WebVideoFallbackRenderer {
            webVideoRenderer.onVideoDidEnd = { [weak self] in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    self.handleVideoDidEnd(on: displayID)
                }
            }
            webVideoRenderer.onPlaybackFailed = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    self.lastError = message
                }
            }
        } else if let webRenderer = newRenderer as? WebWallpaperRenderer {
            webRenderer.onLoadFailed = { [weak self] message in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    self.lastError = message
                }
            }
        }

        sessions[displayID] = session
        // Re-evaluate all sessions so duplicate-wallpaper audio deduplication updates immediately.
        enforceAllSessionStates()
        libraryStore?.setAssignment(resolvedAssignment)

        let startTransition: @MainActor () -> Void = { [weak self] in
            guard let self, self.isCurrentSession(displayID: displayID, token: token) else {
                previousRenderer?.teardown()
                return
            }
            self.cleanupBox.pendingTransitionWorkItems.removeValue(forKey: displayID)?.cancel()
            desktopWindow.transition(
                to: newRenderer.view,
                duration: crossfadeDuration,
                cleanupOldView: {
                    previousRenderer?.teardown()
                },
                completion: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                        if self.governor.settings.enableDesktopSnapshotSync {
                            self.syncDesktopSnapshot(for: displayID)
                        }
                    }
                }
            )
        }

        if newRenderer.isReadyForDisplay || crossfadeDuration <= 0.01 {
            startTransition()
        } else {
            // Avoid Old -> Black -> New flash: wait briefly (<= 0.4s) for first frame decode / page load.
            var didStart = false
            let triggerOnce: @MainActor () -> Void = {
                guard !didStart else { return }
                didStart = true
                startTransition()
            }
            newRenderer.onReadyForDisplay = { [weak self] in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    triggerOnce()
                }
            }
            let timeoutItem = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                    triggerOnce()
                }
            }
            cleanupBox.pendingTransitionWorkItems[displayID] = timeoutItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: timeoutItem)
        }

        updateMouseMonitorState()
        updateFPSSamplingTimerState()
        updateFPSSnapshot()
        return true
    }

    public func restoreAssignments(from store: WallpaperLibraryStore) {
        for screen in NSScreen.screens {
            guard let displayID = screen.displayID else { continue }
            let screenID = screen.macPaperScreenID
            guard sessions[displayID] == nil,
                  let assignment = store.assignment(for: screenID),
                  let item = store.wallpaper(withID: assignment.wallpaperID) else {
                continue
            }
            if item.type == .web && !store.isWebWallpaperTrusted(item.id) {
                continue
            }
            apply(wallpaper: item, to: displayID, assignment: assignment, crossfadeDuration: 0)
        }
    }

    public func clearDisplay(_ displayID: CGDirectDisplayID) {
        cleanupBox.pendingTransitionWorkItems.removeValue(forKey: displayID)?.cancel()
        lastMouseSampleTimes.removeValue(forKey: displayID)
        guard let session = sessions.removeValue(forKey: displayID) else { return }
        session.renderer.teardown()
        session.window.teardown()
        displayFPS.removeValue(forKey: session.screenID)
        enforceAllSessionStates()
        updateMouseMonitorState()
        updateFPSSamplingTimerState()
    }

    public func clearAllDisplays() {
        let allIDs = Array(sessions.keys)
        for id in allIDs {
            clearDisplay(id)
        }
    }

    public func teardownAll() {
        stopGovernor()
        cleanupBox.invalidateAll()
        clearAllDisplays()
    }

    // MARK: - Playback & Per-Display Controls

    public func setAllPaused(_ paused: Bool) {
        isAllPaused = paused
        enforceAllSessionStates()
    }

    public func toggleAllPaused() {
        setAllPaused(!isAllPaused)
    }

    public func setAllMuted(_ muted: Bool) {
        isAllMuted = muted
        enforceAllSessionStates()
    }

    public func toggleAllMuted() {
        setAllMuted(!isAllMuted)
    }

    public func setDisplayPaused(_ paused: Bool, for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        session.isManuallyPaused = paused
        applyEffectiveState(to: session)
        updateMouseMonitorState()
        updateFPSSamplingTimerState()
        updateFPSSnapshot()
    }

    public func updateAssignment(_ assignment: DisplayAssignment, for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        session.assignment = assignment
        session.renderer.setFillMode(assignment.fillMode)
        session.renderer.setVolume(assignment.volume)
        session.renderer.setPlaybackRate(assignment.playbackRate)
        session.renderer.setColorAdjustments(
            brightness: assignment.brightness,
            contrast: assignment.contrast,
            saturation: assignment.saturation
        )
        session.renderer.applyProperties(assignment.resolvedProperties(for: session.wallpaper))
        applyEffectiveState(to: session)
        libraryStore?.setAssignment(assignment)
    }

    public func updateProperties(_ properties: [String: WallpaperPropertyValue], for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        for (key, value) in properties {
            session.assignment.propertyOverrides[key] = value
        }
        session.renderer.applyProperties(properties)
        libraryStore?.setAssignment(session.assignment)
    }

    public func updateVolume(_ volume: Double, for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        session.assignment.volume = min(max(volume, 0.0), 1.0)
        enforceAllSessionStates()
        libraryStore?.setAssignment(session.assignment)
    }

    public func updatePlaybackRate(_ rate: Double, for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        session.assignment.playbackRate = min(max(rate, 0.1), 4.0)
        session.renderer.setPlaybackRate(session.assignment.playbackRate)
        libraryStore?.setAssignment(session.assignment)
    }

    public func updateFillMode(_ mode: FillMode, for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        session.assignment.fillMode = mode
        session.renderer.setFillMode(mode)
        libraryStore?.setAssignment(session.assignment)
    }

    public func updateFPSLimit(_ fps: Int, for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        session.assignment.fpsLimit = fps
        applyEffectiveState(to: session)
        libraryStore?.setAssignment(session.assignment)
    }

    public func updateColorAdjustments(
        brightness: Double,
        contrast: Double,
        saturation: Double,
        for displayID: CGDirectDisplayID
    ) {
        guard let session = sessions[displayID] else { return }
        session.assignment.brightness = brightness
        session.assignment.contrast = contrast
        session.assignment.saturation = saturation
        session.renderer.setColorAdjustments(brightness: brightness, contrast: contrast, saturation: saturation)
        libraryStore?.setAssignment(session.assignment)
    }

    // MARK: - Queries

    public func activeWallpaper(for screenID: String) -> WallpaperItem? {
        sessions.values.first(where: { $0.screenID == screenID })?.wallpaper
    }

    public func activeWallpaper(for displayID: CGDirectDisplayID) -> WallpaperItem? {
        sessions[displayID]?.wallpaper
    }

    public func isWallpaperActive(_ wallpaperID: String) -> Bool {
        sessions.values.contains(where: { $0.wallpaper.id == wallpaperID })
    }

    public func activeScreenNames(for wallpaperID: String) -> [String] {
        var names: [String] = []
        for session in sessions.values where session.wallpaper.id == wallpaperID {
            if let screen = screen(forDisplayID: session.displayID) {
                names.append(screen.localizedName)
            } else {
                names.append(session.screenID)
            }
        }
        return names
    }

    // MARK: - Playlists

    public func syncPlaylists(_ playlists: [WallpaperPlaylist]) {
        currentPlaylists = playlists
        rebuildPlaylistTimersDiffed()
    }

    public func advancePlaylist(id: String) {
        guard let playlist = currentPlaylists.first(where: { $0.id == id }) else { return }
        advancePlaylist(playlist)
    }

    public func advancePlaylist(_ playlist: WallpaperPlaylist) {
        guard let libraryStore, !playlist.wallpaperIDs.isEmpty else { return }
        let candidates = playlist.wallpaperIDs.compactMap { id -> WallpaperItem? in
            guard let item = libraryStore.wallpaper(withID: id) else { return nil }
            if item.type == .web && !libraryStore.isWebWallpaperTrusted(item.id) {
                return nil
            }
            return item
        }
        guard !candidates.isEmpty else { return }

        let nextItem: WallpaperItem
        if playlist.order == .random && candidates.count > 1 {
            let currentID = currentWallpaperID(for: playlist)
            let filtered = candidates.filter { $0.id != currentID }
            nextItem = filtered.randomElement() ?? candidates[0]
        } else {
            let nextIndex = (playlistIndices[playlist.id, default: -1] + 1) % candidates.count
            playlistIndices[playlist.id] = nextIndex
            nextItem = candidates[nextIndex]
        }

        apply(
            wallpaper: nextItem,
            to: playlist.screenID,
            assignment: nil,
            crossfadeDuration: playlist.crossfadeSeconds
        )
    }

    public func advanceActivePlaylist(for screenID: String? = nil) {
        let enabled = currentPlaylists.filter(\.isEnabled)
        let target: WallpaperPlaylist?
        if let screenID {
            target = enabled.first(where: { $0.screenID == screenID })
                ?? enabled.first(where: { $0.screenID == "all" })
        } else {
            target = enabled.first
        }
        if let target {
            advancePlaylist(target)
        }
    }

    private func rebuildPlaylistTimersDiffed() {
        var nextSignatures: [String: PlaylistTimerSignature] = [:]
        for playlist in currentPlaylists where playlist.isEnabled && playlist.switchMode == .timer {
            nextSignatures[playlist.id] = PlaylistTimerSignature(
                switchMode: playlist.switchMode,
                intervalMinutes: playlist.intervalMinutes,
                isEnabled: playlist.isEnabled
            )
        }

        for (id, oldSig) in timerSignatures {
            if nextSignatures[id] != oldSig {
                cleanupBox.playlistTimers.removeValue(forKey: id)?.invalidate()
            }
        }

        for playlist in currentPlaylists where nextSignatures[playlist.id] != nil {
            if cleanupBox.playlistTimers[playlist.id] != nil { continue }
            let interval = max(30.0, playlist.intervalMinutes * 60.0)
            let playlistID = playlist.id
            let timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.advancePlaylist(id: playlistID)
                }
            }
            cleanupBox.playlistTimers[playlistID] = timer
        }

        timerSignatures = nextSignatures
    }

    private func handleVideoDidEnd(on displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID] else { return }
        let matching = currentPlaylists.filter {
            $0.isEnabled &&
            $0.switchMode == .videoEnd &&
            ($0.screenID == session.screenID || $0.screenID == "all") &&
            $0.wallpaperIDs.count > 1
        }
        let target = matching.first(where: { $0.screenID == session.screenID }) ?? matching.first
        if let target {
            advancePlaylist(target)
        }
    }

    private func handleSystemWake() {
        refreshScreens()
        let wakePlaylists = currentPlaylists.filter { $0.isEnabled && $0.switchMode == .onWake }
        for playlist in wakePlaylists {
            advancePlaylist(playlist)
        }
        for session in sessions.values {
            session.window.ensureDesktopOrder()
        }
        governor.evaluateNow()
    }

    private func currentWallpaperID(for playlist: WallpaperPlaylist) -> String? {
        if playlist.screenID == "all" {
            return sessions.values.first?.wallpaper.id
        }
        return activeWallpaper(for: playlist.screenID)?.id
    }

    // MARK: - Launch at Login (SMAppService)

    public func refreshLaunchAtLoginStatus() {
        isLaunchAtLoginEnabled = (SMAppService.mainApp.status == .enabled)
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            lastError = nil
        } catch {
            lastError = "Launch at Login failed: \(error.localizedDescription)"
        }
        refreshLaunchAtLoginStatus()
    }

    // MARK: - Desktop Static Snapshot Sync (Direct CGImage → JPEG off MainActor)

    public func syncDesktopSnapshot(for displayID: CGDirectDisplayID) {
        guard let session = sessions[displayID],
              let screen = screen(forDisplayID: displayID) else {
            return
        }

        let targetURL = snapshotDirectoryURL.appendingPathComponent("desktop-\(displayID).jpg")
        let fallbackPreviewURL = session.wallpaper.previewURL
        let snapshotDir = snapshotDirectoryURL
        let token = session.sessionToken

        let finishWithImage: @MainActor (NSImage?) -> Void = { [weak self] image in
            guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
            var rect = CGRect.zero
            let cgImage = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil)

            Task.detached(priority: .utility) {
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
                    if let cgImage, let jpegData = Self.encodeJPEG(from: cgImage, quality: 0.9) {
                        try jpegData.write(to: targetURL, options: .atomic)
                        await MainActor.run { [weak self] in
                            guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                            do {
                                try NSWorkspace.shared.setDesktopImageURL(targetURL, for: screen, options: [:])
                            } catch {
                                self.lastError = "Snapshot sync failed: \(error.localizedDescription)"
                            }
                        }
                    } else if let fallbackPreviewURL, fm.fileExists(atPath: fallbackPreviewURL.path) {
                        await MainActor.run { [weak self] in
                            guard let self, self.isCurrentSession(displayID: displayID, token: token) else { return }
                            do {
                                try NSWorkspace.shared.setDesktopImageURL(fallbackPreviewURL, for: screen, options: [:])
                            } catch {
                                self.lastError = "Snapshot sync failed: \(error.localizedDescription)"
                            }
                        }
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.lastError = "Snapshot sync failed: \(error.localizedDescription)"
                    }
                }
            }
        }

        if let videoRenderer = session.renderer as? VideoWallpaperRenderer {
            videoRenderer.captureSnapshotAsync(completion: finishWithImage)
        } else if let webVideoRenderer = session.renderer as? WebVideoFallbackRenderer {
            webVideoRenderer.captureSnapshotAsync(completion: finishWithImage)
        } else if let webRenderer = session.renderer as? WebWallpaperRenderer {
            webRenderer.captureSnapshotAsync(completion: finishWithImage)
        } else {
            finishWithImage(session.renderer.captureSnapshot())
        }
    }

    private nonisolated static func encodeJPEG(from cgImage: CGImage, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    // MARK: - Screens & Governor

    public func refreshScreens() {
        let screens = NSScreen.screens
        let connectedIDs = Set(screens.compactMap(\.displayID))
        activeDisplayIDs = screens.compactMap(\.displayID)

        for displayID in Array(sessions.keys) where !connectedIDs.contains(displayID) {
            clearDisplay(displayID)
        }

        for screen in screens {
            guard let displayID = screen.displayID else { continue }
            if let session = sessions[displayID] {
                session.window.bind(to: screen)
            } else if let libraryStore {
                let screenID = screen.macPaperScreenID
                if let assignment = libraryStore.assignment(for: screenID),
                   let item = libraryStore.wallpaper(withID: assignment.wallpaperID),
                   !(item.type == .web && !libraryStore.isWebWallpaperTrusted(item.id)) {
                    apply(wallpaper: item, to: displayID, assignment: assignment, crossfadeDuration: 0)
                }
            }
        }

        governor.evaluateNow()
        updateMouseMonitorState()
        updateFPSSamplingTimerState()
    }

    private func bindGovernor() {
        governor.isMacPaperAudioPlaying = { [weak self] in
            guard let self else { return false }
            return !self.isAllPaused && !self.isAllMuted && self.sessions.values.contains { session in
                !session.isManuallyPaused && session.assignment.volume > 0.001 && !session.governorState.isPaused
            }
        }

        governor.onStateChanged = { [weak self] _ in
            Task { @MainActor in
                self?.enforceAllSessionStates()
            }
        }
    }

    private func enforceAllSessionStates() {
        for session in sessions.values {
            let govState = governor.perDisplayStates[session.displayID]
                ?? .active(fps: governor.settings.targetFPS)
            session.governorState = govState
            applyEffectiveState(to: session)
        }
        updateMouseMonitorState()
        updateFPSSamplingTimerState()
        updateFPSSnapshot()
    }

    private func applyEffectiveState(to session: DisplaySession) {
        let govState = session.governorState
        let shouldPause = isAllPaused || session.isManuallyPaused || govState.isPaused
        let isPrimaryAudio = isPrimaryAudioDisplay(for: session.wallpaper.id, candidateDisplayID: session.displayID)
        let shouldMute = isAllMuted || !isPrimaryAudio || session.assignment.volume <= 0.001 || govState.isMuted || shouldPause
        let fpsLimit = effectiveTargetFPS(for: session.assignment, governorState: govState)

        session.renderer.setVolume(session.assignment.volume)
        session.renderer.setMuted(shouldMute)
        if fpsLimit > 0 {
            session.renderer.setFPSLimit(fpsLimit)
        }
        session.renderer.setPaused(shouldPause)
    }

    /// Ensures only one display plays audio when the same wallpaper is mirrored across multiple monitors.
    private func isPrimaryAudioDisplay(for wallpaperID: String, candidateDisplayID: CGDirectDisplayID) -> Bool {
        let matching = sessions.values.filter {
            $0.wallpaper.id == wallpaperID &&
            !$0.isManuallyPaused &&
            !$0.governorState.isPaused &&
            $0.assignment.volume > 0.001
        }
        guard matching.count > 1 else { return true }
        let mainID = CGMainDisplayID()
        if matching.contains(where: { $0.displayID == mainID }) {
            return candidateDisplayID == mainID
        }
        guard let lowest = matching.map(\.displayID).min() else { return true }
        return candidateDisplayID == lowest
    }

    private func isCurrentSession(displayID: CGDirectDisplayID, token: UUID) -> Bool {
        sessions[displayID]?.sessionToken == token
    }

    private func effectiveTargetFPS(for assignment: DisplayAssignment, governorState: GovernorState) -> Int {
        let userCap = assignment.fpsLimit > 0 ? assignment.fpsLimit : governor.settings.targetFPS
        let globalCap = governor.settings.targetFPS > 0 ? governor.settings.targetFPS : 60
        let baseCap = min(userCap, globalCap)

        switch governorState {
        case .active, .muted:
            return baseCap
        case .throttled(let ecoFPS, _):
            return max(1, min(baseCap, ecoFPS))
        case .paused:
            return 0
        }
    }

    // MARK: - Global Mouse Monitor (only active for unpaused Scene/Web sessions)

    private func updateMouseMonitorState() {
        let needsMonitor = !isAllPaused && sessions.values.contains { session in
            session.isInteractive && !session.isManuallyPaused && !session.governorState.isPaused
        }

        if needsMonitor && cleanupBox.globalMouseMonitor == nil {
            cleanupBox.globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.dispatchMouseLocation()
                }
            }
        } else if !needsMonitor, let monitor = cleanupBox.globalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            cleanupBox.globalMouseMonitor = nil
            cleanupBox.mouseTrailingTimer?.invalidate()
            cleanupBox.mouseTrailingTimer = nil
        }
    }

    private func dispatchMouseLocation(isTrailingFlush: Bool = false) {
        let now = CACurrentMediaTime()
        let mousePoint = NSEvent.mouseLocation
        let minInterval: CFTimeInterval = 1.0 / 60.0
        var needsTrailingFlush = false

        for screen in NSScreen.screens {
            guard screen.frame.contains(mousePoint),
                  let displayID = screen.displayID,
                  let session = sessions[displayID],
                  session.isInteractive,
                  !session.isManuallyPaused,
                  !isAllPaused,
                  !session.governorState.isPaused else {
                continue
            }

            let lastTime = lastMouseSampleTimes[displayID] ?? 0
            if !isTrailingFlush && (now - lastTime) < minInterval {
                needsTrailingFlush = true
                break
            }

            let frame = screen.frame
            guard frame.width > 0, frame.height > 0 else { continue }
            let nx = min(max((mousePoint.x - frame.minX) / frame.width, 0.0), 1.0)
            let ny = min(max((mousePoint.y - frame.minY) / frame.height, 0.0), 1.0)
            lastMouseSampleTimes[displayID] = now
            session.renderer.updateMouseLocation(normalized: CGPoint(x: nx, y: ny))
            break
        }

        if needsTrailingFlush && cleanupBox.mouseTrailingTimer == nil {
            cleanupBox.mouseTrailingTimer = Timer.scheduledTimer(withTimeInterval: minInterval, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.cleanupBox.mouseTrailingTimer = nil
                    self?.dispatchMouseLocation(isTrailingFlush: true)
                }
            }
        }
    }

    // MARK: - Renderer Factory & Observers

    private func makeRenderer(
        for wallpaper: WallpaperItem,
        screen: NSScreen,
        assignment: DisplayAssignment,
        effectiveFPS: Int,
        muted: Bool,
        paused: Bool
    ) throws -> any WallpaperRenderer {
        let resolvedProps = assignment.resolvedProperties(for: wallpaper)
        switch wallpaper.type {
        case .scene:
            return try SceneWallpaperRenderer(
                item: wallpaper,
                initialProperties: resolvedProps,
                fillMode: assignment.fillMode,
                fpsLimit: effectiveFPS,
                volume: assignment.volume,
                muted: muted,
                paused: paused,
                brightness: assignment.brightness,
                contrast: assignment.contrast,
                saturation: assignment.saturation,
                initialSize: screen.frame.size,
                backingScaleFactor: screen.backingScaleFactor
            )

        case .video:
            guard let entryURL = wallpaper.entryFileURL else {
                throw WallpaperRendererError.missingEntryFile(wallpaper.title)
            }
            if VideoWallpaperRenderer.isWebM(url: entryURL) {
                let renderer = WebVideoFallbackRenderer(
                    wallpaperID: wallpaper.id,
                    videoURL: entryURL,
                    fillMode: assignment.fillMode,
                    volume: assignment.volume,
                    muted: muted,
                    paused: paused,
                    playbackRate: assignment.playbackRate,
                    fpsLimit: effectiveFPS,
                    initialSize: screen.frame.size
                )
                renderer.setColorAdjustments(
                    brightness: assignment.brightness,
                    contrast: assignment.contrast,
                    saturation: assignment.saturation
                )
                return renderer
            }
            let renderer = VideoWallpaperRenderer(
                videoURL: entryURL,
                fillMode: assignment.fillMode,
                volume: assignment.volume,
                muted: muted,
                paused: paused,
                playbackRate: assignment.playbackRate,
                fpsLimit: effectiveFPS
            )
            renderer.setColorAdjustments(
                brightness: assignment.brightness,
                contrast: assignment.contrast,
                saturation: assignment.saturation
            )
            return renderer

        case .web:
            guard let entryURL = wallpaper.entryFileURL else {
                throw WallpaperRendererError.missingEntryFile(wallpaper.title)
            }
            let renderer = WebWallpaperRenderer(
                wallpaperID: wallpaper.id,
                directoryURL: wallpaper.directoryURL,
                entryFileURL: entryURL,
                initialProperties: resolvedProps,
                volume: assignment.volume,
                muted: muted,
                paused: paused,
                playbackRate: assignment.playbackRate,
                fpsLimit: effectiveFPS,
                initialSize: screen.frame.size
            )
            renderer.setFillMode(assignment.fillMode)
            renderer.setColorAdjustments(
                brightness: assignment.brightness,
                contrast: assignment.contrast,
                saturation: assignment.saturation
            )
            return renderer

        case .application, .unknown:
            throw WallpaperRendererError.unsupportedWallpaperType(wallpaper.type)
        }
    }

    private func registerSystemObservers() {
        let defaultCenter = NotificationCenter.default
        let wsCenter = NSWorkspace.shared.notificationCenter

        cleanupBox.defaultObservers.append(
            defaultCenter.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshScreens()
                }
            }
        )

        cleanupBox.defaultObservers.append(
            defaultCenter.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshLaunchAtLoginStatus()
                }
            }
        )

        cleanupBox.workspaceObservers.append(
            wsCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.governor.evaluateNow()
                }
            }
        )

        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.didWakeNotification] {
            cleanupBox.workspaceObservers.append(
                wsCenter.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.handleSystemWake()
                    }
                }
            )
        }
    }

    private func updateFPSSamplingTimerState() {
        let hasActiveSession = !isAllPaused && sessions.values.contains {
            !$0.isManuallyPaused && !$0.governorState.isPaused
        }
        if hasActiveSession && cleanupBox.fpsTimer == nil {
            cleanupBox.fpsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    self?.updateFPSSnapshot()
                }
            }
        } else if !hasActiveSession && cleanupBox.fpsTimer != nil {
            cleanupBox.fpsTimer?.invalidate()
            cleanupBox.fpsTimer = nil
            updateFPSSnapshot()
        }
    }

    private func updateFPSSnapshot() {
        var nextFPS: [String: Double] = [:]
        for session in sessions.values {
            nextFPS[session.screenID] = session.currentFPS
        }
        if nextFPS != displayFPS {
            displayFPS = nextFPS
        }
    }

    private func screen(forDisplayID displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first(where: { $0.displayID == displayID })
    }

    private func screen(forScreenID screenID: String) -> NSScreen? {
        NSScreen.screens.first(where: { $0.macPaperScreenID == screenID })
    }
}
