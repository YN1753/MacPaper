import AppKit
import CoreAudio
import CoreGraphics
import Foundation
import IOKit.ps

public struct GovernorConditions: Equatable, Sendable {
    public var isScreenSleeping: Bool
    public var hasFullscreenApp: Bool
    public var hasMaximizedWindow: Bool
    public var isOtherAppPlayingAudio: Bool
    public var isOnBattery: Bool
    public var isLowPowerMode: Bool
    public var isOwnWindowVisible: Bool

    public init(
        isScreenSleeping: Bool = false,
        hasFullscreenApp: Bool = false,
        hasMaximizedWindow: Bool = false,
        isOtherAppPlayingAudio: Bool = false,
        isOnBattery: Bool = false,
        isLowPowerMode: Bool = false,
        isOwnWindowVisible: Bool = false
    ) {
        self.isScreenSleeping = isScreenSleeping
        self.hasFullscreenApp = hasFullscreenApp
        self.hasMaximizedWindow = hasMaximizedWindow
        self.isOtherAppPlayingAudio = isOtherAppPlayingAudio
        self.isOnBattery = isOnBattery
        self.isLowPowerMode = isLowPowerMode
        self.isOwnWindowVisible = isOwnWindowVisible
    }
}

public enum GovernorState: Equatable, Sendable {
    case active(fps: Int)
    case muted(fps: Int, reason: String)
    case throttled(fps: Int, reason: String)
    case paused(reason: String)

    public var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }

    public var isMuted: Bool {
        if case .muted = self { return true }
        return false
    }

    public var effectiveFPS: Int {
        switch self {
        case .active(let fps), .muted(let fps, _), .throttled(let fps, _):
            return fps
        case .paused:
            return 0
        }
    }

    public var badgeText: String {
        switch self {
        case .active(let fps): return "Active · \(fps) FPS"
        case .muted(let fps, let reason): return "Muted (\(reason)) · \(fps) FPS"
        case .throttled(let fps, let reason): return "Eco (\(reason)) · \(fps) FPS"
        case .paused(let reason): return "Paused (\(reason))"
        }
    }
}

public struct GovernorDecision: Equatable, Sendable {
    public var action: PowerAction
    public var reason: String?
    public var effectiveFPS: Int
    public var shouldMute: Bool
    public var shouldPause: Bool

    public var state: GovernorState {
        if shouldPause {
            return .paused(reason: reason ?? "Paused")
        }
        if action == .throttle {
            return .throttled(fps: effectiveFPS, reason: reason ?? "Power Saving")
        }
        if shouldMute {
            return .muted(fps: effectiveFPS, reason: reason ?? "Audio")
        }
        return .active(fps: effectiveFPS)
    }
}

/// Holds timer + notification observer tokens so teardown is safe from `deinit` under `@MainActor`.
private final class GovernorResources: @unchecked Sendable {
    var timer: Timer?
    var workspaceObservers: [NSObjectProtocol] = []
    var defaultObservers: [NSObjectProtocol] = []

    func invalidate() {
        let activeTimer = timer
        let wsObs = workspaceObservers
        let defObs = defaultObservers
        timer = nil
        workspaceObservers.removeAll()
        defaultObservers.removeAll()

        if Thread.isMainThread {
            activeTimer?.invalidate()
            let ws = NSWorkspace.shared.notificationCenter
            for obs in wsObs { ws.removeObserver(obs) }
            for obs in defObs { NotificationCenter.default.removeObserver(obs) }
        } else {
            DispatchQueue.main.async {
                activeTimer?.invalidate()
                let ws = NSWorkspace.shared.notificationCenter
                for obs in wsObs { ws.removeObserver(obs) }
                for obs in defObs { NotificationCenter.default.removeObserver(obs) }
            }
        }
    }

    deinit {
        invalidate()
    }
}

private struct SampledScreen: Sendable {
    let displayID: CGDirectDisplayID
    let cgBounds: CGRect
}

private struct SampledGovernorSnapshot: Sendable {
    let onBattery: Bool
    let lowPower: Bool
    let audioActive: Bool
    let occlusions: [CGDirectDisplayID: (fullscreen: Bool, maximized: Bool)]
}

@MainActor
public final class PerformanceGovernor: ObservableObject {
    @Published public private(set) var perDisplayStates: [CGDirectDisplayID: GovernorState] = [:]
    @Published public private(set) var isOnBattery: Bool = false
    @Published public private(set) var isLowPowerMode: Bool = false
    @Published public private(set) var isScreenSleeping: Bool = false
    @Published public private(set) var isOtherAudioActive: Bool = false

