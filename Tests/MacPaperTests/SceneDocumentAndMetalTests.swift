import Foundation
import Metal
import simd
import Testing
@testable import MacPaperCore
@testable import MacPaperSceneEngine

@Suite("SceneDocumentAndMetal")
struct SceneDocumentAndMetalTests {
    private func withTempDir(_ body: (URL) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperSceneMetalTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(dir)
    }

    @Test func sceneDocumentParsesCameraParallaxEffectsParticlesAndBindings() throws {
        let sceneJSON = """
        {
          "camera": {
            "center": "0 0 0",
            "eye": "0 0 1",
            "up": "0 1 0"
          },
          "general": {
            "orthogonalprojection": { "width": 1920, "height": 1080 },
            "clearcolor": "0.05 0.08 0.15",
            "cameraparallax": true,
            "cameraparallaxamount": 0.65,
            "cameraparallaxdelay": 0.25,
            "cameraparallaxmouseinfluence": 0.8
          },
          "objects": [
            {
              "id": 1,
              "name": "Nebula Backdrop",
              "origin": "960 540 0",
              "size": "1920 1080",
              "scale": "1 1 1",
              "parallaxDepth": "0.25 0.25",
              "alpha": { "user": "bg_opacity", "value": 0.8 },
              "color": { "user": "accent_color", "value": "0.2 0.5 1.0" },
              "visible": { "user": "show_bg", "value": true },
              "effects": [
                { "file": "effects/scroll/effect.json", "visible": true },
                { "file": "effects/pulse/effect.json", "visible": true }
              ],
              "image": "models/backdrop.json"
            },
            {
              "id": 2,
              "name": "Star Particles",
              "origin": "960 540 0",
              "particle": "particles/stars.json"
            }
          ]
        }
        """

        let backdropModel = """
        {
          "material": "materials/backdrop.json",
          "width": 1920,
          "height": 1080
        }
        """
        let backdropMaterial = """
        {
          "passes": [
            {
              "blending": "additive",
              "textures": ["materials/backdrop.tex"]
            }
          ]
        }
        """
        let starsParticle = """
        {
          "maxcount": 128,
          "rate": 24,
          "lifetime": 3.5,
          "size": 12,
          "color": "0.8 0.9 1.0"
        }
        """

        let pkgData = PKGArchive.build(entries: [
            ("scene.json", Data(sceneJSON.utf8)),
            ("models/backdrop.json", Data(backdropModel.utf8)),
            ("materials/backdrop.json", Data(backdropMaterial.utf8)),
            ("particles/stars.json", Data(starsParticle.utf8))
        ])
        let archive = try PKGArchive(data: pkgData)
        let doc = try SceneDocument.parse(data: Data(sceneJSON.utf8), archive: archive)

        #expect(abs(doc.camera.orthoWidth - 1920) < 0.01)
        #expect(abs(doc.camera.orthoHeight - 1080) < 0.01)
        #expect(doc.camera.parallaxEnabled)
        #expect(abs(doc.camera.parallaxAmount.defaultValue - 0.65) < 0.001)
        #expect(abs(doc.camera.parallaxMouseInfluence - 0.8) < 0.001)
        #expect(doc.layers.count == 2)

        let bg = doc.layers[0]
        #expect(bg.name == "Nebula Backdrop")
        #expect(bg.kind == .model)
        #expect(bg.blendMode == .additive)
        #expect(bg.texturePath == "materials/backdrop.tex")
        #expect(bg.alpha.userKey == "bg_opacity")
        #expect(abs(bg.alpha.resolve(using: [:]) - 0.8) < 0.001)
        #expect(abs(bg.alpha.resolve(using: ["bg_opacity": .number(0.35)]) - 0.35) < 0.001)
        #expect(bg.visible.resolve(using: ["show_bg": .bool(false)]) == false)
        let resolvedColor = bg.color.resolve(using: ["accent_color": .color(r: 1.0, g: 0.25, b: 0.5)])
        #expect(abs(resolvedColor.x - 1.0) < 0.001)
        #expect(abs(resolvedColor.y - 0.25) < 0.001)
        #expect(abs(resolvedColor.z - 0.5) < 0.001)
        #expect(bg.effects.count == 2)
        #expect(bg.effects.map(\.kind) == [.scroll, .pulse])

        let particleLayer = doc.layers[1]
        #expect(particleLayer.kind == .particle)
        let pDef = try #require(particleLayer.particleSystem)
        #expect(pDef.maxCount == 128)
        #expect(abs(pDef.rate.defaultValue - 24) < 0.01)
        #expect(abs(pDef.lifetime - 3.5) < 0.01)
    }

