import Foundation

public enum ProjectJSONError: Error, LocalizedError {
    case fileNotFound(URL)
    case invalidJSON(URL)
    case missingEntryFile(URL)

    public var errorDescription: String? {
        switch self {
        case .fileNotFound(let url):
            return "project.json not found at \(url.path)"
        case .invalidJSON(let url):
            return "Invalid JSON in \(url.path)"
        case .missingEntryFile(let url):
            return "No supported wallpaper entry file found in \(url.path)"
        }
    }
}

public enum ProjectJSONParser {
    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv"]
    private static let previewNames = ["preview.jpg", "preview.jpeg", "preview.png", "preview.gif", "preview.webp"]

    public static func parseDirectory(
        _ directoryURL: URL,
        source: WallpaperSource = .externalFolder,
        computeDirectorySize: Bool = true
    ) throws -> WallpaperItem {
        let fm = FileManager.default
        let projectURL = directoryURL.appendingPathComponent("project.json")
        guard fm.fileExists(atPath: projectURL.path) else {
            throw ProjectJSONError.fileNotFound(projectURL)
        }
        let rawData = try Data(contentsOf: projectURL)
        return try parseData(
            rawData,
            in: directoryURL,
            source: source,
            computeDirectorySize: computeDirectorySize
        )
    }

    public static func parseData(
        _ data: Data,
        in directoryURL: URL,
        source: WallpaperSource = .externalFolder,
        computeDirectorySize: Bool = true
    ) throws -> WallpaperItem {
        let sanitized = sanitizeJSON(data)
        guard let root = try JSONSerialization.jsonObject(with: sanitized, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw ProjectJSONError.invalidJSON(directoryURL.appendingPathComponent("project.json"))
        }

        let title = stringValue(root["title"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = directoryURL.lastPathComponent
        let resolvedTitle = (title?.isEmpty == false) ? title! : fallbackTitle

        var type = WallpaperType.from(rawType: stringValue(root["type"]))
        let declaredFile = stringValue(root["file"])
        let declaredPreview = stringValue(root["preview"])
        let descriptionText = stringValue(root["description"]) ?? ""
        let contentRating = ContentRating.from(rawRating: stringValue(root["contentrating"]))
        let workshopID = asciiNumericID(stringValue(root["workshopid"]))
            ?? asciiNumericID(directoryURL.lastPathComponent)

        var tags: [String] = []
        if let rawTags = root["tags"] as? [Any] {
            tags = rawTags.compactMap { stringValue($0) }.filter { !$0.isEmpty }
        }

        let isPreset = (root["preset"] != nil) || (root["dependency"] != nil && type == .unknown)
        let dependencyID = stringValue(root["dependency"])

        let entryURL = resolveEntryFile(
            in: directoryURL,
            declaredFile: declaredFile,
            type: &type
        )
        let previewURL = resolvePreviewFile(in: directoryURL, declaredPreview: declaredPreview)
        let properties = parseProperties(from: root)

        let id = workshopID.map { "workshop-\($0)" } ?? "local-\(stableHash(directoryURL.standardizedFileURL.path))"
        let fileSize: Int64 = computeDirectorySize ? directorySize(of: directoryURL) : 0

        return WallpaperItem(
            id: id,
            title: resolvedTitle,
            type: type,
            directoryURL: directoryURL.standardizedFileURL,
            entryFileURL: entryURL,
            previewURL: previewURL,
            descriptionText: descriptionText,
            tags: tags,
            contentRating: contentRating,
            workshopID: workshopID,
            source: source,
            isFavorite: false,
            isPreset: isPreset,
            dependencyID: dependencyID,
            properties: properties,
            fileSizeBytes: fileSize,
            addedAt: Date()
        )
    }

    public static func sanitizeJSON(_ data: Data) -> Data {
        var bytes = [UInt8](data)
        // Strip UTF-8 BOM if present
        if bytes.count >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF {
            bytes.removeFirst(3)
        }
        guard var text = String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) else {
            return data
        }
        // Strip single-line // comments and trailing commas before } or ] outside strings
        text = stripCommentsAndTrailingCommas(text)
        return Data(text.utf8)
    }

    private static func stripCommentsAndTrailingCommas(_ input: String) -> String {
        let chars = Array(input)
        var withoutComments = ""
        withoutComments.reserveCapacity(chars.count)

        var i = 0
        var inString = false
        var escaped = false
        while i < chars.count {
            let c = chars[i]
            if inString {
                withoutComments.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                withoutComments.append(c)
                i += 1
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
                while i < chars.count && chars[i] != "\n" {
                    i += 1
                }
                continue
            }
            if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
                i += 2
                while i + 1 < chars.count && !(chars[i] == "*" && chars[i + 1] == "/") {
                    i += 1
                }
                i += 2
                continue
            }
            withoutComments.append(c)
            i += 1
        }

        // Remove trailing commas before closing '}' or ']'
        let c2 = Array(withoutComments)
        var output = ""
        output.reserveCapacity(c2.count)
        inString = false
        escaped = false
        i = 0
        while i < c2.count {
            let c = c2[i]
            if inString {
                output.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                output.append(c)
                i += 1
                continue
            }
            if c == "," {
                var j = i + 1
                while j < c2.count && (c2[j] == " " || c2[j] == "\t" || c2[j] == "\r" || c2[j] == "\n") {
                    j += 1
                }
                if j < c2.count && (c2[j] == "}" || c2[j] == "]") {
                    i += 1
                    continue
                }
            }
            output.append(c)
            i += 1
        }
        return output
    }

