import Foundation
import AppKit
import CoreGraphics
import ImageIO
import MacPaperCore

/// Generates the built-in `apple-silicon-nebula` real Metal scene wallpaper pack:
/// - `scene.pkg` built via `PKGArchive.build(entries:)`
/// - LZ4-compressed `.tex` textures via `TEXImage.encodeRGBA(...)`
/// - Multi-layer parallax, scroll/pulse/waterwaves/tint/godrays effects, particles, live clock & user properties
/// - `preview.png` and `project.json`
public enum SampleSceneGenerator {
    public static let sampleFolderName = "apple-silicon-nebula"

    /// Generates the `apple-silicon-nebula` folder under `parentDirectory` and returns its URL.
    @discardableResult
    public static func generate(in parentDirectory: URL) throws -> URL {
        let fm = FileManager.default
        let packDir = parentDirectory.appendingPathComponent(sampleFolderName, isDirectory: true)
        try fm.createDirectory(at: packDir, withIntermediateDirectories: true)

        // 1. Generate procedural RGBA layers and encode as LZ4-compressed `.tex` assets
        let nebulaBG = renderNebulaBackdropRGBA(width: 512, height: 288)
        let nebulaTEX = TEXImage.encodeRGBA(width: 512, height: 288, rgbaData: nebulaBG, compressLZ4: true)

        let auroraWave = renderAuroraRibbonRGBA(width: 512, height: 256, primaryHue: (0.14, 0.90, 0.78), secondaryHue: (0.36, 0.52, 1.0))
        let auroraTEX = TEXImage.encodeRGBA(width: 512, height: 256, rgbaData: auroraWave, compressLZ4: true)

        let violetWave = renderAuroraRibbonRGBA(width: 512, height: 256, primaryHue: (0.64, 0.28, 0.98), secondaryHue: (0.95, 0.36, 0.74))
        let violetTEX = TEXImage.encodeRGBA(width: 512, height: 256, rgbaData: violetWave, compressLZ4: true)

        let vignetteRGBA = renderAtmosphericVignetteRGBA(width: 256, height: 256)
        let vignetteTEX = TEXImage.encodeRGBA(width: 256, height: 256, rgbaData: vignetteRGBA, compressLZ4: true)

        let orbRGBA = renderSoftOrbRGBA(size: 64)
        let orbTEX = TEXImage.encodeRGBA(width: 64, height: 64, rgbaData: orbRGBA, compressLZ4: true)

        // 2. Build scene.json referencing the .tex textures + effects + particles + live clock
        let sceneJSON = buildSceneJSON()
        let sceneData = try JSONSerialization.data(withJSONObject: sceneJSON, options: [.prettyPrinted, .sortedKeys])

        // 3. Pack everything into scene.pkg via PKGArchive.build
        let pkgData = PKGArchive.build(entries: [
            (path: "scene.json", data: sceneData),
            (path: "materials/nebula_bg.tex", data: nebulaTEX),
            (path: "materials/aurora_cyan.tex", data: auroraTEX),
            (path: "materials/aurora_violet.tex", data: violetTEX),
            (path: "materials/vignette.tex", data: vignetteTEX),
            (path: "materials/orb_particle.tex", data: orbTEX)
        ], version: "PKGV0018")
        try pkgData.write(to: packDir.appendingPathComponent("scene.pkg"), options: .atomic)

        // 4. Write preview.png (1280x720)
        if let previewPNG = renderPreviewPNG(width: 1280, height: 720) {
            try previewPNG.write(to: packDir.appendingPathComponent("preview.png"), options: .atomic)
        }

        // 5. Write project.json
        let projectJSON = buildProjectJSON()
        let projectData = try JSONSerialization.data(withJSONObject: projectJSON, options: [.prettyPrinted, .sortedKeys])
        try projectData.write(to: packDir.appendingPathComponent("project.json"), options: .atomic)

        return packDir
    }

    public static func generateSampleItem(in parentDirectory: URL) throws -> WallpaperItem {
        let dir = try generate(in: parentDirectory)
        return try ProjectJSONParser.parseDirectory(dir, source: .sample, computeDirectorySize: true)
    }

    // MARK: - Scene & Project JSON

