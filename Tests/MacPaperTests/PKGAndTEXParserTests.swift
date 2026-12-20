import Foundation
import Testing
@testable import MacPaperSceneEngine

@Suite("PKGAndTEXParser")
struct PKGAndTEXParserTests {
    @Test func pkgV0018RoundTripAndPathNormalization() throws {
        let sceneJSON = Data(#"{"camera":{"center":"0 0 0"},"objects":[]}"#.utf8)
        let texBytes = Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04])
        let entries: [(path: String, data: Data)] = [
            ("scene.json", sceneJSON),
            ("materials\\layer0.tex", texBytes),
            ("models/background.json", Data(#"{"image":"materials/layer0.tex"}"#.utf8))
        ]

        let archiveData = PKGArchive.build(entries: entries, version: "PKGV0018")
        let archive = try PKGArchive(data: archiveData)

        #expect(archive.version == "PKGV0018")
        #expect(archive.entries.count == 3)
        #expect(archive.listPaths() == [
            "scene.json",
            "materials/layer0.tex",
            "models/background.json"
        ])
        #expect(archive.contains(path: "materials/layer0.tex"))
        #expect(archive.contains(path: "MATERIALS\\LAYER0.TEX"))
        #expect(archive.data(forPath: "scene.json") == sceneJSON)
        #expect(archive.data(forPath: "materials/layer0.tex") == texBytes)
        #expect(archive.data(forPath: "does/not/exist.bin") == nil)
    }

    @Test func lz4CompressDecompressRoundTrip() throws {
        var original = Data()
        for i in 0..<4096 {
            original.append(UInt8((i % 17) * 13))
        }
        let compressed = LZ4Decompressor.compress(original)
        let restored = try LZ4Decompressor.decompress(compressed: compressed, expectedSize: original.count)
        #expect(restored == original)
        #expect(compressed.count < original.count)
    }

    @Test func texV0005RawRGBARoundTrip() throws {
        let width = 8
        let height = 4
        var rgba = Data(capacity: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                rgba.append(UInt8(x * 32))
                rgba.append(UInt8(y * 64))
                rgba.append(180)
                rgba.append(255)
            }
        }

        let encoded = TEXImage.encodeRGBA(width: width, height: height, rgbaData: rgba, compressLZ4: false)
        let tex = try TEXImage(data: encoded)

        #expect(tex.version == "TEXV0005")
        #expect(tex.containerVersion == "TEXB0004")
        #expect(tex.format == .rgba8888)
        #expect(tex.textureWidth == width)
        #expect(tex.textureHeight == height)
        #expect(tex.imageWidth == width)
        #expect(tex.imageHeight == height)
        #expect(tex.payloadKind == .rawPixels)
        #expect(!tex.isVideoMP4)

        let mip = try #require(tex.primaryMipmap)
        #expect(!mip.isLZ4Compressed)
        #expect(mip.data == rgba)
    }

    @Test func texV0005LZ4CompressedRGBARoundTrip() throws {
        let width = 16
        let height = 16
        var rgba = Data(capacity: width * height * 4)
        for i in 0..<(width * height) {
            let v = UInt8((i / 4) % 255)
            rgba.append(contentsOf: [v, 100, 220, 255])
        }

        let encoded = TEXImage.encodeRGBA(width: width, height: height, rgbaData: rgba, compressLZ4: true)
        let tex = try TEXImage(data: encoded)

        #expect(tex.version == "TEXV0005")
        #expect(tex.containerVersion == "TEXB0004")
        #expect(tex.format == .rgba8888)
        #expect(tex.payloadKind == .rawPixels)

        let mip = try #require(tex.primaryMipmap)
        #expect(mip.isLZ4Compressed)
        #expect(mip.decompressedSize == rgba.count)
        #expect(mip.data == rgba)
    }

    @Test func texBC3DXT5HeaderAndEmbeddedPNGAndSpriteSheet() throws {
        // 1. BC3 / DXT5 header parsing (4x4 = 16 bytes block)
        let dxt5Block = Data(repeating: 0xAA, count: 16)
        let dxt5Data = buildSyntheticTEX(
            format: .dxt5,
            width: 4,
            height: 4,
            freeImageFormat: -1,
            isVideoMP4: false,
            payload: dxt5Block,
            spriteSheet: nil
        )
        let dxt5Tex = try TEXImage(data: dxt5Data)
        #expect(dxt5Tex.format == .dxt5)
        #expect(dxt5Tex.format.isBlockCompressed)
        #expect(dxt5Tex.payloadKind == .rawPixels)
        #expect(dxt5Tex.primaryMipmap?.data == dxt5Block)

        // 2. Embedded PNG magic detection (even when freeImageFormat == -1)
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        let pngTEXData = buildSyntheticTEX(
            format: .rgba8888,
            width: 2,
            height: 2,
            freeImageFormat: -1,
            isVideoMP4: false,
            payload: fakePNG,
            spriteSheet: nil
        )
        let pngTex = try TEXImage(data: pngTEXData)
        #expect(pngTex.payloadKind == .png)
        #expect(TEXImage.detectMagicBytes(fakePNG) == .png)

        // 3. TEXS0003 sprite sheet parsing
        let spriteData = buildSyntheticTEX(
            format: .rgba8888,
            width: 64,
            height: 32,
            freeImageFormat: -1,
            isVideoMP4: false,
            payload: fakePNG,
            spriteSheet: (gifWidth: 64, gifHeight: 32, frameCount: 2)
        )
        let spriteTex = try TEXImage(data: spriteData)
        let sheet = try #require(spriteTex.spriteSheet)
        #expect(sheet.version == "TEXS0003")
        #expect(sheet.gifWidth == 64)
        #expect(sheet.gifHeight == 32)
        #expect(sheet.frames.count == 2)
        #expect(sheet.frames[0].imageID == 0)
        #expect(abs(sheet.frames[0].frameTime - 0.1) < 0.0001)
        #expect(abs(sheet.frames[1].x - 32.0) < 0.0001)
        #expect(abs(sheet.frames[1].width - 32.0) < 0.0001)
    }

    private func buildSyntheticTEX(
        format: TEXFormat,
        width: UInt32,
        height: UInt32,
        freeImageFormat: Int32,
        isVideoMP4: Bool,
        payload: Data,
        spriteSheet: (gifWidth: UInt32, gifHeight: UInt32, frameCount: Int)?
    ) -> Data {
        var out = Data()
        func appendASCIIZ(_ s: String) {
            out.append(contentsOf: s.utf8)
            out.append(0)
        }
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }
        func appendF32(_ v: Float) {
            var le = v.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }

        appendASCIIZ("TEXV0005")
        appendASCIIZ("TEXI0001")
        appendU32(format.rawValue)
        appendU32(0)
        appendU32(width)
        appendU32(height)
        appendU32(width)
        appendU32(height)
        appendU32(0)

        appendASCIIZ("TEXB0004")
        appendU32(1)
        appendU32(UInt32(bitPattern: freeImageFormat))
        appendU32(isVideoMP4 ? 1 : 0)

        appendU32(1)
        appendU32(width)
        appendU32(height)
        appendU32(0)
        appendU32(UInt32(payload.count))
        appendU32(UInt32(payload.count))
        out.append(payload)

        if let spriteSheet {
            appendASCIIZ("TEXS0003")
            appendU32(UInt32(spriteSheet.frameCount))
            appendU32(spriteSheet.gifWidth)
            appendU32(spriteSheet.gifHeight)
            for idx in 0..<spriteSheet.frameCount {
                appendU32(0)
                appendF32(0.1)
                appendF32(Float(idx) * 32.0)
                appendF32(0.0)
                appendF32(32.0)
                appendF32(0.0)
                appendF32(0.0)
                appendF32(32.0)
            }
        }
        return out
    }
}
