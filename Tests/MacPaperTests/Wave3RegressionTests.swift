import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import MacPaperCore
@testable import MacPaperRenderers
@testable import MacPaperSceneEngine
@testable import MacPaperSteam

@Suite("Wave3Regressions")
struct Wave3RegressionTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperWave3Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func depotManifestWrappedBase64PlaintextAndDriveLetterCheck() throws {
        let depotKey = Data((0..<32).map { UInt8((0x73 ^ ($0 * 9)) & 0xFF) })
        let longName = "anime-girl-purple-water-moewalls-com-4k-animated-wallpaper-loop.mp4"
        let encryptedBytes = try SteamCrypto.encryptBuffer(Data((longName + "\0").utf8), key: depotKey)
        // Simulate Valve's col-72 newline-wrapped base64 string (real regression from 3607702800).
        let wrappedBase64 = encryptedBytes.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed]) + "\n"
        #expect(wrappedBase64.contains("\n"))

        let decrypted = try DepotManifest.decryptFilename(wrappedBase64, key: depotKey)
        #expect(decrypted == longName)

        // Parse manifest with filenamesEncrypted == false (no depotKey required)
        let plainFile = DepotManifestFile(filename: "videos/a:b.mp4", size: 128, flags: 0)
        let plainMeta = DepotManifestMetadata(depotID: 431960, manifestID: 12345, filenamesEncrypted: false)
        let plainManifestData = try DepotManifest.encodeRawForTesting(metadata: plainMeta, files: [plainFile], encryptFilenamesWithKey: nil)
        let parsedPlain = try DepotManifest.parseRaw(plainManifestData, depotKey: nil)
        #expect(!parsedPlain.metadata.filenamesEncrypted)
        #expect(parsedPlain.files.first?.filename == "videos/a:b.mp4")

        // Legitimate macOS filename with ':' as second char ("a:b.mp4") is allowed, while "C:/..." is blocked
        let root = URL(fileURLWithPath: "/tmp/macpaper-wave3-root", isDirectory: true)
        let allowed = try DepotManifest.validatedDestinationURL(for: "a:b.mp4", under: root)
        #expect(allowed.lastPathComponent == "a:b.mp4")
        #expect(throws: DepotManifestError.self) {
            _ = try DepotManifest.validatedDestinationURL(for: "C:/Windows/win.ini", under: root)
        }
        #expect(throws: DepotManifestError.self) {
            _ = try DepotManifest.validatedDestinationURL(for: "D:\\secret\\file.txt", under: root)
        }
    }

    @Test func pkgArchiveAcceptsPKGV0023() throws {
        let sceneBytes = Data(#"{"objects":[]}"#.utf8)
        let archiveData = PKGArchive.build(entries: [("scene.json", sceneBytes)], version: "PKGV0023")
        let pkg = try PKGArchive(data: archiveData)
        #expect(pkg.version == "PKGV0023")
        #expect(pkg.data(forPath: "scene.json") == sceneBytes)
    }

    @Test func sceneDocumentEffectsSoundClockAndVirtualSceneJSONFallback() throws {
        let sceneJSON = """
        {
          "general": {
            "orthogonalprojection": { "width": 1920, "height": 1080 },
            "clearcolor": "0.1 0.1 0.2"
          },
          "objects": [
            {
              "id": 1,
              "name": "Animated Hair",
              "origin": "960 540 0",
              "size": "512 512",
              "image": "models/hair.json",
              "effects": [
                { "name": "", "file": "effects/waterwaves/effect.json", "visible": true },
                { "name": "", "file": "effects/spin/effect.json", "visible": true },
                { "name": "", "file": "effects/twirl/effect.json", "visible": true }
              ]
            },
            {
              "id": 2,
              "name": "Clock Layer",
              "origin": "960 700 0",
              "text": {
                "value": "00:00",
                "script": "export function update() { let d = new Date(); return d.getHours() + ':' + d.getMinutes(); }",
                "scriptproperties": {
                  "use24hFormat": true,
                  "showSeconds": true,
                  "delimiter": "-"
                }
              }
            },
            {
              "id": 3,
              "name": "BGM",
              "solid": true,
              "scale": "0 0 0",
              "sound": ["sounds/bgm.mp3"]
            }
          ]
        }
        """

        let pkgData = PKGArchive.build(entries: [
            ("scene.json", Data(sceneJSON.utf8)),
            ("models/hair.json", Data(#"{"material":"materials/hair.json"}"#.utf8)),
            ("materials/hair.json", Data(#"{"passes":[{"textures":["materials/hair.tex"]}]}"#.utf8))
        ], version: "PKGV0023")

        try withTempDir { tempDir in
            try pkgData.write(to: tempDir.appendingPathComponent("scene.pkg"))
            // Pass virtual scene.json that does NOT exist on disk; must fall back to scene.pkg.
            let virtualSceneURL = tempDir.appendingPathComponent("scene.json")
            let doc = try SceneDocument.load(entryURL: virtualSceneURL, directoryURL: tempDir)

            #expect(doc.archive?.version == "PKGV0023")
            #expect(doc.layers.count == 3)

            let hair = doc.layers[0]
            #expect(hair.effects.map(\.kind) == [.waterwaves, .spin, .twirl])

            let clock = doc.layers[1]
            let textDef = try #require(clock.textDefinition)
            #expect(textDef.isClock)
            #expect(textDef.showSeconds)
            #expect(textDef.clockDelimiter == "-")

            #expect(doc.soundTracks.count == 1)
            #expect(doc.soundTracks[0].path == "sounds/bgm.mp3")
        }
    }

    @Test func projectJSONParserEmptyWorkshopIDI18nLabelAndBoolStringValue() throws {
        try withTempDir { tempDir in
            try Data("pkg".utf8).write(to: tempDir.appendingPathComponent("scene.pkg"))
            let json = """
            {
              "title": "Regression Item",
              "type": "scene",
              "file": "scene.json",
              "workshopid": "",
              "general": {
                "properties": {
                  "schemecolor": {
                    "order": 1,
                    "text": "ui_browse_properties_scheme_color",
                    "type": "color",
                    "value": "0.5 0.2 0.8"
                  },
                  "flag": {
                    "order": 2,
                    "text": true,
                    "type": "bool",
                    "value": true
                  }
                }
              }
            }
            """
            let item = try ProjectJSONParser.parseData(Data(json.utf8), in: tempDir)
            #expect(item.workshopID == nil)
            #expect(item.id.hasPrefix("local-"))
            #expect(item.entryFileURL?.lastPathComponent == "scene.pkg")

            let scheme = try #require(item.properties.first(where: { $0.key == "schemecolor" }))
            #expect(scheme.text == "主题色")

            let flag = try #require(item.properties.first(where: { $0.key == "flag" }))
            // Bool should NOT be coerced to string "1" by stringValue()
            #expect(flag.text == "flag")
        }
    }

    @MainActor
    @Test func persistedLibraryStateBackwardCompatibleDecoding() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory
            .appendingPathComponent("MacPaperPersistedStateTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Minimal legacy JSON missing playlists, presets, displayAssignments, performanceSettings
        let legacyState = Data(#"{"favoriteIDs":["workshop-123"]}"#.utf8)
        try legacyState.write(to: tempDir.appendingPathComponent("library_state.json"))

        let store = WallpaperLibraryStore(
            appSupportURL: tempDir,
            steamRootURL: tempDir.appendingPathComponent("NoSteam", isDirectory: true),
            autoScanOnInit: false
        )
        #expect(store.favoriteIDs == ["workshop-123"])
        #expect(store.playlists.isEmpty)
        #expect(store.presets.isEmpty)
        #expect(store.displayAssignments.isEmpty)
        #expect(store.externalFolders.isEmpty)
    }

    @Test func systemTelemetryRepeatedSamplingNormalizedCPU() {
        let telemetry = SystemTelemetry()
        #expect(telemetry.coreCount >= 1)

        var last: TelemetrySnapshot?
        for _ in 0..<5 {
            let snap = telemetry.capture(displayFPS: ["3": 60.0])
            #expect(snap.coreCount >= 1)
            #expect(snap.singleCoreCPUPercent >= 0.0)
            #expect(snap.cpuUsagePercent >= 0.0)
            #expect(snap.cpuUsagePercent <= 100.0)
            #expect(snap.processMemoryMB > 0.0)
            last = snap
        }
        #expect(last?.averageFPS == 60.0)
    }

    @Test func steamDownloadStatusHelpers() {
        #expect(SteamDownloadStatus.queued.isActive)
        #expect(!SteamDownloadStatus.queued.isFailed)
        #expect(SteamDownloadStatus.queued.failureMessage == nil)

        #expect(SteamDownloadStatus.resolving.isActive)
        #expect(SteamDownloadStatus.downloading.isActive)
        #expect(SteamDownloadStatus.validating.isActive)

        #expect(!SteamDownloadStatus.completed.isActive)
        #expect(!SteamDownloadStatus.completed.isFailed)

        #expect(!SteamDownloadStatus.cancelled.isActive)
        #expect(!SteamDownloadStatus.cancelled.isFailed)

        let failed = SteamDownloadStatus.failed("network reset")
        #expect(!failed.isActive)
        #expect(failed.isFailed)
        #expect(failed.failureMessage == "network reset")
    }

    @MainActor
    @Test func desktopWindowLevelStrictlyBelowDesktopIcons() {
        let expected = Int(CGWindowLevelForKey(.desktopIconWindow)) - 1
        #expect(DesktopWindow.desktopLevel.rawValue == expected)
        #expect(DesktopWindow.desktopLevel.rawValue > Int(CGWindowLevelForKey(.desktopWindow)))
        #expect(DesktopWindow.desktopLevel.rawValue < Int(CGWindowLevelForKey(.desktopIconWindow)))

        // Regression test: init(screen:) must call NSWindow's designated 4-arg init
        // instead of the 5-arg convenience init (which crashed with exit 133).
        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let window = DesktopWindow(screen: screen)
            #expect(window.level.rawValue == expected)
            #expect(!window.canBecomeKey)
            #expect(!window.canBecomeMain)
            #expect(window.ignoresMouseEvents)
            window.teardown()
        }
    }

    @MainActor
    @Test func overflowingSquareThumbnailDoesNotInterceptAdjacentButtonHits() {
        final class HitProbeView: NSView {
            let label: String
            init(label: String) {
                self.label = label
                super.init(frame: .zero)
            }
            @available(*, unavailable)
            required init?(coder: NSCoder) { fatalError() }
        }
        struct HitProbeRepresentable: NSViewRepresentable {
            let label: String
            func makeNSView(context: Context) -> HitProbeView { HitProbeView(label: label) }
            func updateNSView(_ nsView: HitProbeView, context: Context) {}
        }

        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 512,
            pixelsHigh: 512,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let squareImage = NSImage(size: NSSize(width: 512, height: 512))
        squareImage.addRepresentation(rep)

        let probe = VStack(spacing: 16) {
            HitProbeRepresentable(label: "Top")
                .frame(width: 120, height: 28)
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .frame(width: 240)
                .overlay {
                    Image(nsImage: squareImage)
                        .resizable()
                        .scaledToFill()
                        .allowsHitTesting(false)
                }
                .clipped()
                .contentShape(Rectangle())
                .allowsHitTesting(false)
            HitProbeRepresentable(label: "Bottom")
                .frame(width: 120, height: 28)
        }
        .frame(width: 260, height: 240)

        let hosting = NSHostingView(rootView: probe)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 260, height: 240),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        hosting.frame = NSRect(x: 0, y: 0, width: 260, height: 240)
        hosting.layoutSubtreeIfNeeded()
        defer { window.close() }

        // Hit directly on top and bottom buttons (16pt above/below the 16:9 box;
        // unclipped 240x240 square image would otherwise extend ~52pt into both!).
        let bottomHit = hosting.hitTest(NSPoint(x: 130, y: 20))
        let topHit = hosting.hitTest(NSPoint(x: 130, y: 220))
        #expect((bottomHit as? HitProbeView)?.label == "Bottom")
        #expect((topHit as? HitProbeView)?.label == "Top")

        // Hit directly inside the 16:9 thumbnail box must NOT hit an NSImageView
        let centerHit = hosting.hitTest(NSPoint(x: 130, y: 120))
        #expect(!(centerHit is NSImageView))
    }
}