    private static func buildSceneJSON() -> [String: Any] {
        [
            "camera": [
                "center": "960 540 0",
                "eye": "960 540 1",
                "up": "0 1 0"
            ],
            "general": [
                "ambientcolor": "1 1 1",
                "bloom": true,
                "bloomstrength": 0.45,
                "cameraparallax": true,
                "cameraparallaxamount": [
                    "user": "parallax_strength",
                    "value": 0.55
                ],
                "cameraparallaxdelay": 0.14,
                "cameraparallaxmouseinfluence": 1.0,
                "clearcolor": "0.02 0.03 0.08",
                "orthogonalprojection": [
                    "height": 1080,
                    "width": 1920
                ]
            ],
            "objects": [
                [
                    "id": "nebula-backdrop",
                    "name": "Deep Nebula Backdrop",
                    "origin": "960 540 0",
                    "scale": "1.12 1.12 1",
                    "size": "1920 1080",
                    "parallaxDepth": "0.18 0.12",
                    "blendmode": "normal",
                    "texture": "materials/nebula_bg.tex",
                    "effects": [
                        [
                            "type": "tint",
                            "color": [
                                "user": "nebula_tint",
                                "value": "0.38 0.72 1.0"
                            ],
                            "strength": 0.28
                        ],
                        [
                            "type": "shake",
                            "speed": [
                                "user": "motion_speed",
                                "value": 1.0
                            ],
                            "strength": 0.18,
                            "frequency": 0.3
                        ]
                    ]
                ],
                [
                    "id": "aurora-ribbon-cyan",
                    "name": "Aurora Ribbon Cyan",
                    "origin": "960 600 0",
                    "scale": "1.22 1.0 1",
                    "size": "1920 820",
                    "parallaxDepth": "0.42 0.26",
                    "blendmode": "additive",
                    "alpha": 0.78,
                    "texture": "materials/aurora_cyan.tex",
                    "effects": [
                        [
                            "type": "scroll",
                            "speed": [
                                "user": "motion_speed",
                                "value": 1.0
                            ],
                            "speedx": 0.022,
                            "speedy": 0.0
                        ],
                        [
                            "type": "waterwaves",
                            "speed": [
                                "user": "motion_speed",
                                "value": 1.0
                            ],
                            "scale": 0.85,
                            "strength": 0.9
                        ],
                        [
                            "type": "pulse",
                            "speed": 0.55,
                            "minalpha": 0.62,
                            "maxalpha": 1.0
                        ],
                        [
                            "type": "tint",
                            "color": [
                                "user": "nebula_tint",
                                "value": "0.38 0.72 1.0"
                            ],
                            "strength": 0.38
                        ]
                    ]
                ],
                [
                    "id": "aurora-ribbon-violet",
                    "name": "Aurora Ribbon Violet",
                    "origin": "960 440 0",
                    "scale": "1.24 1.0 1",
                    "size": "1920 760",
                    "parallaxDepth": "0.62 0.38",
                    "blendmode": "screen",
                    "alpha": 0.62,
                    "texture": "materials/aurora_violet.tex",
                    "effects": [
                        [
                            "type": "scroll",
                            "speed": [
                                "user": "motion_speed",
                                "value": 1.0
                            ],
                            "speedx": -0.017,
                            "speedy": 0.0
                        ],
                        [
                            "type": "waterwaves",
                            "speed": 0.8,
                            "scale": 1.1,
                            "strength": 1.15
                        ],
                        [
                            "type": "foliage",
                            "speed": 0.65,
                            "strength": 0.35,
                            "frequency": 1.2
                        ]
                    ]
                ],
                [
                    "id": "godrays-crown",
                    "name": "Volumetric Light Shafts",
                    "origin": "960 540 0",
                    "scale": "1.0 1.0 1",
                    "size": "1920 1080",
                    "parallaxDepth": "0.28 0.2",
                    "blendmode": "additive",
                    "alpha": 0.32,
                    "solid": true,
                    "color": "0.0 0.0 0.0",
                    "effects": [
                        [
                            "type": "godrays",
                            "color": [
                                "user": "nebula_tint",
                                "value": "0.42 0.78 1.0"
                            ],
                            "speed": [
                                "user": "motion_speed",
                                "value": 0.6
                            ],
                            "strength": 0.42,
                            "origin": "0.5 0.12"
                        ]
                    ]
                ],
                [
                    "id": "stardust-particles",
                    "name": "Stardust Field",
                    "origin": "960 540 0",
                    "parallaxDepth": "0.85 0.55",
                    "particleSystem": [
                        "maxcount": 140,
                        "rate": [
                            "user": "particle_density",
                            "value": 24
                        ],
                        "lifetime": 8.0,
                        "lifetimeVariance": 3.0,
                        "speed": [
                            "user": "motion_speed",
                            "value": 1.0
                        ],
                        "size": 22.0,
                        "sizeVariance": 0.65,
                        "startAlpha": 0.0,
                        "endAlpha": 0.85,
                        "color": [
                            "user": "nebula_tint",
                            "value": "0.55 0.86 1.0"
                        ],
                        "secondaryColor": "0.82 0.52 1.0",
                        "origin": "960 540",
                        "spread": "1920 1080",
                        "velocity": "6 18",
                        "gravity": "0 2",
                        "turbulence": 16.0,
                        "drag": 0.04,
                        "texture": "materials/orb_particle.tex",
                        "additive": true
                    ]
                ],
                [
                    "id": "foreground-vignette",
                    "name": "Atmospheric Vignette",
                    "origin": "960 540 0",
                    "scale": "1.05 1.05 1",
                    "size": "1920 1080",
                    "parallaxDepth": "0.0 0.0",
                    "blendmode": "translucent",
                    "alpha": 0.55,
                    "texture": "materials/vignette.tex"
                ],
                [
                    "id": "live-clock",
                    "name": "Ambient Clock",
                    "origin": "960 540 0",
                    "size": "880 220",
                    "parallaxDepth": "0.24 0.16",
                    "blendmode": "translucent",
                    "visible": [
                        "user": "show_clock",
                        "value": true
                    ],
                    "alpha": 0.92,
                    "text": [
                        "value": "12:00",
                        "font": "SF Pro Display",
                        "pointsize": 124,
                        "color": "0.96 0.98 1.0",
                        "isClock": true,
                        "use24h": [
                            "user": "clock_24h",
                            "value": true
                        ],
                        "showSeconds": false
                    ]
                ]
            ]
        ]
    }

