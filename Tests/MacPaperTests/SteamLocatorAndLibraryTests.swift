import Foundation
import Testing
@testable import MacPaperCore
@testable import MacPaperSceneEngine

@Suite("SteamLocatorAndLibrary")
struct SteamLocatorAndLibraryTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperSteamLibraryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func parseLibraryFoldersVDFLegacyAndModern() {
        let legacyVDF = """
        "LibraryFolders"
        {
            "TimeNextStatsReport"    "1600000000"
            "ContentStatsID"         "-123456789"
            "1"                      "/Volumes/External/SteamLibrary"
            "2"                      "D:\\\\Games\\\\SteamLibrary"
        }
        """
        let legacyPaths = SteamLibraryLocator.parseLibraryFoldersVDF(legacyVDF)
        #expect(legacyPaths == [
            "/Volumes/External/SteamLibrary",
            "D:\\Games\\SteamLibrary"
        ])

        let modernVDF = """
        "libraryfolders"
        {
            "0"
            {
                "path"        "/Users/example/Library/Application Support/Steam"
                "label"       ""
                "apps"
                {
                    "431960"  "123456789"
                }
            }
            "1"
            {
                "path"        "/Volumes/NVMe/SteamLibrary"
                "label"       "NVMe"
            }
        }
        """
        let modernPaths = SteamLibraryLocator.parseLibraryFoldersVDF(modernVDF)
        #expect(modernPaths == [
            "/Users/example/Library/Application Support/Steam",
            "/Volumes/NVMe/SteamLibrary"
        ])
    }

    @Test func discoverLocalWorkshopDirectoriesFromTempSteamRoot() throws {
        try withTempDir { tempDir in
            let fm = FileManager.default
            let primaryRoot = tempDir.appendingPathComponent("PrimarySteam", isDirectory: true)
            let secondaryRoot = tempDir.appendingPathComponent("SecondarySteam", isDirectory: true)

            let primaryWorkshop = primaryRoot.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
            let secondaryWorkshop = secondaryRoot.appendingPathComponent("steamapps/workshop/content/431960", isDirectory: true)
            try fm.createDirectory(at: primaryWorkshop, withIntermediateDirectories: true)
            try fm.createDirectory(at: secondaryWorkshop, withIntermediateDirectories: true)

            let vdf = """
            "libraryfolders"
            {
                "0"
                {
                    "path" "\(primaryRoot.path)"
                }
                "1"
                {
                    "path" "\(secondaryRoot.path)"
                }
            }
            """
            try Data(vdf.utf8).write(to: primaryRoot.appendingPathComponent("steamapps/libraryfolders.vdf"))

            let locator = SteamLibraryLocator()
            let found = locator.discoverLocalWorkshopDirectories(steamRoot: primaryRoot)
            #expect(found.count == 2)
            #expect(found.contains(primaryWorkshop.standardizedFileURL))
            #expect(found.contains(secondaryWorkshop.standardizedFileURL))
        }
    }

    @MainActor
    @Test func sampleGeneratorsCreateAllThreeValidPacksAndLibraryScanAndVideoImport() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("MacPaperLibraryAsyncTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let appSupport = tempDir.appendingPathComponent("AppSupport", isDirectory: true)
        let externalRoot = tempDir.appendingPathComponent("ExternalWallpapers", isDirectory: true)
        let sampleSourceDir = tempDir.appendingPathComponent("DirectSamples", isDirectory: true)
        try fm.createDirectory(at: externalRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: sampleSourceDir, withIntermediateDirectories: true)

        // 1. Generate all 3 sample packs (Scene .pkg, Web index.html, Video .mp4)
        let samples = try await SampleWallpaperGenerator.generateAllSamples(
            in: sampleSourceDir,
            sceneSampleBuilder: { try SampleSceneGenerator.generate(in: $0) }
        )
        #expect(samples.count == 3)

        let scenePack = try #require(samples.first(where: { $0.type == .scene }))
        let webPack = try #require(samples.first(where: { $0.type == .web }))
        let videoPack = try #require(samples.first(where: { $0.type == .video }))

        let sceneEntry = try #require(scenePack.entryFileURL)
        #expect(sceneEntry.pathExtension.lowercased() == "pkg")
        #expect(fm.fileExists(atPath: sceneEntry.path))
        #expect(fm.fileExists(atPath: scenePack.directoryURL.appendingPathComponent("project.json").path))

        let webEntry = try #require(webPack.entryFileURL)
        #expect(webEntry.lastPathComponent.lowercased() == "index.html")
        #expect(fm.fileExists(atPath: webEntry.path))
        #expect(fm.fileExists(atPath: webPack.directoryURL.appendingPathComponent("project.json").path))

        let generatedVideoURL = try #require(videoPack.entryFileURL)
        #expect(generatedVideoURL.pathExtension.lowercased() == "mp4")
        #expect(fm.fileExists(atPath: generatedVideoURL.path))
        #expect(fm.fileExists(atPath: videoPack.directoryURL.appendingPathComponent("project.json").path))

        // Verify generated scene.pkg is a valid archive containing scene.json
        let pkg = try PKGArchive(url: sceneEntry)
        #expect(pkg.contains(path: "scene.json"))

        // 2. Scan temp external wallpaper root via WallpaperLibraryStore
        let extItemDir = externalRoot.appendingPathComponent("custom-web", isDirectory: true)
        try fm.createDirectory(at: extItemDir, withIntermediateDirectories: true)
        try Data("<html><body>Hi</body></html>".utf8).write(to: extItemDir.appendingPathComponent("index.html"))
        try Data(#"{"title":"External Web","type":"web","file":"index.html"}"#.utf8)
            .write(to: extItemDir.appendingPathComponent("project.json"))

        let store = WallpaperLibraryStore(
            appSupportURL: appSupport,
            steamRootURL: tempDir.appendingPathComponent("EmptySteam", isDirectory: true),
            sceneSampleBuilder: { try SampleSceneGenerator.generate(in: $0) },
            autoScanOnInit: false
        )
        let added = await store.addExternalFolder(externalRoot)
        #expect(added)
        #expect(store.wallpapers.contains(where: { $0.title == "External Web" && $0.type == .web }))

        // 3. Import the real generated .mp4 video file into a valid wallpaper pack
        let imported = try await store.importVideo(at: generatedVideoURL, title: "Imported Wave")
        #expect(imported.title == "Imported Wave")
        #expect(imported.type == .video)
        #expect(imported.source == .imported)
        #expect(fm.fileExists(atPath: imported.directoryURL.appendingPathComponent("project.json").path))
        #expect(fm.fileExists(atPath: try #require(imported.entryFileURL).path))
        if let previewURL = imported.previewURL {
            #expect(fm.fileExists(atPath: previewURL.path))
        }
    }
}