    private static func resolveEntryFile(
        in directoryURL: URL,
        declaredFile: String?,
        type: inout WallpaperType
    ) -> URL? {
        let fm = FileManager.default

        if let declaredFile, !declaredFile.isEmpty {
            let cleaned = declaredFile.replacingOccurrences(of: "\\", with: "/")
            let candidate = directoryURL.appendingPathComponent(cleaned)
            if isRegularFile(candidate) {
                if type == .unknown {
                    type = inferType(from: candidate)
                }
                return candidate
            }
            // Case-insensitive direct child match
            if let match = findCaseInsensitive(relativePath: cleaned, in: directoryURL), isRegularFile(match) {
                if type == .unknown {
                    type = inferType(from: match)
                }
                return match
            }
        }

        // Fallback discovery for non-standard packages
        let candidates = ["scene.pkg", "scene.json", "index.html", "index.htm"]
        for name in candidates {
            let url = directoryURL.appendingPathComponent(name)
            if isRegularFile(url) {
                if type == .unknown {
                    type = inferType(from: url)
                }
                return url
            }
        }

        if let contents = try? fm.contentsOfDirectory(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            if let video = contents.first(where: { videoExtensions.contains($0.pathExtension.lowercased()) }) {
                if type == .unknown { type = .video }
                return video
            }
            if let html = contents.first(where: { ["html", "htm"].contains($0.pathExtension.lowercased()) }) {
                if type == .unknown { type = .web }
                return html
            }
            if let pkg = contents.first(where: { $0.pathExtension.lowercased() == "pkg" }) {
                if type == .unknown { type = .scene }
                return pkg
            }
        }
        return nil
    }

