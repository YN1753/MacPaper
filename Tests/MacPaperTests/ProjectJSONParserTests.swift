import Foundation
import Testing
@testable import MacPaperCore

@Suite("ProjectJSONParser")
struct ProjectJSONParserTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperProjectJSONTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    private func makeSubdir(_ name: String, in root: URL) throws -> URL {
        let dir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func standardSceneProjectJSON() throws {
        try withTempDir { tempDir in
            let dir = try makeSubdir("123456789", in: tempDir)
            try Data("scene".utf8).write(to: dir.appendingPathComponent("scene.pkg"))
            try Data("img".utf8).write(to: dir.appendingPathComponent("preview.jpg"))

            let json = """
            {
              "title": "Neon Skyline",
              "type": "scene",
              "file": "scene.pkg",
              "preview": "preview.jpg",
              "description": "A vivid cyberpunk skyline.",
              "contentrating": "Everyone",
              "tags": ["Cyberpunk", "Night", "City"],
              "workshopid": "987654321"
            }
            """
            try Data(json.utf8).write(to: dir.appendingPathComponent("project.json"))

            let item = try ProjectJSONParser.parseDirectory(dir, source: .steamLocal)
            #expect(item.id == "workshop-987654321")
            #expect(item.workshopID == "987654321")
            #expect(item.title == "Neon Skyline")
            #expect(item.type == .scene)
            #expect(item.source == .steamLocal)
            #expect(item.descriptionText == "A vivid cyberpunk skyline.")
            #expect(item.contentRating == .everyone)
            #expect(item.tags == ["Cyberpunk", "Night", "City"])
            #expect(item.entryFileURL?.lastPathComponent == "scene.pkg")
            #expect(item.previewURL?.lastPathComponent == "preview.jpg")
            #expect(!item.isPreset)
            #expect(item.fileSizeBytes > 0)
        }
    }

    @Test func utf8BOMAndCommentsAndTrailingCommas() throws {
        try withTempDir { tempDir in
            let dir = try makeSubdir("bom-test", in: tempDir)
            try Data("html".utf8).write(to: dir.appendingPathComponent("index.html"))

            let jsonText = """
            {
              // Single-line comment
              "title": "BOM // Not a comment /* kept */",
              /* Multi-line
                 comment block */
              "type": "web",
              "file": "index.html",
              "description": "Line with comma, inside string,}",
              "tags": [
                "Aurora",
                "Clock",
              ],
              "contentrating": "pg13",
            }
            """
            var data = Data([0xEF, 0xBB, 0xBF])
            data.append(contentsOf: jsonText.utf8)

            let item = try ProjectJSONParser.parseData(data, in: dir, source: .externalFolder)
            #expect(item.title == "BOM // Not a comment /* kept */")
            #expect(item.type == .web)
            #expect(item.descriptionText == "Line with comma, inside string,}")
            #expect(item.tags == ["Aurora", "Clock"])
            #expect(item.contentRating == .questionable)
            #expect(item.entryFileURL?.lastPathComponent == "index.html")
            #expect(item.id.hasPrefix("local-"))
        }
    }

    @Test func userPropertiesParsingAndOrdering() throws {
        try withTempDir { tempDir in
            let dir = try makeSubdir("props-test", in: tempDir)
            try Data("html".utf8).write(to: dir.appendingPathComponent("index.html"))

            let json = """
            {
              "title": "Customizable Clock",
              "type": "Web",
              "file": "index.html",
              "general": {
                "properties": {
                  "greeting": {
                    "order": 5,
                    "text": "Greeting Text",
                    "type": "text",
                    "value": "Hello Apple Silicon"
                  },
                  "density": {
                    "order": 2,
                    "text": "Particle Density",
                    "type": "slider",
                    "min": 0,
                    "max": 100,
                    "step": 5,
                    "value": 65
                  },
                  "use24h": {
                    "order": 1,
                    "text": "24-Hour Clock",
                    "type": "bool",
                    "value": true
                  },
                  "accent": {
                    "order": 3,
                    "text": "Accent Color",
                    "type": "color",
                    "value": "0.2 0.6 1.0"
                  },
                  "theme": {
                    "order": 4,
                    "text": "Theme Mode",
                    "type": "combo",
                    "value": "dark",
                    "options": [
                      { "label": "Dark", "value": "dark" },
                      { "label": "Aurora", "value": "aurora" }
                    ],
                    "condition": "use24h.value == true"
                  }
                }
              }
            }
            """

            let item = try ProjectJSONParser.parseData(Data(json.utf8), in: dir)
            #expect(item.properties.map(\.key) == ["use24h", "density", "accent", "theme", "greeting"])

            let use24h = item.properties[0]
            #expect(use24h.type == .bool)
            #expect(use24h.defaultValue == .bool(true))

            let density = item.properties[1]
            #expect(density.type == .slider)
            #expect(density.defaultValue == .number(65))
            #expect(density.min == 0)
            #expect(density.max == 100)
            #expect(density.step == 5)

            let accent = item.properties[2]
            #expect(accent.type == .color)
            if case let .color(r, g, b) = accent.defaultValue {
                #expect(abs(r - 0.2) < 0.0001)
                #expect(abs(g - 0.6) < 0.0001)
                #expect(abs(b - 1.0) < 0.0001)
            } else {
                Issue.record("Expected .color property value, got \(accent.defaultValue)")
            }

            let theme = item.properties[3]
            #expect(theme.type == .combo)
            #expect(theme.defaultValue == .string("dark"))
            #expect(theme.options.count == 2)
            #expect(theme.options[1].label == "Aurora")
            #expect(theme.options[1].value == "aurora")
            #expect(theme.condition == "use24h.value == true")

            let greeting = item.properties[4]
            #expect(greeting.type == .text)
            #expect(greeting.defaultValue == .string("Hello Apple Silicon"))
        }
    }