    private static func buildProjectJSON() -> [String: Any] {
        [
            "contentrating": "Everyone",
            "description": "Apple Silicon native Metal 3 multi-layer parallax nebula scene with LZ4-compressed TEX assets, procedural aurora shaders, instanced stardust particles, and live clock.",
            "file": "scene.pkg",
            "general": [
                "properties": [
                    "clock_24h": [
                        "order": 5,
                        "text": "24-Hour Clock",
                        "type": "bool",
                        "value": true
                    ],
                    "motion_speed": [
                        "max": 2.5,
                        "min": 0.1,
                        "order": 2,
                        "step": 0.1,
                        "text": "Motion Speed",
                        "type": "slider",
                        "value": 1.0
                    ],
                    "nebula_tint": [
                        "order": 1,
                        "text": "Nebula Accent Color",
                        "type": "color",
                        "value": "0.38 0.72 1.0"
                    ],
                    "parallax_strength": [
                        "max": 1.5,
                        "min": 0.0,
                        "order": 4,
                        "step": 0.05,
                        "text": "Parallax Depth",
                        "type": "slider",
                        "value": 0.55
                    ],
                    "particle_density": [
                        "max": 2.0,
                        "min": 0.0,
                        "order": 3,
                        "step": 0.1,
                        "text": "Stardust Density",
                        "type": "slider",
                        "value": 1.0
                    ],
                    "show_clock": [
                        "order": 6,
                        "text": "Show Live Clock",
                        "type": "bool",
                        "value": true
                    ]
                ]
            ],
            "preview": "preview.png",
            "tags": ["Abstract", "Sci-Fi", "Relaxing", "Metal"],
            "title": "Apple Silicon Nebula",
            "type": "scene",
            "visibility": "public"
        ]
    }

    // MARK: - Procedural Texture Generators

    private static func renderNebulaBackdropRGBA(width: Int, height: Int) -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        var rng: UInt64 = 0x1234_5678_9ABC_DEF0