    private static func resolvePreviewFile(in directoryURL: URL, declaredPreview: String?) -> URL? {
        let fm = FileManager.default
        if let declaredPreview, !declaredPreview.isEmpty {
            let cleaned = declaredPreview.replacingOccurrences(of: "\\", with: "/")
            let candidate = directoryURL.appendingPathComponent(cleaned)
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            if let match = findCaseInsensitive(relativePath: cleaned, in: directoryURL) {
                return match
            }
        }
        for name in previewNames {
            let url = directoryURL.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    private static func inferType(from url: URL) -> WallpaperType {
        let ext = url.pathExtension.lowercased()
        if ext == "pkg" || ext == "json" { return .scene }
        if ext == "html" || ext == "htm" { return .web }
        if videoExtensions.contains(ext) { return .video }
        return .unknown
    }

    private static func parseProperties(from root: [String: Any]) -> [WallpaperPropertyDefinition] {
        guard let general = root["general"] as? [String: Any],
              let propsDict = general["properties"] as? [String: Any] else {
            return []
        }

        var defs: [WallpaperPropertyDefinition] = []
        defs.reserveCapacity(propsDict.count)

        for (key, rawValue) in propsDict {
            guard let info = rawValue as? [String: Any] else { continue }
            let propType = PropertyType.from(rawType: stringValue(info["type"]))
            let rawText = stringValue(info["text"]) ?? key
            let text = localizedPropertyLabel(rawText)
            let order = intValue(info["order"]) ?? 0
            let minVal = doubleValue(info["min"])
            let maxVal = doubleValue(info["max"])
            let stepVal = doubleValue(info["step"])
            let condition = stringValue(info["condition"])

            var options: [PropertyOption] = []
            if let rawOptions = info["options"] as? [[String: Any]] {
                options = rawOptions.compactMap { opt in
                    guard let val = stringValue(opt["value"]) else { return nil }
                    let label = stringValue(opt["label"]) ?? val
                    return PropertyOption(label: label, value: val)
                }
            }

            let defaultValue = parsePropertyValue(raw: info["value"], type: propType)
            defs.append(
                WallpaperPropertyDefinition(
                    key: key,
                    text: text,
                    type: propType,
                    defaultValue: defaultValue,
                    order: order,
                    min: minVal,
                    max: maxVal,
                    step: stepVal,
                    options: options,
                    condition: condition
                )
            )
        }

        return defs.sorted {
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.key < $1.key
        }
    }

    private static func parsePropertyValue(raw: Any?, type: PropertyType) -> WallpaperPropertyValue {
        switch type {
        case .bool:
            if let b = raw as? Bool { return .bool(b) }
            if let n = raw as? NSNumber { return .bool(n.boolValue) }
            if let s = raw as? String { return .bool(s.lowercased() == "true" || s == "1") }
            return .bool(false)
        case .slider:
            if let d = doubleValue(raw) { return .number(d) }
            return .number(0)
        case .color:
            if let s = stringValue(raw), let c = WallpaperPropertyValue.parseColorString(s) {
                return .color(r: c.r, g: c.g, b: c.b)
            }
            return .color(r: 1, g: 1, b: 1)
        case .combo, .text, .file, .scenetexture, .unknown:
            return .string(stringValue(raw) ?? "")
        }
    }

    private static func findCaseInsensitive(relativePath: String, in root: URL) -> URL? {
        let components = relativePath.split(separator: "/").map(String.init)
        var current = root
        let fm = FileManager.default
        for component in components {
            guard let items = try? fm.contentsOfDirectory(atPath: current.path),
                  let match = items.first(where: { $0.caseInsensitiveCompare(component) == .orderedSame }) else {
                return nil
            }
            current = current.appendingPathComponent(match)
        }
        return current
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private static func asciiNumericID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return nil
        }
        return trimmed
    }

    private static func localizedPropertyLabel(_ raw: String) -> String {
        switch raw {
        case "ui_browse_properties_scheme_color": return "主题色"
        case "ui_browse_properties_alignment": return "对齐方式"
        case "ui_browse_properties_alignment_position": return "位置偏移"
        case "ui_browse_properties_playback_rate": return "播放速度"
        case "ui_browse_properties_volume": return "音量"
        default: return raw
        }
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String { return s }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return nil
            }
            return n.stringValue
        }
        return nil
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    public static func directorySize(of url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    public static func stableHash(_ string: String) -> String {
        // FNV-1a 64-bit deterministic hash
        var hash: UInt64 = 14695981039346656037
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }
}