    @Test func metalDeviceShaderCompilationBC3AndOffscreenRender() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        // 1. Runtime MSL 3.0 shader compilation with zero errors
        let library = try MetalSceneRenderer.compileShaderLibrary(device: device)
        #expect(library.makeFunction(name: "backgroundVertex") != nil)
        #expect(library.makeFunction(name: "backgroundFragment") != nil)
        #expect(library.makeFunction(name: "layerVertex") != nil)
        #expect(library.makeFunction(name: "layerFragment") != nil)
        #expect(library.makeFunction(name: "particleVertex") != nil)
        #expect(library.makeFunction(name: "particleFragment") != nil)

        // 2. Hardware BC3/DXT5 texture upload if supported by GPU
        if device.supportsBCTextureCompression {
            let cache = TextureCache(device: device)
            defer { cache.teardown() }

            var texData = Data()
            func appendASCIIZ(_ s: String) {
                texData.append(contentsOf: s.utf8)
                texData.append(0)
            }
            func appendU32(_ v: UInt32) {
                var le = v.littleEndian
                withUnsafeBytes(of: &le) { texData.append(contentsOf: $0) }
            }
            appendASCIIZ("TEXV0005")
            appendASCIIZ("TEXI0001")
            appendU32(TEXFormat.dxt5.rawValue)
            appendU32(0)
            appendU32(4)
            appendU32(4)
            appendU32(4)
            appendU32(4)
            appendU32(0)
            appendASCIIZ("TEXB0004")
            appendU32(1)
            appendU32(UInt32(bitPattern: Int32(-1)))
            appendU32(0)
            appendU32(1)
            appendU32(4)
            appendU32(4)
            appendU32(0)
            appendU32(16)
            appendU32(16)
            texData.append(Data(repeating: 0xFF, count: 16))

            let bc3TEX = try TEXImage(data: texData)
            let uploaded = cache.uploadTEXImage(bc3TEX)
            #expect(uploaded != nil)
            #expect(uploaded?.pixelFormat == .bc3_rgba)
        }

        // 3. Offscreen 256x256 Metal render of generated apple-silicon-nebula sample
        try withTempDir { tempDir in
            let sampleItem = try SampleSceneGenerator.generateSampleItem(in: tempDir)
            let renderer = try MetalSceneRenderer(item: sampleItem)
            defer { renderer.teardown() }

            let width = 256
            let height = 256
            let rgba = try #require(renderer.renderOffscreenRGBA(width: width, height: height, advanceSeconds: 0.25))
            #expect(rgba.count == width * height * 4)

            var nonZeroPixels = 0
            var sumR: Double = 0
            var sumG: Double = 0
            var sumB: Double = 0
            let pixelCount = width * height
            rgba.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for i in 0..<pixelCount {
                    let r = bytes[i * 4]
                    let g = bytes[i * 4 + 1]
                    let b = bytes[i * 4 + 2]
                    if r > 0 || g > 0 || b > 0 {
                        nonZeroPixels += 1
                    }
                    sumR += Double(r)
                    sumG += Double(g)
                    sumB += Double(b)
                }
            }
            #expect(nonZeroPixels > pixelCount / 2)
            #expect((sumR + sumG + sumB) / Double(pixelCount * 3) > 1.0)
        }
    }
}
