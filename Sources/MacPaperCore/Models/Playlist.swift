import Foundation

public enum PlaylistSwitchMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case timer
    case onWake
    case videoEnd
    case manual

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .timer: return "Timer"
        case .onWake: return "On Wake"
        case .videoEnd: return "Video End"
        case .manual: return "Manual Only"
        }
    }
}

public enum PlaylistOrder: String, Codable, CaseIterable, Identifiable, Sendable {
    case sequential
    case random

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sequential: return "Sequential"
        case .random: return "Shuffle"
        }
    }
}

public struct WallpaperPlaylist: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var wallpaperIDs: [String]
    public var screenID: String
    public var switchMode: PlaylistSwitchMode
    public var intervalMinutes: Double
    public var order: PlaylistOrder
    public var crossfadeSeconds: Double
    public var isEnabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        wallpaperIDs: [String] = [],
        screenID: String = "all",
        switchMode: PlaylistSwitchMode = .timer,
        intervalMinutes: Double = 15,
        order: PlaylistOrder = .sequential,
        crossfadeSeconds: Double = 0.6,
        isEnabled: Bool = false
    ) {
        self.id = id
        self.name = name
        self.wallpaperIDs = wallpaperIDs
        self.screenID = screenID
        self.switchMode = switchMode
        self.intervalMinutes = max(0.5, intervalMinutes)
        self.order = order
        self.crossfadeSeconds = max(0, min(crossfadeSeconds, 3.0))
        self.isEnabled = isEnabled
    }
}
