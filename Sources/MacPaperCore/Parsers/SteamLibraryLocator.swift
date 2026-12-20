import Foundation

public struct SteamLibraryLocator: Sendable {
    public static let wallpaperEngineAppID = "431960"

    public static var defaultMacSteamRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Steam", isDirectory: true)
    }

    public init() {}

    /// Discovers all local Steam Workshop `431960` directories on this Mac,
    /// including secondary/external Steam libraries referenced in `libraryfolders.vdf`.
    public func discoverLocalWorkshopDirectories(steamRoot: URL = defaultMacSteamRoot) -> [URL] {
        let fm = FileManager.default
        var libraryRoots: [URL] = []
        var seen = Set<String>()

        func appendIfNew(_ url: URL) {
            let key = url.standardizedFileURL.path
            if seen.insert(key).inserted {
                libraryRoots.append(url.standardizedFileURL)
            }
        }

        appendIfNew(steamRoot)

        let vdfURL = steamRoot.appendingPathComponent("steamapps/libraryfolders.vdf")
        if let vdfContent = try? String(contentsOf: vdfURL, encoding: .utf8) {
            for parsedPath in Self.parseLibraryFoldersVDF(vdfContent) {
                appendIfNew(URL(fileURLWithPath: parsedPath, isDirectory: true))
            }
        }

        return libraryRoots.compactMap { root in
            let workshopURL = root
                .appendingPathComponent("steamapps/workshop/content/\(Self.wallpaperEngineAppID)", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: workshopURL.path, isDirectory: &isDir), isDir.boolValue {
                return workshopURL.standardizedFileURL
            }
            return nil
        }
    }

    /// Parses Valve KeyValues `libraryfolders.vdf` (both legacy `"1" "/path"` and modern nested `{ "path" "..." }`).
    public static func parseLibraryFoldersVDF(_ content: String) -> [String] {
        var paths: [String] = []
        var seen = Set<String>()

        let lines = content.components(separatedBy: .newlines)
        for line in lines {
            let tokens = extractQuotedStrings(from: line)
            guard tokens.count >= 2 else { continue }
            let key = tokens[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = unescapeVDF(tokens[1])

            if key == "path" && !value.isEmpty {
                if seen.insert(value).inserted {
                    paths.append(value)
                }
            } else if !key.isEmpty && key.allSatisfy({ $0.isASCII && $0.isNumber }) {
                // Legacy format: "1" "/Volumes/Games/SteamLibrary"
                if value.hasPrefix("/") || value.contains(":\\") || value.contains(":/") {
                    if seen.insert(value).inserted {
                        paths.append(value)
                    }
                }
            }
        }
        return paths
    }

    /// Validates a user-chosen folder: accepts a single wallpaper directory, a `431960` workshop folder,
    /// or any container folder holding multiple wallpaper subdirectories.
    public static func isValidWallpaperOrContainerFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        if fm.fileExists(atPath: url.appendingPathComponent("project.json").path) {
            return true
        }
        guard let children = try? fm.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        return children.contains { child in
            if fm.fileExists(atPath: child.appendingPathComponent("project.json").path) {
                return true
            }
            guard let nested = try? fm.contentsOfDirectory(
                at: child,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else {
                return false
            }
            return nested.contains { sub in
                fm.fileExists(atPath: sub.appendingPathComponent("project.json").path)
            }
        }
    }

    private static func extractQuotedStrings(from line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuote = false
        var escaped = false
        var prevChar: Character?

        for ch in line {
            if !inQuote {
                if ch == "\"" {
                    inQuote = true
                    current = ""
                } else if ch == "/" && prevChar == "/" {
                    break
                }
            } else {
                if escaped {
                    current.append("\\")
                    current.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    result.append(current)
                    inQuote = false
                } else {
                    current.append(ch)
                }
            }
            prevChar = ch
        }
        return result
    }

    private static func unescapeVDF(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\\\", with: "\\")
           .replacingOccurrences(of: "\\/", with: "/")
           .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