    @Test func colorParsingHexAnd255Range() throws {
        let hex = try #require(WallpaperPropertyValue.parseColorString("#FF8000"))
        #expect(abs(hex.r - 1.0) < 0.001)
        #expect(abs(hex.g - (128.0 / 255.0)) < 0.001)
        #expect(abs(hex.b - 0.0) < 0.001)

        let rgb255 = try #require(WallpaperPropertyValue.parseColorString("51, 153, 255"))
        #expect(abs(rgb255.r - (51.0 / 255.0)) < 0.001)
        #expect(abs(rgb255.g - (153.0 / 255.0)) < 0.001)
        #expect(abs(rgb255.b - 1.0) < 0.001)
    }

    @Test func presetDetectionAndWorkshopIDFromFolderName() throws {
        try withTempDir { tempDir in
            let dir = try makeSubdir("246813579", in: tempDir)
            let json = """
            {
              "title": "Minimal Preset",
              "dependency": "111222333",
              "preset": {
                "speed": 2
              }
            }
            """

            let item = try ProjectJSONParser.parseData(Data(json.utf8), in: dir)
            #expect(item.isPreset)
            #expect(item.dependencyID == "111222333")
            #expect(item.workshopID == "246813579")
            #expect(item.id == "workshop-246813579")
        }
    }

    @Test func nonStandardEntryFileFallbackAndCaseInsensitivity() throws {
        try withTempDir { tempDir in
            // Fallback to discovered video when declared file is missing and type omitted
            let videoDir = try makeSubdir("fallback-video", in: tempDir)
            try Data("mp4".utf8).write(to: videoDir.appendingPathComponent("loop.mp4"))
            try Data("png".utf8).write(to: videoDir.appendingPathComponent("PREVIEW.PNG"))

            let videoJSON = """
            {
              "file": "missing-original.mp4"
            }
            """
            let videoItem = try ProjectJSONParser.parseData(Data(videoJSON.utf8), in: videoDir)
            #expect(videoItem.title == "fallback-video")
            #expect(videoItem.type == .video)
            #expect(videoItem.entryFileURL?.lastPathComponent == "loop.mp4")
            #expect(videoItem.previewURL?.lastPathComponent.lowercased() == "preview.png")

            // Fallback to Windows backslash path with case mismatch
            let nestedDir = try makeSubdir("backslash-web", in: tempDir)
            let sub = nestedDir.appendingPathComponent("WebAssets", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data("html".utf8).write(to: sub.appendingPathComponent("Main.HTML"))

            let nestedJSON = """
            {
              "title": "Nested Web",
              "file": "webassets\\\\main.html"
            }
            """
            let nestedItem = try ProjectJSONParser.parseData(Data(nestedJSON.utf8), in: nestedDir)
            #expect(nestedItem.type == .web)
            #expect(nestedItem.entryFileURL?.lastPathComponent.lowercased() == "main.html")
            #expect(nestedItem.entryFileURL?.deletingLastPathComponent().lastPathComponent.lowercased() == "webassets")
            #expect(FileManager.default.fileExists(atPath: try #require(nestedItem.entryFileURL).path))

            // Fallback to scene.pkg when file field absent
            let pkgDir = try makeSubdir("fallback-scene", in: tempDir)
            try Data("pkg".utf8).write(to: pkgDir.appendingPathComponent("scene.pkg"))
            let pkgItem = try ProjectJSONParser.parseData(Data("{}".utf8), in: pkgDir)
            #expect(pkgItem.type == .scene)
            #expect(pkgItem.entryFileURL?.lastPathComponent == "scene.pkg")
        }
    }

    @Test func invalidAndMissingProjectJSONThrows() throws {
        try withTempDir { tempDir in
            let emptyDir = try makeSubdir("missing-json", in: tempDir)
            #expect(throws: ProjectJSONError.self) {
                _ = try ProjectJSONParser.parseDirectory(emptyDir)
            }

            let badDir = try makeSubdir("bad-json", in: tempDir)
            try Data("[1, 2, 3]".utf8).write(to: badDir.appendingPathComponent("project.json"))
            #expect(throws: ProjectJSONError.self) {
                _ = try ProjectJSONParser.parseDirectory(badDir)
            }
        }
    }
}