    public var settings: PerformanceSettings
    public var isMacPaperAudioPlaying: () -> Bool = { false }
    public var onStateChanged: (([CGDirectDisplayID: GovernorState]) -> Void)?

    private let resources = GovernorResources()
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private var isEvaluating = false

    nonisolated private static let ignoredBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.controlcenter",
        "com.apple.notificationcenterui",
        "com.apple.Spotlight",
        "com.apple.wallpaper.agent",
        "com.apple.WindowManager",
        "com.apple.systemuiserver",
        "com.apple.MenuBarAgent"
    ]

    nonisolated private static let ignoredFallbackOwners: Set<String> = [
        "Window Server",
        "WindowManager",
        "MenuBarAgent",
        "Dock",
        "Control Center",
        "Notification Center",
        "Spotlight"
    ]

    public init(settings: PerformanceSettings = PerformanceSettings()) {
        self.settings = settings
    }

    deinit {
        resources.invalidate()
    }

    public func start() {
        stop()
        let ws = NSWorkspace.shared.notificationCenter
        resources.workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenSleeping = true
                    self?.evaluateNow()
                }
            }
        )
        resources.workspaceObservers.append(
            ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.isScreenSleeping = false
                    self?.evaluateNow()
                }
            }
        )
        resources.defaultObservers.append(
            NotificationCenter.default.addObserver(
                forName: NSNotification.Name.NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.evaluateNow()
                }
            }
        )

        evaluateNow()
        resources.timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evaluateNow()
            }
        }
    }

    public func stop() {
        resources.invalidate()
    }

    public func evaluateNow() {
        guard !isEvaluating else { return }
        isEvaluating = true

        let screens: [SampledScreen] = NSScreen.screens.compactMap { screen in
            guard let id = screen.displayID else { return nil }
            return SampledScreen(displayID: id, cgBounds: CGDisplayBounds(id))
        }
        let ownAudio = isMacPaperAudioPlaying()
        let currentSleeping = isScreenSleeping
        let currentSettings = settings
        let ownVisible = currentSettings.pauseWhileWindowVisible && (NSApp?.windows.contains(where: {
            $0.isVisible && !$0.isMiniaturized && $0.isOnActiveSpace && $0.level == .normal
        }) ?? false)
        let excludedPID = ownPID

        Task.detached(priority: .utility) { [weak self] in
            let sample = Self.sampleSystemConditions(
                screens: screens,
                excludingPID: excludedPID,
                isOwnAudioPlaying: ownAudio
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isEvaluating = false
                self.isOnBattery = sample.onBattery
                self.isLowPowerMode = sample.lowPower
                self.isOtherAudioActive = sample.audioActive

                var nextStates: [CGDirectDisplayID: GovernorState] = [:]
                for screen in screens {
                    let occlusion = sample.occlusions[screen.displayID] ?? (false, false)
                    let conditions = GovernorConditions(
                        isScreenSleeping: currentSleeping,
                        hasFullscreenApp: occlusion.fullscreen,
                        hasMaximizedWindow: occlusion.maximized,
                        isOtherAppPlayingAudio: sample.audioActive,
                        isOnBattery: sample.onBattery,
                        isLowPowerMode: sample.lowPower,
                        isOwnWindowVisible: ownVisible
                    )
                    nextStates[screen.displayID] = Self.evaluateRules(
                        conditions: conditions,
                        settings: self.settings
                    ).state
                }

                if nextStates != self.perDisplayStates {
                    self.perDisplayStates = nextStates
                    self.onStateChanged?(nextStates)
                }
            }
        }
    }

    /// Pure deterministic rule evaluator used both at runtime and in unit tests.
    /// Priority order: sleep > fullscreen > maximized > own window > low power > battery > audio.
    nonisolated public static func evaluateRules(
        conditions: GovernorConditions,
        settings: PerformanceSettings
    ) -> GovernorDecision {
        let candidates: [(Bool, PowerAction, String)] = [
            (conditions.isScreenSleeping, settings.onScreenSleep, "Screen Sleep"),
            (conditions.hasFullscreenApp, settings.onFullscreenApp, "Fullscreen App"),
            (conditions.hasMaximizedWindow, settings.onMaximizedWindow, "Window Covering"),
            (conditions.isOwnWindowVisible, .pause, "App Open"),
            (conditions.isLowPowerMode, settings.onLowPowerMode, "Low Power Mode"),
            (conditions.isOnBattery, settings.onBatteryPower, "Battery"),
            (conditions.isOtherAppPlayingAudio, settings.onOtherAppAudio, "Other Audio")
        ]

        var highestAction: PowerAction = .continuePlaying
        var highestReason: String?
        var shouldMute = false

        for (triggered, action, reason) in candidates where triggered {
            if action == .mute {
                shouldMute = true
            }
            if action.severity > highestAction.severity {
                highestAction = action
                highestReason = reason
            }
        }

        let effectiveFPS: Int
        switch highestAction {
        case .continuePlaying, .mute:
            effectiveFPS = settings.targetFPS
        case .throttle:
            effectiveFPS = min(settings.throttleFPS, settings.targetFPS)
        case .pause:
            effectiveFPS = 0
        }

        return GovernorDecision(
            action: highestAction,
            reason: highestReason,
            effectiveFPS: effectiveFPS,
            shouldMute: shouldMute || highestAction == .mute || highestAction == .pause,
            shouldPause: highestAction == .pause
        )
    }

    nonisolated public static func queryIsOnBatteryPower() -> Bool {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return false
        }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  let state = description[kIOPSPowerSourceStateKey] as? String else {
                continue
            }
            if state == kIOPSBatteryPowerValue {
                return true
            }
        }
        return false
    }

    nonisolated public static func queryOtherAppAudioPlaying(isOwnAudioPlaying: Bool) -> Bool {
        if isOwnAudioPlaying {
            // CoreAudio's device-running flag cannot isolate self reliably without private APIs;
            // avoid false-positive self-muting when our own wallpaper audio is enabled.
            return false
        }
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return false
        }

        var isRunning: UInt32 = 0
        var runSize = UInt32(MemoryLayout<UInt32>.size)
        var runAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(deviceID, &runAddress, 0, nil, &runSize, &isRunning) == noErr else {
            return false
        }
        return isRunning != 0
    }

    private struct WindowRect: Sendable {
        let bounds: CGRect
    }

    nonisolated private static func sampleSystemConditions(
        screens: [SampledScreen],
        excludingPID: pid_t,
        isOwnAudioPlaying: Bool
    ) -> SampledGovernorSnapshot {
        let onBattery = queryIsOnBatteryPower()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let audioActive = queryOtherAppAudioPlaying(isOwnAudioPlaying: isOwnAudioPlaying)
        let windows = fetchOnScreenNormalWindows(excludingPID: excludingPID)

        var occlusions: [CGDirectDisplayID: (fullscreen: Bool, maximized: Bool)] = [:]
        for screen in screens {
            occlusions[screen.displayID] = detectOcclusion(forBounds: screen.cgBounds, windows: windows)
        }
        return SampledGovernorSnapshot(
            onBattery: onBattery,
            lowPower: lowPower,
            audioActive: audioActive,
            occlusions: occlusions
        )
    }

    nonisolated private static func fetchOnScreenNormalWindows(excludingPID: pid_t) -> [WindowRect] {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var bundleCache: [pid_t: String] = [:]
        var result: [WindowRect] = []
        result.reserveCapacity(rawList.count)

        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID else { continue }
            guard let layer = entry[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let alpha = entry[kCGWindowAlpha as String] as? Double, alpha >= 0.99 else { continue }

            let bundleID: String
            if let cached = bundleCache[pid] {
                bundleID = cached
            } else {
                let resolved = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? ""
                bundleCache[pid] = resolved
                bundleID = resolved
            }

            if !bundleID.isEmpty && ignoredBundleIDs.contains(bundleID) {
                continue
            }
            if bundleID.isEmpty {
                let owner = (entry[kCGWindowOwnerName as String] as? String) ?? ""
                if ignoredFallbackOwners.contains(owner) {
                    continue
                }
            }

            guard let boundsDict = entry[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            if bounds.width < 200 || bounds.height < 200 { continue }
            result.append(WindowRect(bounds: bounds))
        }
        return result
    }

    nonisolated private static func detectOcclusion(
        forBounds cgBounds: CGRect,
        windows: [WindowRect]
    ) -> (fullscreen: Bool, maximized: Bool) {
        let screenArea = cgBounds.width * cgBounds.height
        guard screenArea > 0 else { return (false, false) }

        var isFullscreen = false
        var isMaximized = false

        for win in windows {
            let intersection = win.bounds.intersection(cgBounds)
            if intersection.isNull || intersection.isEmpty { continue }
            let ratio = (intersection.width * intersection.height) / screenArea
            if ratio >= 0.995 {
                isFullscreen = true
                isMaximized = true
                break
            } else if ratio >= 0.97 {
                isMaximized = true
            }
        }
        return (isFullscreen, isMaximized)
    }
}

public extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }

    var macPaperScreenID: String {
        displayID.map { String($0) } ?? localizedName
    }
}
