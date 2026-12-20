import Foundation

public enum WallpaperType: String, Codable, CaseIterable, Identifiable, Sendable {
    case scene
    case video
    case web
    case application
    case unknown

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .scene: return "Scene"
        case .video: return "Video"
        case .web: return "Web"
        case .application: return "Application"
        case .unknown: return "Unknown"
        }
    }

    public var badgeLabel: String {
        switch self {
        case .scene: return "METAL SCENE"
        case .video: return "VIDEO"
        case .web: return "WEB"
        case .application: return "APP"
        case .unknown: return "OTHER"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .scene: return "sparkles.rectangle.stack"
        case .video: return "film"
        case .web: return "globe"
        case .application: return "app.dashed"
        case .unknown: return "questionmark.square"
        }
    }

    public static func from(rawType: String?) -> WallpaperType {
        guard let normalized = rawType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .unknown
        }
        switch normalized {
        case "scene": return .scene
        case "video": return .video
        case "web", "html": return .web
        case "application", "app": return .application
        default: return .unknown
        }
    }
}

public enum ContentRating: String, Codable, CaseIterable, Identifiable, Sendable {
    case everyone = "Everyone"
    case questionable = "Questionable"
    case mature = "Mature"

    public var id: String { rawValue }

    public static func from(rawRating: String?) -> ContentRating {
        guard let normalized = rawRating?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .everyone
        }
        switch normalized {
        case "questionable", "pg13": return .questionable
        case "mature", "r": return .mature
        default: return .everyone
        }
    }
}

public enum FillMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fill
    case fit
    case stretch
    case center

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fill: return "Fill"
        case .fit: return "Fit"
        case .stretch: return "Stretch"
        case .center: return "Center"
        }
    }
}

public enum WallpaperSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case steamLocal
    case externalFolder
    case imported
    case sample

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .steamLocal: return "Steam"
        case .externalFolder: return "Local"
        case .imported: return "Imported"
        case .sample: return "Sample"
        }
    }

    public var sfSymbol: String {
        switch self {
        case .steamLocal: return "externaldrive.connected.to.line.below"
        case .externalFolder: return "folder"
        case .imported: return "square.and.arrow.down"
        case .sample: return "wand.and.stars"
        }
    }
}

public struct WallpaperItem: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var title: String
    public var type: WallpaperType
    public var directoryURL: URL
    public var entryFileURL: URL?
    public var previewURL: URL?
    public var descriptionText: String
    public var tags: [String]
    public var contentRating: ContentRating
    public var workshopID: String?
    public var source: WallpaperSource
    public var isFavorite: Bool
    public var isPreset: Bool
    public var dependencyID: String?
    public var properties: [WallpaperPropertyDefinition]
    public var fileSizeBytes: Int64
    public var addedAt: Date

    public init(
        id: String,
        title: String,
        type: WallpaperType,
        directoryURL: URL,
        entryFileURL: URL? = nil,
        previewURL: URL? = nil,
        descriptionText: String = "",
        tags: [String] = [],
        contentRating: ContentRating = .everyone,
        workshopID: String? = nil,
        source: WallpaperSource = .externalFolder,
        isFavorite: Bool = false,
        isPreset: Bool = false,
        dependencyID: String? = nil,
        properties: [WallpaperPropertyDefinition] = [],
        fileSizeBytes: Int64 = 0,
        addedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.type = type
        self.directoryURL = directoryURL
        self.entryFileURL = entryFileURL
        self.previewURL = previewURL
        self.descriptionText = descriptionText
        self.tags = tags
        self.contentRating = contentRating
        self.workshopID = workshopID
        self.source = source
        self.isFavorite = isFavorite
        self.isPreset = isPreset
        self.dependencyID = dependencyID
        self.properties = properties
        self.fileSizeBytes = fileSizeBytes
        self.addedAt = addedAt
    }

    public var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    public var defaultPropertyValues: [String: WallpaperPropertyValue] {
        var result: [String: WallpaperPropertyValue] = [:]
        for def in properties {
            result[def.key] = def.defaultValue
        }
        return result
    }
}

public struct WallpaperPreset: Identifiable, Codable, Hashable, Sendable {
    public let id: String
    public var name: String
    public var wallpaperID: String
    public var fillMode: FillMode
    public var volume: Double
    public var playbackRate: Double
    public var fpsLimit: Int
    public var brightness: Double
    public var contrast: Double
    public var saturation: Double
    public var propertyOverrides: [String: WallpaperPropertyValue]

    public init(
        id: String = UUID().uuidString,
        name: String,
        wallpaperID: String,
        fillMode: FillMode = .fill,
        volume: Double = 0.0,
        playbackRate: Double = 1.0,
        fpsLimit: Int = 60,
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        saturation: Double = 1.0,
        propertyOverrides: [String: WallpaperPropertyValue] = [:]
    ) {
        self.id = id
        self.name = name
        self.wallpaperID = wallpaperID
        self.fillMode = fillMode
        self.volume = volume
        self.playbackRate = playbackRate
        self.fpsLimit = fpsLimit
        self.brightness = brightness
        self.contrast = contrast
        self.saturation = saturation
        self.propertyOverrides = propertyOverrides
    }
}

public struct DisplayAssignment: Codable, Hashable, Sendable {
    public var screenID: String
    public var wallpaperID: String
    public var fillMode: FillMode
    public var volume: Double
    public var playbackRate: Double
    public var fpsLimit: Int
    public var brightness: Double
    public var saturation: Double
    public var contrast: Double
    public var propertyOverrides: [String: WallpaperPropertyValue]

    public init(
        screenID: String,
        wallpaperID: String,
        fillMode: FillMode = .fill,
        volume: Double = 0.0,
        playbackRate: Double = 1.0,
        fpsLimit: Int = 60,
        brightness: Double = 0.0,
        saturation: Double = 1.0,
        contrast: Double = 1.0,
        propertyOverrides: [String: WallpaperPropertyValue] = [:]
    ) {
        self.screenID = screenID
        self.wallpaperID = wallpaperID
        self.fillMode = fillMode
        self.volume = volume
        self.playbackRate = playbackRate
        self.fpsLimit = fpsLimit
        self.brightness = brightness
        self.saturation = saturation
        self.contrast = contrast
        self.propertyOverrides = propertyOverrides
    }

    public func resolvedProperties(for item: WallpaperItem) -> [String: WallpaperPropertyValue] {
        var merged = item.defaultPropertyValues
        for (key, value) in propertyOverrides {
            merged[key] = value
        }
        return merged
    }
}
