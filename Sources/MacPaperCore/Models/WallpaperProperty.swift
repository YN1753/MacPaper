import Foundation

public enum PropertyType: String, Codable, CaseIterable, Sendable {
    case slider
    case bool
    case color
    case combo
    case text
    case file
    case scenetexture
    case unknown

    public static func from(rawType: String?) -> PropertyType {
        guard let normalized = rawType?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .unknown
        }
        switch normalized {
        case "slider": return .slider
        case "bool", "boolean": return .bool
        case "color", "colour": return .color
        case "combo", "dropdown", "select": return .combo
        case "text", "textinput": return .text
        case "file": return .file
        case "scenetexture": return .scenetexture
        default: return .unknown
        }
    }
}

public struct PropertyOption: Codable, Hashable, Sendable, Identifiable {
    public var id: String { value }
    public var label: String
    public var value: String

    public init(label: String, value: String) {
        self.label = label
        self.value = value
    }
}

public enum WallpaperPropertyValue: Codable, Hashable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case color(r: Double, g: Double, b: Double)

    public var boolValue: Bool? {
        switch self {
        case .bool(let v): return v
        case .number(let v): return v != 0
        case .string(let v):
            let lower = v.lowercased()
            if lower == "true" || lower == "1" { return true }
            if lower == "false" || lower == "0" { return false }
            return nil
        default: return nil
        }
    }

    public var numberValue: Double? {
        switch self {
        case .number(let v): return v
        case .bool(let v): return v ? 1.0 : 0.0
        case .string(let v): return Double(v.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    public var stringValue: String {
        switch self {
        case .bool(let v): return v ? "true" : "false"
        case .number(let v):
            if v == floor(v) { return String(Int(v)) }
            return String(format: "%.4f", v)
        case .string(let v): return v
        case .color(let r, let g, let b):
            return Self.formatColor(r: r, g: g, b: b)
        }
    }

    public var colorTuple: (r: Double, g: Double, b: Double)? {
        switch self {
        case .color(let r, let g, let b):
            return (r, g, b)
        case .string(let s):
            return Self.parseColorString(s)
        default:
            return nil
        }
    }

    public static func formatColor(r: Double, g: Double, b: Double) -> String {
        String(format: "%.4f %.4f %.4f", clamp01(r), clamp01(g), clamp01(b))
    }

    public static func parseColorString(_ raw: String) -> (r: Double, g: Double, b: Double)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("#") {
            let hex = String(trimmed.dropFirst())
            guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return (r, g, b)
        }
        let parts = trimmed.split(whereSeparator: { $0 == " " || $0 == "," }).compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        let maxVal = max(parts[0], parts[1], parts[2])
        if maxVal > 1.0 {
            return (clamp01(parts[0] / 255.0), clamp01(parts[1] / 255.0), clamp01(parts[2] / 255.0))
        }
        return (clamp01(parts[0]), clamp01(parts[1]), clamp01(parts[2]))
    }

    public func toJSONObject() -> Any {
        switch self {
        case .bool(let v): return v
        case .number(let v): return v
        case .string(let v): return v
        case .color(let r, let g, let b): return Self.formatColor(r: r, g: g, b: b)
        }
    }

    private static func clamp01(_ v: Double) -> Double {
        min(max(v, 0.0), 1.0)
    }
}

public struct WallpaperPropertyDefinition: Identifiable, Codable, Hashable, Sendable {
    public var id: String { key }
    public var key: String
    public var text: String
    public var type: PropertyType
    public var defaultValue: WallpaperPropertyValue
    public var order: Int
    public var min: Double?
    public var max: Double?
    public var step: Double?
    public var options: [PropertyOption]
    public var condition: String?

    public init(
        key: String,
        text: String,
        type: PropertyType,
        defaultValue: WallpaperPropertyValue,
        order: Int = 0,
        min: Double? = nil,
        max: Double? = nil,
        step: Double? = nil,
        options: [PropertyOption] = [],
        condition: String? = nil
    ) {
        self.key = key
        self.text = text
        self.type = type
        self.defaultValue = defaultValue
        self.order = order
        self.min = min
        self.max = max
        self.step = step
        self.options = options
        self.condition = condition
    }
}