        for y in 0..<height {
            let fy = Float(y) / Float(max(height - 1, 1))
            for x in 0..<width {
                let fx = Float(x) / Float(max(width - 1, 1))

                // Deep space vertical gradient
                let topR: Float = 0.02, topG: Float = 0.04, topB: Float = 0.11
                let botR: Float = 0.05, botG: Float = 0.03, botB: Float = 0.14
                var r = topR + (botR - topR) * fy
                var g = topG + (botG - topG) * fy
                var b = topB + (botB - topB) * fy

                // Two soft nebula lobes
                let d1 = hypot((fx - 0.30) * 1.4, (fy - 0.42))
                let l1 = exp(-d1 * d1 * 5.2)
                r += 0.08 * l1
                g += 0.34 * l1
                b += 0.56 * l1

                let d2 = hypot((fx - 0.72) * 1.3, (fy - 0.58))
                let l2 = exp(-d2 * d2 * 4.5)
                r += 0.38 * l2
                g += 0.12 * l2
                b += 0.52 * l2

                let idx = (y * width + x) * 4
                pixels[idx] = toByte(r)
                pixels[idx + 1] = toByte(g)
                pixels[idx + 2] = toByte(b)
                pixels[idx + 3] = 255
            }
        }

        // Crisp starfield
        for _ in 0..<420 {
            let sx = Int(nextRand(&rng) % UInt64(width))
            let sy = Int(nextRand(&rng) % UInt64(height))
            let brightness = Float(nextRand(&rng) % 100) / 100.0
            let intensity = 0.45 + brightness * 0.55
            let idx = (sy * width + sx) * 4
            pixels[idx] = max(pixels[idx], toByte(intensity * 0.92))
            pixels[idx + 1] = max(pixels[idx + 1], toByte(intensity * 0.96))
            pixels[idx + 2] = max(pixels[idx + 2], toByte(intensity))
        }

