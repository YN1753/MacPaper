import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd
import Testing
import UniformTypeIdentifiers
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

    @Test func layerUniformsStrideIs304BytesAnd16Aligned() {
        #expect(MemoryLayout<LayerUniforms>.stride == 304)
        #expect(MemoryLayout<LayerUniforms>.stride % 16 == 0)
    }

    @Test func multiPassEffectMaskAndDefaultParallaxAndWEParticleSchema() throws {
        let sceneJSON = """
        {
          "general": {
            "orthogonalprojection": { "width": 1920, "height": 1080 },
            "clearcolor": "0.0 0.0 0.0"
          },
          "objects": [
            {
              "id": 1,
              "name": "YU7 Hero",
              "origin": "960 540 0",
              "size": "1920 1080",
              "image": "models/hero.json",
              "effects": [
                {
                  "name": "Custom Light",
                  "file": "effects/godrays/effect.json",
                  "visible": true,
                  "passes": [
                    {
                      "textures": ["previous"]
                    },
                    {
                      "textures": ["previous", "masks/godrays_mask.tex"],
                      "constantshadervalues": {
                        "g_threshold": 0.72,
                        "g_length": 0.55,
                        "u_intensity": 0.42,
                        "g_center": "0.4 0.6",
                        "g_color": "0.9 0.85 1.0"
                      }
                    }
                  ]
                },
                {
                  "name": "Ambient Halo",
                  "file": "effects/spin/effect.json",
                  "visible": true
                }
              ]
            },
            {
              "id": 2,
              "name": "Dust Sparks",
              "origin": "960 540 0",
              "particle": "particles/we_dust.json"
            }
          ]
        }
        """

        let particleJSON = """
        {
          "maxcount": 64,
          "material": "materials/dust.json",
          "emitter": [
            { "name": "sphererandom", "rate": 18, "distancemax": "800 400 0", "origin": "100 200 0" }
          ],
          "initializer": [
            { "name": "lifetimerandom", "min": 2.0, "max": 4.0 },
            { "name": "sizerandom", "min": 8.0, "max": 16.0 },
            { "name": "colorrandom", "min": "128 204 255", "max": "128 204 255" }
          ],
          "operator": [
            { "name": "movement", "drag": 0.08, "gravity": "0 -12 0" },
            { "name": "turbulence", "scale": 25.0, "speed": 1.2 }
          ]
        }
        """

        let archive = try PKGArchive(data: PKGArchive.build(entries: [
            ("scene.json", Data(sceneJSON.utf8)),
            ("models/hero.json", Data(#"{"material":"materials/hero.json"}"#.utf8)),
            ("materials/hero.json", Data(#"{"passes":[{"blending":"normal","textures":["materials/hero.tex"]}]}"#.utf8)),
            ("particles/we_dust.json", Data(particleJSON.utf8)),
            ("materials/dust.json", Data(#"{"passes":[{"blending":"additive","textures":["materials/dust.tex"]}]}"#.utf8))
        ], version: "PKGV0023"))

        let doc = try SceneDocument.parse(data: Data(sceneJSON.utf8), archive: archive)
        // cameraparallax omitted -> defaults to false
        #expect(!doc.camera.parallaxEnabled)

        let hero = doc.layers[0]
        #expect(hero.effects.count == 2)
        let godrays = hero.effects[0]
        #expect(godrays.kind == .godrays)
        #expect(godrays.maskTexturePath == "masks/godrays_mask.tex")
        #expect(abs(godrays.threshold - 0.72) < 0.001)
        #expect(abs(godrays.rayLength - 0.55) < 0.001)
        #expect(abs(godrays.strength.defaultValue - 0.42) < 0.001)
        #expect(abs(godrays.origin.x - 0.4) < 0.001)
        #expect(abs(godrays.origin.y - 0.6) < 0.001)
        #expect(abs(godrays.color.defaultValue.x - 0.9) < 0.001)
        #expect(abs(godrays.speed.defaultValue) < 0.0001)

        // spin defaults to speed 0.0 when omitted
        let spin = hero.effects[1]
        #expect(spin.kind == .spin)
        #expect(abs(spin.speed.defaultValue) < 0.0001)

        // Real WE particles/*.json schema
        let dust = try #require(doc.layers[1].particleSystem)
        #expect(dust.maxCount == 64)
        #expect(abs(dust.rate.defaultValue - 18) < 0.01)
        #expect(abs(dust.lifetime - 3.0) < 0.5)
        #expect(abs(dust.size - 12.0) < 0.5)
        #expect(dust.texturePath == "materials/dust.tex")
        #expect(dust.additive)
        #expect(abs(dust.color.defaultValue.x - (128.0 / 255.0)) < 0.02)
        #expect(abs(dust.color.defaultValue.z - 1.0) < 0.02)
    }

    @Test func godraysImageLayerNoStarburstAndShakeKeepsQuadAligned() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        // Create a dark 64x64 RGBA texture (RGB = 10,12,15, A = 255)
        let texW = 64
        let texH = 64
        var darkRGBA = Data(capacity: texW * texH * 4)
        for _ in 0..<(texW * texH) {
            darkRGBA.append(contentsOf: [10, 12, 15, 255])
        }
        let darkTEX = TEXImage.encodeRGBA(width: texW, height: texH, rgbaData: darkRGBA, compressLZ4: false)

        // 1. Godrays on dark image layer must NOT render a white starburst at (0.5, 0.85)
        let godraysScene = """
        {
          "general": {
            "orthogonalprojection": { "width": 256, "height": 256 },
            "clearcolor": "0.0 0.0 0.0"
          },
          "objects": [
            {
              "id": 1,
              "name": "Dark Image With Godrays",
              "origin": "128 128 0",
              "size": "256 256",
              "image": "models/dark.json",
              "effects": [
                {
                  "file": "effects/godrays/effect.json",
                  "visible": true,
                  "passes": [
                    { "textures": ["previous"] },
                    { "textures": ["previous", "masks/full.tex"], "constantshadervalues": { "u_intensity": 1.0, "g_threshold": 0.65 } }
                  ]
                }
              ]
            }
          ]
        }
        """
        let whiteMaskRGBA = Data(repeating: 255, count: 16 * 16 * 4)
        let maskTEX = TEXImage.encodeRGBA(width: 16, height: 16, rgbaData: whiteMaskRGBA, compressLZ4: false)

        let godraysPkg = try PKGArchive(data: PKGArchive.build(entries: [
            ("scene.json", Data(godraysScene.utf8)),
            ("models/dark.json", Data(#"{"material":"materials/dark.json","width":256,"height":256}"#.utf8)),
            ("materials/dark.json", Data(#"{"passes":[{"blending":"normal","textures":["materials/dark.tex"]}]}"#.utf8)),
            ("materials/dark.tex", darkTEX),
            ("masks/full.tex", maskTEX)
        ], version: "PKGV0023"))
        let godraysDoc = try SceneDocument.parse(data: Data(godraysScene.utf8), archive: godraysPkg)
        let godraysRenderer = try MetalSceneRenderer(device: device, document: godraysDoc)
        defer { godraysRenderer.teardown() }

        let godraysFrame = try #require(godraysRenderer.renderOffscreenRGBA(width: 256, height: 256, advanceSeconds: 1.0))
        // Sample a 20x20 patch around (0.5, 0.85) (check both Y-up and Y-down centers just in case)
        for centerY in [Int(0.85 * 255.0), Int(0.15 * 255.0)] {
            var maxChannel: UInt8 = 0
            godraysFrame.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                for y in max(0, centerY - 10)...min(255, centerY + 10) {
                    for x in 118...138 {
                        let idx = (y * 256 + x) * 4
                        maxChannel = max(maxChannel, bytes[idx], bytes[idx + 1], bytes[idx + 2])
                    }
                }
            }
            #expect(maxChannel < 60, "Expected dark pixels around (0.5, 0.85) with no starburst, got max channel \(maxChannel)")
        }

        // 2. Shake on an image layer without camerashake must NOT shift the entire quad off-center
        var redRGBA = Data(capacity: 16 * 16 * 4)
        for _ in 0..<(16 * 16) {
            redRGBA.append(contentsOf: [220, 40, 60, 255])
        }
        let redTEX = TEXImage.encodeRGBA(width: 16, height: 16, rgbaData: redRGBA, compressLZ4: false)
        let shakeScene = """
        {
          "general": {
            "orthogonalprojection": { "width": 256, "height": 256 },
            "clearcolor": "0.0 0.0 0.0"
          },
          "objects": [
            {
              "id": 1,
              "name": "Full Quad With Shake",
              "origin": "128 128 0",
              "size": "256 256",
              "image": "models/red.json",
              "effects": [
                { "file": "effects/shake/effect.json", "visible": true, "strength": 1.0, "speed": 5.0 }
              ]
            }
          ]
        }
        """
        let shakePkg = try PKGArchive(data: PKGArchive.build(entries: [
            ("scene.json", Data(shakeScene.utf8)),
            ("models/red.json", Data(#"{"material":"materials/red.json","width":256,"height":256}"#.utf8)),
            ("materials/red.json", Data(#"{"passes":[{"blending":"normal","textures":["materials/red.tex"]}]}"#.utf8)),
            ("materials/red.tex", redTEX)
        ], version: "PKGV0023"))
        let shakeDoc = try SceneDocument.parse(data: Data(shakeScene.utf8), archive: shakePkg)
        let shakeRenderer = try MetalSceneRenderer(device: device, document: shakeDoc)
        defer { shakeRenderer.teardown() }

        let shakeFrame = try #require(shakeRenderer.renderOffscreenRGBA(width: 256, height: 256, advanceSeconds: 0.37))
        // All 4 edge pixels must remain filled (not shifted off-screen into black clear color)
        shakeFrame.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for (x, y) in [(1, 128), (254, 128), (128, 1), (128, 254)] {
                let idx = (y * 256 + x) * 4
                #expect(bytes[idx] > 150, "Edge pixel (\(x),\(y)) lost quad coverage: R=\(bytes[idx])")
            }
        }
    }

    @Test func solidTrueImageLayerResolvesModelTextureAndRendersNonWhite() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        var sunsetRGBA = Data(capacity: 16 * 16 * 4)
        for _ in 0..<(16 * 16) {
            sunsetRGBA.append(contentsOf: [220, 90, 50, 255])
        }
        let sunsetTEX = TEXImage.encodeRGBA(width: 16, height: 16, rgbaData: sunsetRGBA, compressLZ4: false)

        let sceneJSON = """
        {
          "general": {
            "orthogonalprojection": { "width": 256, "height": 256 },
            "clearcolor": "0.0 0.0 0.0"
          },
          "objects": [
            {
              "id": 1,
              "name": "Opaque Sunset Background",
              "origin": "128 128 0",
              "size": "256 256",
              "solid": true,
              "image": "models/bg.json"
            }
          ]
        }
        """
        let modelJSON = """
        {
          "solid": true,
          "material": "materials/bg.json",
          "width": 256,
          "height": 256
        }
        """
        let matJSON = """
        {
          "passes": [
            { "blending": "normal", "textures": ["materials/bg.tex"] }
          ]
        }
        """
        let pkg = try PKGArchive(data: PKGArchive.build(entries: [
            ("scene.json", Data(sceneJSON.utf8)),
            ("models/bg.json", Data(modelJSON.utf8)),
            ("materials/bg.json", Data(matJSON.utf8)),
            ("materials/bg.tex", sunsetTEX)
        ], version: "PKGV0023"))

        let doc = try SceneDocument.parse(data: Data(sceneJSON.utf8), archive: pkg)
        let layer = doc.layers[0]
        #expect(layer.kind != .solid)
        #expect(layer.texturePath == "materials/bg.tex")

        let renderer = try MetalSceneRenderer(device: device, document: doc)
        defer { renderer.teardown() }
        let frame = try #require(renderer.renderOffscreenRGBA(width: 64, height: 64, advanceSeconds: 0.016))
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        let count = 64 * 64
        frame.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                sumR += Double(b[i * 4])
                sumG += Double(b[i * 4 + 1])
                sumB += Double(b[i * 4 + 2])
            }
        }
        let avgR = sumR / Double(count)
        let avgG = sumG / Double(count)
        let avgB = sumB / Double(count)
        #expect(avgR > 180 && avgR < 245)
        #expect(avgG > 60 && avgG < 130)
        #expect(avgB > 25 && avgB < 90)
        #expect(avgR > avgB + 80)
    }

    @Test func embeddedPNGTexUsesActualTextureDimensionsForUVScale() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        // Create a real 64x64 PNG using CoreGraphics + ImageIO
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 64,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 64 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.85, green: 0.35, blue: 0.2, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cgImage = try #require(ctx.makeImage())
        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        let payload = pngData as Data

        // Build TEXB0003 with inflated header textureWidth=4096, textureHeight=2048, imageWidth=64, imageHeight=64, fif=13 (PNG)
        var texBytes = Data()
        func appendASCIIZ(_ s: String) { texBytes.append(contentsOf: s.utf8); texBytes.append(0) }
        func appendU32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { texBytes.append(contentsOf: $0) } }
        appendASCIIZ("TEXV0005")
        appendASCIIZ("TEXI0001")
        appendU32(TEXFormat.rgba8888.rawValue)
        appendU32(0) // flags
        appendU32(4096) // header textureWidth
        appendU32(2048) // header textureHeight
        appendU32(64)   // imageWidth
        appendU32(64)   // imageHeight
        appendU32(0)    // checksum
        appendASCIIZ("TEXB0003")
        appendU32(1)    // imageCount
        appendU32(13)   // FreeImage PNG
        appendU32(1)    // mipmapCount
        appendU32(64)
        appendU32(64)
        appendU32(0)    // isLZ4
        appendU32(UInt32(payload.count))
        appendU32(UInt32(payload.count))
        texBytes.append(payload)

        let pkg = try PKGArchive(data: PKGArchive.build(entries: [("materials/test_png.tex", texBytes)], version: "PKGV0023"))
        let doc = try SceneDocument.parse(data: Data(#"{"objects":[]}"#.utf8), archive: pkg)
        let cache = TextureCache(device: device)
        defer { cache.teardown() }

        let info = try #require(cache.textureInfo(forPath: "materials/test_png.tex", in: doc))
        #expect(info.textureWidth == 64)
        #expect(info.textureHeight == 64)
        #expect(abs(info.uvScale.x - 1.0) < 0.001)
        #expect(abs(info.uvScale.y - 1.0) < 0.001)
    }

    @Test func liveSouredAppleClouds1948961570RendersNonWhiteIfPresent() throws {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacPaper/Workshop/431960/1948961570", isDirectory: true)
        guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("scene.pkg").path) else {
            return
        }
        let item = try ProjectJSONParser.parseDirectory(dir, source: .steamLocal)
        let doc = try SceneDocument.load(from: item)
        #expect(!doc.layers.isEmpty)
        let bg = doc.layers[0]
        #expect(bg.kind != .solid)
        #expect(bg.texturePath != nil)

        let renderer = try MetalSceneRenderer(item: item)
        defer { renderer.teardown() }
        let frame = try #require(renderer.renderOffscreenRGBA(width: 256, height: 144, advanceSeconds: 0.25))
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        let count = 256 * 144
        frame.withUnsafeBytes { raw in
            let b = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                sumR += Double(b[i * 4])
                sumG += Double(b[i * 4 + 1])
                sumB += Double(b[i * 4 + 2])
            }
        }
        let avgR = sumR / Double(count)
        let avgG = sumG / Double(count)
        let avgB = sumB / Double(count)
        let overall = (avgR + avgG + avgB) / 3.0
        print(String(format: "[LIVE 1948961570] layers=%d bg.kind=%@ bg.tex=%@ avgRGB=(%.1f, %.1f, %.1f)", doc.layers.count, "\(bg.kind)", bg.texturePath ?? "nil", avgR, avgG, avgB))
        #expect(overall < 230.0)
        #expect(overall > 10.0)
    }

    @Test func waterflowParsesSeparatelyFromWaterwavesAndAnimates() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let sceneJSON = """
        {
          "general": {
            "orthogonalprojection": { "width": 256, "height": 256 },
            "clearcolor": "0.0 0.0 0.0"
          },
          "objects": [
            {
              "id": 1,
              "name": "Flowing Clouds",
              "origin": "128 128 0",
              "size": "256 256",
              "image": "models/clouds.json",
              "effects": [
                {
                  "file": "effects/waterflow/effect.json",
                  "visible": true,
                  "passes": [
                    {
                      "textures": ["previous", "masks/flow.tex", "effects/waterflowphase.tex"],
                      "constantshadervalues": {
                        "phasescale": 1.25,
                        "speed": 0.45,
                        "strength": 0.35
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
        """

        // Striped texture so flow advection creates measurable pixel change between t=0 and t=1.2
        var stripeRGBA = Data(capacity: 32 * 32 * 4)
        for y in 0..<32 {
            for x in 0..<32 {
                let v: UInt8 = ((x + y) / 4) % 2 == 0 ? 220 : 30
                stripeRGBA.append(contentsOf: [v, 80, 200, 255])
            }
        }
        let cloudsTEX = TEXImage.encodeRGBA(width: 32, height: 32, rgbaData: stripeRGBA, compressLZ4: false)

        // Flow map pointing diagonally (R=230, G=180)
        var flowRGBA = Data(capacity: 16 * 16 * 4)
        for _ in 0..<(16 * 16) {
            flowRGBA.append(contentsOf: [230, 180, 255, 255])
        }
        let flowTEX = TEXImage.encodeRGBA(width: 16, height: 16, rgbaData: flowRGBA, compressLZ4: false)

        var phaseRGBA = Data(capacity: 16 * 16 * 4)
        for i in 0..<(16 * 16) {
            let p = UInt8((i * 19) & 0xFF)
            phaseRGBA.append(contentsOf: [p, p, p, 255])
        }
        let phaseTEX = TEXImage.encodeRGBA(width: 16, height: 16, rgbaData: phaseRGBA, compressLZ4: false)

        let pkg = try PKGArchive(data: PKGArchive.build(entries: [
            ("scene.json", Data(sceneJSON.utf8)),
            ("models/clouds.json", Data(#"{"material":"materials/clouds.json","width":256,"height":256}"#.utf8)),
            ("materials/clouds.json", Data(#"{"passes":[{"blending":"normal","textures":["materials/clouds.tex"]}]}"#.utf8)),
            ("materials/clouds.tex", cloudsTEX),
            ("masks/flow.tex", flowTEX),
            ("effects/waterflowphase.tex", phaseTEX)
        ], version: "PKGV0023"))

        let doc = try SceneDocument.parse(data: Data(sceneJSON.utf8), archive: pkg)
        let wf = try #require(doc.layers.first?.effects.first)
        #expect(wf.kind == .waterflow)
        #expect(wf.maskTexturePath == "masks/flow.tex")
        #expect(wf.phaseTexturePath == "effects/waterflowphase.tex")
        #expect(abs(wf.phaseScale - 1.25) < 0.001)
        #expect(abs(wf.speed.defaultValue - 0.45) < 0.001)

        let renderer = try MetalSceneRenderer(device: device, document: doc)
        defer { renderer.teardown() }
        let frame0 = try #require(renderer.renderOffscreenRGBA(width: 128, height: 128, advanceSeconds: 0.0))
        let frame1 = try #require(renderer.renderOffscreenRGBA(width: 128, height: 128, advanceSeconds: 1.2))
        let diff = meanAbsRGBDiff(frame0, frame1)
        #expect(diff > 0.5, "Expected measurable waterflow animation diff, got \(diff)")
    }

    @Test func foliageswayParsesRealWEConstantNames() throws {
        let sceneJSON = """
        {
          "objects": [
            {
              "id": 1,
              "name": "Bamboo Leaves",
              "origin": "960 540 0",
              "size": "1920 1080",
              "image": "models/leaves.json",
              "effects": [
                {
                  "file": "effects/foliagesway/effect.json",
                  "visible": true,
                  "passes": [
                    {
                      "textures": ["previous", "masks/sway.tex"],
                      "constantshadervalues": {
                        "speeduv": 2.3,
                        "power": 1.4,
                        "ratio": 0.3,
                        "phase": 0.5,
                        "scrolldirection": 0.75,
                        "strength": 0.26
                      }
                    }
                  ]
                }
              ]
            }
          ]
        }
        """
        let pkg = try PKGArchive(data: PKGArchive.build(entries: [
            ("scene.json", Data(sceneJSON.utf8)),
            ("models/leaves.json", Data(#"{"material":"materials/leaves.json"}"#.utf8)),
            ("materials/leaves.json", Data(#"{"passes":[{"textures":["materials/leaves.tex"]}]}"#.utf8))
        ], version: "PKGV0021"))
        let doc = try SceneDocument.parse(data: Data(sceneJSON.utf8), archive: pkg)
        let foliage = try #require(doc.layers.first?.effects.first)
        #expect(foliage.kind == .foliage)
        #expect(abs(foliage.speed.defaultValue - 2.3) < 0.001)
        #expect(abs(foliage.power - 1.4) < 0.001)
        #expect(abs(foliage.ratio - 0.3) < 0.001)
        #expect(abs(foliage.phase - 0.5) < 0.001)
        #expect(abs(foliage.scrollDirection - 0.75) < 0.001)
    }

    @Test func embeddedPNGAndMultiMipTexGenerateMipmapsAndPremulFlags() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())

        // 1. Embedded PNG -> mipmapLevelCount > 1 & isPremultiplied == true
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 64,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 64 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 0.4, green: 0.7, blue: 0.9, alpha: 0.8)
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cgImage = try #require(ctx.makeImage())
        let pngData = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        let pngPayload = pngData as Data

        func buildTEX(width: UInt32, height: UInt32, container: String, fif: Int32, mips: [(w: UInt32, h: UInt32, data: Data)]) -> Data {
            var out = Data()
            func asciiZ(_ s: String) { out.append(contentsOf: s.utf8); out.append(0) }
            func u32(_ v: UInt32) { var le = v.littleEndian; withUnsafeBytes(of: &le) { out.append(contentsOf: $0) } }
            asciiZ("TEXV0005")
            asciiZ("TEXI0001")
            u32(TEXFormat.rgba8888.rawValue)
            u32(0)
            u32(width); u32(height)
            u32(width); u32(height)
            u32(0)
            asciiZ(container)
            u32(1)
            u32(UInt32(bitPattern: fif))
            if container == "TEXB0004" { u32(0) }
            u32(UInt32(mips.count))
            for m in mips {
                u32(m.w); u32(m.h)
                u32(0) // uncompressed
                u32(UInt32(m.data.count))
                u32(UInt32(m.data.count))
                out.append(m.data)
            }
            return out
        }

        let pngTEX = buildTEX(width: 64, height: 64, container: "TEXB0003", fif: 13, mips: [(64, 64, pngPayload)])
        let multiMipTEX = buildTEX(width: 8, height: 8, container: "TEXB0004", fif: -1, mips: [
            (8, 8, Data(repeating: 180, count: 8 * 8 * 4)),
            (4, 4, Data(repeating: 160, count: 4 * 4 * 4)),
            (2, 2, Data(repeating: 140, count: 2 * 2 * 4))
        ])

        let pkg = try PKGArchive(data: PKGArchive.build(entries: [
            ("materials/png.tex", pngTEX),
            ("materials/raw_mips.tex", multiMipTEX)
        ], version: "PKGV0023"))
        let doc = try SceneDocument.parse(data: Data(#"{"objects":[]}"#.utf8), archive: pkg)
        let cache = TextureCache(device: device)
        defer { cache.teardown() }

        let pngInfo = try #require(cache.textureInfo(forPath: "materials/png.tex", in: doc))
        #expect(pngInfo.texture.mipmapLevelCount > 1)
        #expect(pngInfo.isPremultiplied)

        let rawInfo = try #require(cache.textureInfo(forPath: "materials/raw_mips.tex", in: doc))
        #expect(rawInfo.texture.mipmapLevelCount == 3)
        #expect(!rawInfo.isPremultiplied)
    }

    @Test func proceduralParticleTexturesAreDistinct() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let cache = TextureCache(device: device)
        defer { cache.teardown() }

        let halo = try #require(cache.proceduralParticleTexture(for: "particle/halo"))
        let flare = try #require(cache.proceduralParticleTexture(for: "particle/light/flare_1"))
        let drop = try #require(cache.proceduralParticleTexture(for: "particle/drop"))

        #expect(halo !== flare)
        #expect(flare !== drop)
        #expect(halo !== drop)
        #expect(halo.width > 0 && flare.width > 0 && drop.width > 0)
    }

    @Test func offscreenRenderDoesNotClobberState() throws {
        _ = try #require(MTLCreateSystemDefaultDevice())
        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacPaperOffscreen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let sampleItem = try SampleSceneGenerator.generateSampleItem(in: cacheDir)
        let renderer = try MetalSceneRenderer(item: sampleItem)
        defer { renderer.teardown() }

        for i in 0..<4 {
            let rgba = try #require(renderer.renderOffscreenRGBA(width: 128, height: 128, advanceSeconds: Float(i) * 0.1))
            #expect(rgba.count == 128 * 128 * 4)
            let hasNonZero = rgba.contains(where: { $0 > 0 })
            #expect(hasNonZero)
        }
    }

    @Test func liveAllThreeWorkshopScenesRenderAndAnimateIfPresent() throws {
        let workshopRoot = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MacPaper/Workshop/431960", isDirectory: true)
        for wid in ["1948961570", "3281243088", "3387894615"] {
            let dir = workshopRoot.appendingPathComponent(wid, isDirectory: true)
            guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("scene.pkg").path) else {
                continue
            }
            let item = try ProjectJSONParser.parseDirectory(dir, source: .steamLocal)
            let renderer = try MetalSceneRenderer(item: item)
            defer { renderer.teardown() }

            let f0 = try #require(renderer.renderOffscreenRGBA(width: 256, height: 144, advanceSeconds: 0.0))
            let f1 = try #require(renderer.renderOffscreenRGBA(width: 256, height: 144, advanceSeconds: 1.0))
            let (avgR, avgG, avgB) = averageRGB(f1)
            let overall = (avgR + avgG + avgB) / 3.0
            let motionDiff = meanAbsRGBDiff(f0, f1)
            print(String(format: "[LIVE SCENE %@] avgRGB=(%.1f, %.1f, %.1f) motionDiff=%.4f", wid, avgR, avgG, avgB, motionDiff))
            #expect(overall > 10.0 && overall < 235.0, "Scene \(wid) avgRGB out of expected range: \(overall)")
            #expect(motionDiff > 0.0, "Scene \(wid) produced zero motion between t=0 and t=1.0")
        }
    }

    private func averageRGB(_ rgba: Data) -> (Double, Double, Double) {
        let count = max(1, rgba.count / 4)
        var r = 0.0, g = 0.0, b = 0.0
        rgba.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<count {
                r += Double(p[i * 4])
                g += Double(p[i * 4 + 1])
                b += Double(p[i * 4 + 2])
            }
        }
        return (r / Double(count), g / Double(count), b / Double(count))
    }

    private func meanAbsRGBDiff(_ a: Data, _ b: Data) -> Double {
        let count = min(a.count, b.count) / 4
        guard count > 0 else { return 0 }
        var total = 0.0
        a.withUnsafeBytes { rawA in
            b.withUnsafeBytes { rawB in
                let pa = rawA.bindMemory(to: UInt8.self)
                let pb = rawB.bindMemory(to: UInt8.self)
                for i in 0..<count {
                    total += abs(Double(pa[i * 4]) - Double(pb[i * 4]))
                    total += abs(Double(pa[i * 4 + 1]) - Double(pb[i * 4 + 1]))
                    total += abs(Double(pa[i * 4 + 2]) - Double(pb[i * 4 + 2]))
                }
            }
        }
        return total / Double(count * 3)
    }
}
