import Foundation
import Testing
@testable import MacPaperCore

@Suite("AppUpdater")
struct AppUpdaterTests {
    @Test func semanticVersionParsingAndComparison() throws {
        let v100 = try #require(AppSemanticVersion("v1.0.0"))
        let plain100 = try #require(AppSemanticVersion("1.0.0"))
        let vUpper = try #require(AppSemanticVersion("V1.0.0+build.42"))
        #expect(v100 == plain100)
        #expect(v100 == vUpper)
        #expect(v100.description == "1.0.0")

        let v101 = try #require(AppSemanticVersion("1.0.1"))
        let v120 = try #require(AppSemanticVersion("1.2.0"))
        let v1100 = try #require(AppSemanticVersion("1.10.0"))
        let v110Beta = try #require(AppSemanticVersion("1.1.0-beta.1"))
        let v110 = try #require(AppSemanticVersion("1.1.0"))

        #expect(v101 > v100)
        #expect(v110Beta < v110)
        #expect(v1100 > v120)

        #expect(AppSemanticVersion("") == nil)
        #expect(AppSemanticVersion("invalid") == nil)
        #expect(AppSemanticVersion("1.2.3.4") == nil)
        #expect(AppSemanticVersion("1..2") == nil)
        #expect(AppSemanticVersion("vabc") == nil)
    }

    @Test func parseReleaseJSONPrefersArm64ZipAndSHA256AndDigest() throws {
        let sampleJSON = """
        {
          "tag_name": "v1.0.1",
          "name": "MacPaper v1.0.1",
          "body": "Bug fixes and updater improvements.",
          "html_url": "https://github.com/YN1753/MacPage/releases/tag/v1.0.1",
          "published_at": "2026-12-20T08:00:00Z",
          "assets": [
            {
              "name": "MacPaper-1.0.1-universal.zip",
              "browser_download_url": "https://github.com/YN1753/MacPage/releases/download/v1.0.1/MacPaper-1.0.1-universal.zip",
              "size": 9999999
            },
            {
              "name": "MacPaper-1.0.1-arm64.zip",
              "browser_download_url": "https://github.com/YN1753/MacPage/releases/download/v1.0.1/MacPaper-1.0.1-arm64.zip",
              "size": 6543210,
              "digest": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
            },
            {
              "name": "MacPaper-1.0.1-arm64.zip.sha256",
              "browser_download_url": "https://github.com/YN1753/MacPage/releases/download/v1.0.1/MacPaper-1.0.1-arm64.zip.sha256",
              "size": 92
            }
          ]
        }
        """

        let info = try AppUpdater.parseReleaseJSON(Data(sampleJSON.utf8))
        #expect(info.tagName == "v1.0.1")
        #expect(info.version == AppSemanticVersion("1.0.1"))
        #expect(info.name == "MacPaper v1.0.1")
        #expect(info.htmlURL.absoluteString == "https://github.com/YN1753/MacPage/releases/tag/v1.0.1")
        #expect(info.publishedAt != nil)

        let zip = try #require(info.zipAsset)
        #expect(zip.name == "MacPaper-1.0.1-arm64.zip")
        #expect(zip.size == 6_543_210)
        #expect(zip.digest == "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")

        let sha = try #require(info.sha256Asset)
        #expect(sha.name == "MacPaper-1.0.1-arm64.zip.sha256")
    }

    @Test func parseSHA256TextMatchesFilenameAndFallback() {
        let multi = """
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa  OtherFile.zip
        bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb  MacPaper-1.0.1-arm64.zip
        """
        #expect(
            AppUpdater.parseSHA256Text(multi, expectedFilename: "MacPaper-1.0.1-arm64.zip")
                == "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        #expect(
            AppUpdater.parseSHA256Text(multi, expectedFilename: "Missing.zip")
                == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        )

        let singleUpper = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC *MacPaper-1.0.0-arm64.zip\n"
        #expect(
            AppUpdater.parseSHA256Text(singleUpper, expectedFilename: "MacPaper-1.0.0-arm64.zip")
                == "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
        )
        #expect(AppUpdater.parseSHA256Text("not-a-hash", expectedFilename: nil) == nil)
    }

    @Test func performanceSettingsBackwardCompatibleAutoCheckForUpdates() throws {
        let legacyJSON = Data(#"{"targetFPS":60,"throttleFPS":15}"#.utf8)
        let decoded = try JSONDecoder().decode(PerformanceSettings.self, from: legacyJSON)
        #expect(decoded.autoCheckForUpdates == true)
        #expect(decoded.targetFPS == 60)
        #expect(decoded.throttleFPS == 15)

        var disabled = decoded
        disabled.autoCheckForUpdates = false
        let roundTripped = try JSONDecoder().decode(
            PerformanceSettings.self,
            from: JSONEncoder().encode(disabled)
        )
        #expect(roundTripped.autoCheckForUpdates == false)
    }
}