        return Data(pixels)
    }

    private static func renderAuroraRibbonRGBA(
        width: Int,
        height: Int,
        primaryHue: (Float, Float, Float),
        secondaryHue: (Float, Float, Float)
    ) -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let fy = Float(y) / Float(max(height - 1, 1))
            for x in 0..<width {
                let fx = Float(x) / Float(max(width - 1, 1))
                let waveCenter = 0.5 + 0.16 * sin(fx * .pi * 2.0) + 0.07 * sin(fx * .pi * 4.0 + 1.1)
                let dist = abs(fy - waveCenter)
                let core = exp(-dist * dist * 24.0)
                let shimmer = 0.72 + 0.28 * sin(fx * .pi * 6.0 + fy * 3.0)
                let alpha = min(1.0, core * shimmer * 0.92)
                let blend = 0.5 + 0.5 * sin(fx * .pi * 2.0 + 0.7)

                let r = primaryHue.0 * (1 - blend) + secondaryHue.0 * blend
                let g = primaryHue.1 * (1 - blend) + secondaryHue.1 * blend
                let b = primaryHue.2 * (1 - blend) + secondaryHue.2 * blend

                let idx = (y * width + x) * 4
                pixels[idx] = toByte(r)
                pixels[idx + 1] = toByte(g)
                pixels[idx + 2] = toByte(b)
                pixels[idx + 3] = toByte(alpha)
            }
        }
        return Data(pixels)
    }

    private static func renderAtmosphericVignetteRGBA(width: Int, height: Int) -> Data {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let ny = (Float(y) / Float(max(height - 1, 1))) * 2.0 - 1.0
            for x in 0..<width {
                let nx = (Float(x) / Float(max(width - 1, 1))) * 2.0 - 1.0
                let d = sqrt(nx * nx * 0.85 + ny * ny * 1.1)
                let alpha = max(0, min(1, (d - 0.55) / 0.85))
                let idx = (y * width + x) * 4
                pixels[idx] = 4
                pixels[idx + 1] = 6
                pixels[idx + 2] = 16
                pixels[idx + 3] = toByte(alpha * 0.72)
            }
        }
        return Data(pixels)
    }

    private static func renderSoftOrbRGBA(size: Int) -> Data {
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        let center = Float(size - 1) * 0.5
        for y in 0..<size {
            for x in 0..<size {
                let dx = (Float(x) - center) / center
                let dy = (Float(y) - center) / center
                let dist = sqrt(dx * dx + dy * dy)
                let falloff = max(0, 1.0 - dist)
                let alpha = falloff * falloff
                let idx = (y * size + x) * 4
                pixels[idx] = 255
                pixels[idx + 1] = 255
                pixels[idx + 2] = 255
                pixels[idx + 3] = toByte(alpha)
            }
        }
        return Data(pixels)
    }

    private static func renderPreviewPNG(width: Int, height: Int) -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }

        let rect = CGRect(x: 0, y: 0, width: width, height: height)

        // Background gradient
        let bgColors = [
            CGColor(red: 0.02, green: 0.04, blue: 0.12, alpha: 1.0),
            CGColor(red: 0.05, green: 0.03, blue: 0.16, alpha: 1.0),
            CGColor(red: 0.01, green: 0.02, blue: 0.06, alpha: 1.0)
        ] as CFArray
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: [0, 0.5, 1]) {
            ctx.drawLinearGradient(bgGrad, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0), options: [])
        }

        // Cyan nebula glow
        if let g1 = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 0.14, green: 0.85, blue: 0.92, alpha: 0.55),
                CGColor(red: 0.08, green: 0.42, blue: 0.86, alpha: 0.22),
                CGColor(red: 0, green: 0, blue: 0, alpha: 0)
            ] as CFArray,
            locations: [0, 0.45, 1]
        ) {
            let center = CGPoint(x: CGFloat(width) * 0.34, y: CGFloat(height) * 0.56)
            ctx.drawRadialGradient(g1, startCenter: center, startRadius: 20, endCenter: center, endRadius: CGFloat(width) * 0.46, options: [])
        }

        // Violet nebula glow
        if let g2 = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                CGColor(red: 0.68, green: 0.30, blue: 0.98, alpha: 0.50),
                CGColor(red: 0.95, green: 0.32, blue: 0.70, alpha: 0.18),
                CGColor(red: 0, green: 0, blue: 0, alpha: 0)
            ] as CFArray,
            locations: [0, 0.45, 1]
        ) {
            let center = CGPoint(x: CGFloat(width) * 0.68, y: CGFloat(height) * 0.44)
            ctx.drawRadialGradient(g2, startCenter: center, startRadius: 20, endCenter: center, endRadius: CGFloat(width) * 0.44, options: [])
        }

        // Subtle stars
        var rng: UInt64 = 0xCAFE_BABE_1337_BEEF
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.85))
        for _ in 0..<180 {
            let x = CGFloat(nextRand(&rng) % UInt64(width))
            let y = CGFloat(nextRand(&rng) % UInt64(height))
            let r = CGFloat(1 + (nextRand(&rng) % 3)) * 0.65
            ctx.setAlpha(CGFloat(0.35 + Float(nextRand(&rng) % 65) / 100.0))
            ctx.fillEllipse(in: CGRect(x: x, y: y, width: r * 2, height: r * 2))
        }
        ctx.setAlpha(1.0)

        // Centered typography accent
        let nsImage = ctx.makeImage().map { NSImage(cgImage: $0, size: rect.size) }
        guard let img = nsImage else { return nil }
        let outRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep = outRep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: rect)

        let title = "APPLE SILICON NEBULA" as NSString
        let font = NSFont.systemFont(ofSize: 42, weight: .ultraLight)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white.withAlphaComponent(0.92),
            .kern: 6.0
        ]
        let size = title.size(withAttributes: attrs)
        title.draw(at: NSPoint(x: (CGFloat(width) - size.width) * 0.5, y: (CGFloat(height) - size.height) * 0.5), withAttributes: attrs)

        let subtitle = "METAL 3  •  PARALLAX SCENE  •  LZ4 TEX" as NSString
        let subFont = NSFont.systemFont(ofSize: 16, weight: .medium)
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: subFont,
            .foregroundColor: NSColor(calibratedRed: 0.65, green: 0.88, blue: 1.0, alpha: 0.8),
            .kern: 3.0
        ]
        let subSize = subtitle.size(withAttributes: subAttrs)
        subtitle.draw(at: NSPoint(x: (CGFloat(width) - subSize.width) * 0.5, y: (CGFloat(height) - size.height) * 0.5 - 32), withAttributes: subAttrs)

        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    @inline(__always)
    private static func toByte(_ value: Float) -> UInt8 {
        UInt8(min(255, max(0, Int((value * 255.0).rounded()))))
    }

    @inline(__always)
    private static func nextRand(_ state: inout UInt64) -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state >> 16
    }
}
