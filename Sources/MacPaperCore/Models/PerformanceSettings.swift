import Foundation

public enum PowerAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case continuePlaying
    case mute
    case throttle
    case pause

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .continuePlaying: return "Continue"
        case .mute: return "Mute"
        case .throttle: return "Throttle (15 FPS)"
        case .pause: return "Pause"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .continuePlaying: return "play.circle"
        case .mute: return "speaker.slash"
        case .throttle: return "tortoise"
        case .pause: return "pause.circle"
        }
    }

    public var severity: Int {
        switch self {
        case .continuePlaying: return 0
        case .mute: return 1
        case .throttle: return 2
        case .pause: return 3
        }
    }
}

public struct PerformanceSettings: Codable, Equatable, Sendable {
    public static let availableFPSOptions: [Int] = [15, 24, 30, 60, 120]

    public var targetFPS: Int
    public var throttleFPS: Int
    public var onFullscreenApp: PowerAction
    public var onMaximizedWindow: PowerAction
    public var onOtherAppAudio: PowerAction
    public var onBatteryPower: PowerAction
    public var onLowPowerMode: PowerAction
    public var onScreenSleep: PowerAction
    public var showMenuBarTelemetry: Bool
    public var pauseWhileWindowVisible: Bool
    public var enableDesktopSnapshotSync: Bool
    public var autoCheckForUpdates: Bool
    public var trustedWebWallpaperIDs: Set<String>

    public init(
        targetFPS: Int = 60,
        throttleFPS: Int = 15,
        onFullscreenApp: PowerAction = .pause,
        onMaximizedWindow: PowerAction = .pause,
        onOtherAppAudio: PowerAction = .mute,
        onBatteryPower: PowerAction = .throttle,
        onLowPowerMode: PowerAction = .pause,
        onScreenSleep: PowerAction = .pause,
        showMenuBarTelemetry: Bool = true,
        pauseWhileWindowVisible: Bool = false,
        enableDesktopSnapshotSync: Bool = false,
        autoCheckForUpdates: Bool = true,
        trustedWebWallpaperIDs: Set<String> = []
    ) {
        self.targetFPS = targetFPS
        self.throttleFPS = throttleFPS
        self.onFullscreenApp = onFullscreenApp
        self.onMaximizedWindow = onMaximizedWindow
        self.onOtherAppAudio = onOtherAppAudio
        self.onBatteryPower = onBatteryPower
        self.onLowPowerMode = onLowPowerMode
        self.onScreenSleep = onScreenSleep
        self.showMenuBarTelemetry = showMenuBarTelemetry
        self.pauseWhileWindowVisible = pauseWhileWindowVisible
        self.enableDesktopSnapshotSync = enableDesktopSnapshotSync
        self.autoCheckForUpdates = autoCheckForUpdates
        self.trustedWebWallpaperIDs = trustedWebWallpaperIDs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.targetFPS = try c.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 60
        self.throttleFPS = try c.decodeIfPresent(Int.self, forKey: .throttleFPS) ?? 15
        self.onFullscreenApp = try c.decodeIfPresent(PowerAction.self, forKey: .onFullscreenApp) ?? .pause
        self.onMaximizedWindow = try c.decodeIfPresent(PowerAction.self, forKey: .onMaximizedWindow) ?? .pause
        self.onOtherAppAudio = try c.decodeIfPresent(PowerAction.self, forKey: .onOtherAppAudio) ?? .mute
        self.onBatteryPower = try c.decodeIfPresent(PowerAction.self, forKey: .onBatteryPower) ?? .throttle
        self.onLowPowerMode = try c.decodeIfPresent(PowerAction.self, forKey: .onLowPowerMode) ?? .pause
        self.onScreenSleep = try c.decodeIfPresent(PowerAction.self, forKey: .onScreenSleep) ?? .pause
        self.showMenuBarTelemetry = try c.decodeIfPresent(Bool.self, forKey: .showMenuBarTelemetry) ?? true
        self.pauseWhileWindowVisible = try c.decodeIfPresent(Bool.self, forKey: .pauseWhileWindowVisible) ?? false
        self.enableDesktopSnapshotSync = try c.decodeIfPresent(Bool.self, forKey: .enableDesktopSnapshotSync) ?? false
        self.autoCheckForUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckForUpdates) ?? true
        self.trustedWebWallpaperIDs = try c.decodeIfPresent(Set<String>.self, forKey: .trustedWebWallpaperIDs) ?? []
    }
}
