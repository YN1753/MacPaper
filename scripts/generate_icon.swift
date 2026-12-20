import AppKit
import CoreGraphics
import Foundation

// Generates a crisp modern macOS squircle AppIcon (layered translucent prism / aurora wallpaper aesthetic)
// and compiles it to an .icns file using `iconutil`.

private struct IconSpec {
    let filename: String
    let pixelSize: Int
}

private let iconSpecs: [IconSpec] = [
    IconSpec(filename: "icon_16x16.png", pixelSize: 16),
    IconSpec(filename: "icon_16x16@2x.png", pixelSize: 32),
    IconSpec(filename: "icon_32x32.png", pixelSize: 32),
    IconSpec(filename: "icon_32x32@2x.png", pixelSize: 64),
    IconSpec(filename: "icon_128x128.png", pixelSize: 128),
    IconSpec(filename: "icon_128x128@2x.png", pixelSize: 256),
    IconSpec(filename: "icon_256x256.png", pixelSize: 256),
    IconSpec(filename: "icon_256x256@2x.png", pixelSize: 512),
    IconSpec(filename: "icon_512x512.png", pixelSize: 512),
    IconSpec(filename: "icon_512x512@2x.png", pixelSize: 1024),
]

private func makeColorSpace() -> CGColorSpace {
    CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
}

private func makeGradient(colors: [CGColor], locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: makeColorSpace(), colors: colors as CFArray, locations: locations)!
}

private func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> CGColor {
    CGColor(colorSpace: makeColorSpace(), components: [r, g, b, a])!
}

/// Approximates Apple's continuous-curvature macOS app icon squircle in a given rect.
private func makeSquirclePath(in rect: CGRect, cornerRatio: CGFloat = 0.2237) -> CGPath {
    let path = CGMutablePath()
    let minX = rect.minX
    let maxX = rect.maxX
    let minY = rect.minY
    let maxY = rect.maxY
    let r = min(rect.width, rect.height) * cornerRatio
    let handle = r * 0.55228475 * 1.18
    let shoulder = r * 1.28

    // Start on bottom edge (CoreGraphics origin is bottom-left)
    path.move(to: CGPoint(x: minX + shoulder, y: minY))
    path.addLine(to: CGPoint(x: maxX - shoulder, y: minY))
    // Bottom-right corner
    path.addCurve(
        to: CGPoint(x: maxX, y: minY + shoulder),
        control1: CGPoint(x: maxX - shoulder + handle, y: minY),
        control2: CGPoint(x: maxX, y: minY + shoulder - handle)
    )
    path.addLine(to: CGPoint(x: maxX, y: maxY - shoulder))
    // Top-right corner
    path.addCurve(
        to: CGPoint(x: maxX - shoulder, y: maxY),
        control1: CGPoint(x: maxX, y: maxY - shoulder + handle),
        control2: CGPoint(x: maxX - shoulder + handle, y: maxY)
    )
    path.addLine(to: CGPoint(x: minX + shoulder, y: maxY))
    // Top-left corner
    path.addCurve(
        to: CGPoint(x: minX, y: maxY - shoulder),
        control1: CGPoint(x: minX + shoulder - handle, y: maxY),
        control2: CGPoint(x: minX, y: maxY - shoulder + handle)
    )
    path.addLine(to: CGPoint(x: minX, y: minY + shoulder))
    // Bottom-left corner
    path.addCurve(
        to: CGPoint(x: minX + shoulder, y: minY),
        control1: CGPoint(x: minX, y: minY + shoulder - handle),
        control2: CGPoint(x: minX + shoulder - handle, y: minY)
    )
    path.closeSubpath()
    return path
}

private func renderIcon(pixelSize: Int) -> Data {
    let size = CGFloat(pixelSize)
    let scale = size / 1024.0

    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixelSize,
        pixelsHigh: pixelSize,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        fatalError("Failed to allocate bitmap representation for \(pixelSize)px icon.")
    }

    guard let graphicsContext = NSGraphicsContext(bitmapImageRep: rep) else {
        fatalError("Failed to create NSGraphicsContext for \(pixelSize)px icon.")
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    let ctx = graphicsContext.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))

    // macOS HIG safe icon grid: ~824x824 centered inside 1024x1024
    ctx.saveGState()
    ctx.scaleBy(x: scale, y: scale)

    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = makeSquirclePath(in: iconRect)

    // 1. Soft outer drop shadow (skip heavy blur at tiny 16px to keep crispness)
    ctx.saveGState()
    let shadowBlur: CGFloat = pixelSize <= 32 ? 12 : 34
    let shadowOffsetY: CGFloat = pixelSize <= 32 ? -6 : -18
    ctx.setShadow(offset: CGSize(width: 0, height: shadowOffsetY), blur: shadowBlur, color: rgba(0.02, 0.04, 0.10, 0.42))
    ctx.addPath(squircle)
    ctx.setFillColor(rgba(0.05, 0.07, 0.15, 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // 2. Clip inside squircle for all interior artwork
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Deep night-glass background gradient
    let bgGradient = makeGradient(
        colors: [
            rgba(0.04, 0.06, 0.14, 1.0),
            rgba(0.07, 0.09, 0.22, 1.0),
            rgba(0.03, 0.11, 0.20, 1.0),
        ],
        locations: [0.0, 0.55, 1.0]
    )
    ctx.drawLinearGradient(
        bgGradient,
        start: CGPoint(x: 140, y: 924),
        end: CGPoint(x: 880, y: 100),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Ambient radial aurora blooms behind the prism layers
    let topBloom = makeGradient(
        colors: [rgba(0.20, 0.85, 0.96, 0.42), rgba(0.16, 0.48, 0.95, 0.14), rgba(0.0, 0.0, 0.0, 0.0)],
        locations: [0.0, 0.48, 1.0]
    )
    ctx.drawRadialGradient(
        topBloom,
        startCenter: CGPoint(x: 340, y: 740),
        startRadius: 10,
        endCenter: CGPoint(x: 340, y: 740),
        endRadius: 520,
        options: []
    )

    let violetBloom = makeGradient(
        colors: [rgba(0.64, 0.34, 0.98, 0.45), rgba(0.88, 0.30, 0.68, 0.16), rgba(0.0, 0.0, 0.0, 0.0)],
        locations: [0.0, 0.5, 1.0]
    )
    ctx.drawRadialGradient(
        violetBloom,
        startCenter: CGPoint(x: 740, y: 420),
        startRadius: 10,
        endCenter: CGPoint(x: 740, y: 420),
        endRadius: 480,
        options: []
    )

    // 3. Flowing translucent aurora ribbon (back layer)
    let ribbonBack = CGMutablePath()
    ribbonBack.move(to: CGPoint(x: 60, y: 310))
    ribbonBack.addCurve(
        to: CGPoint(x: 960, y: 690),
        control1: CGPoint(x: 320, y: 600),
        control2: CGPoint(x: 620, y: 260)
    )
    ribbonBack.addLine(to: CGPoint(x: 960, y: 100))
    ribbonBack.addLine(to: CGPoint(x: 60, y: 100))
    ribbonBack.closeSubpath()

    ctx.saveGState()
    ctx.addPath(ribbonBack)
    ctx.clip()
    let ribbonBackGrad = makeGradient(
        colors: [
            rgba(0.11, 0.80, 0.78, 0.62),
            rgba(0.24, 0.46, 0.96, 0.48),
            rgba(0.58, 0.24, 0.88, 0.35),
        ],
        locations: [0.0, 0.52, 1.0]
    )
    ctx.drawLinearGradient(
        ribbonBackGrad,
        start: CGPoint(x: 110, y: 500),
        end: CGPoint(x: 900, y: 200),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // 4. Mid translucent wave layer (emerald -> cyan -> blue)
    let ribbonMid = CGMutablePath()
    ribbonMid.move(to: CGPoint(x: 60, y: 220))
    ribbonMid.addCurve(
        to: CGPoint(x: 960, y: 520),
        control1: CGPoint(x: 360, y: 460),
        control2: CGPoint(x: 660, y: 120)
    )
    ribbonMid.addLine(to: CGPoint(x: 960, y: 80))
    ribbonMid.addLine(to: CGPoint(x: 60, y: 80))
    ribbonMid.closeSubpath()

    ctx.saveGState()
    ctx.addPath(ribbonMid)
    ctx.clip()
    let ribbonMidGrad = makeGradient(
        colors: [
            rgba(0.30, 0.95, 0.72, 0.58),
            rgba(0.14, 0.68, 0.98, 0.55),
            rgba(0.46, 0.28, 0.94, 0.42),
        ],
        locations: [0.0, 0.48, 1.0]
    )
    ctx.drawLinearGradient(
        ribbonMidGrad,
        start: CGPoint(x: 140, y: 240),
        end: CGPoint(x: 890, y: 520),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    ctx.restoreGState()

    // 5. Layered translucent prism panes (symbolizing stacked wallpaper planes)
    func drawGlassPrism(
        points: [CGPoint],
        fillColors: [CGColor],
        start: CGPoint,
        end: CGPoint,
        borderAlpha: CGFloat,
        shadowAlpha: CGFloat
    ) {
        guard let first = points.first else { return }
        let prism = CGMutablePath()
        prism.move(to: first)
        for pt in points.dropFirst() {
            prism.addLine(to: pt)
        }
        prism.closeSubpath()

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgba(0.02, 0.04, 0.12, shadowAlpha))
        ctx.addPath(prism)
        ctx.setFillColor(rgba(1.0, 1.0, 1.0, 0.04))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(prism)
        ctx.clip()
        let grad = makeGradient(colors: fillColors, locations: [0.0, 0.5, 1.0])
        ctx.drawLinearGradient(grad, start: start, end: end, options: [])
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(prism)
        ctx.setLineWidth(pixelSize <= 32 ? 12 : 4.5)
        ctx.setStrokeColor(rgba(1.0, 1.0, 1.0, borderAlpha))
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Back tilted glass sheet
    drawGlassPrism(
        points: [
            CGPoint(x: 258, y: 638),
            CGPoint(x: 618, y: 742),
            CGPoint(x: 756, y: 416),
            CGPoint(x: 396, y: 312),
        ],
        fillColors: [
            rgba(0.60, 0.36, 1.00, 0.34),
            rgba(0.24, 0.62, 1.00, 0.22),
            rgba(0.18, 0.90, 0.88, 0.16),
        ],
        start: CGPoint(x: 258, y: 638),
        end: CGPoint(x: 756, y: 416),
        borderAlpha: 0.28,
        shadowAlpha: 0.32
    )

    // Middle prism triangle/diamond catching the aurora light
    drawGlassPrism(
        points: [
            CGPoint(x: 512, y: 760),
            CGPoint(x: 752, y: 382),
            CGPoint(x: 512, y: 274),
            CGPoint(x: 272, y: 382),
        ],
        fillColors: [
            rgba(0.95, 0.98, 1.00, 0.38),
            rgba(0.32, 0.86, 0.98, 0.24),
            rgba(0.62, 0.36, 0.96, 0.28),
        ],
        start: CGPoint(x: 512, y: 760),
        end: CGPoint(x: 512, y: 274),
        borderAlpha: 0.48,
        shadowAlpha: 0.28
    )

    // Left sunlit facet of the crystal prism
    let leftFacet = CGMutablePath()
    leftFacet.move(to: CGPoint(x: 512, y: 760))
    leftFacet.addLine(to: CGPoint(x: 272, y: 382))
    leftFacet.addLine(to: CGPoint(x: 512, y: 274))
    leftFacet.closeSubpath()

    ctx.saveGState()
    ctx.addPath(leftFacet)
    ctx.clip()
    let leftGrad = makeGradient(
        colors: [
            rgba(1.00, 1.00, 1.00, 0.46),
            rgba(0.36, 0.94, 0.90, 0.24),
            rgba(0.18, 0.48, 0.98, 0.14),
        ],
        locations: [0.0, 0.55, 1.0]
    )
    ctx.drawLinearGradient(
        leftGrad,
        start: CGPoint(x: 512, y: 760),
        end: CGPoint(x: 340, y: 300),
        options: []
    )
    ctx.restoreGState()

    // Right chromatic facet of the crystal prism
    let rightFacet = CGMutablePath()
    rightFacet.move(to: CGPoint(x: 512, y: 760))
    rightFacet.addLine(to: CGPoint(x: 752, y: 382))
    rightFacet.addLine(to: CGPoint(x: 512, y: 274))
    rightFacet.closeSubpath()

    ctx.saveGState()
    ctx.addPath(rightFacet)
    ctx.clip()
    let rightGrad = makeGradient(
        colors: [
            rgba(0.86, 0.64, 1.00, 0.30),
            rgba(0.98, 0.42, 0.72, 0.22),
            rgba(0.28, 0.32, 0.88, 0.30),
        ],
        locations: [0.0, 0.55, 1.0]
    )
    ctx.drawLinearGradient(
        rightGrad,
        start: CGPoint(x: 512, y: 760),
        end: CGPoint(x: 680, y: 300),
        options: []
    )
    ctx.restoreGState()

    // Crisp central ridge highlight line
    ctx.saveGState()
    ctx.move(to: CGPoint(x: 512, y: 754))
    ctx.addLine(to: CGPoint(x: 512, y: 280))
    ctx.setLineWidth(pixelSize <= 32 ? 10 : 3.5)
    ctx.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.68))
    ctx.strokePath()
    ctx.restoreGState()

    // Tiny luminous starlight / particle accents (only visible nicely at >= 64px)
    if pixelSize >= 64 {
        let sparkles: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
            (256, 760, 12, 0.82),
            (748, 724, 16, 0.88),
            (684, 796, 8, 0.64),
            (226, 488, 9, 0.60),
            (796, 560, 10, 0.68),
            (512, 760, 26, 0.90),
        ]
        for (x, y, radius, alpha) in sparkles {
            let glow = makeGradient(
                colors: [
                    rgba(1.0, 1.0, 1.0, alpha),
                    rgba(0.60, 0.92, 1.0, alpha * 0.45),
                    rgba(0.0, 0.0, 0.0, 0.0),
                ],
                locations: [0.0, 0.35, 1.0]
            )
            ctx.drawRadialGradient(
                glow,
                startCenter: CGPoint(x: x, y: y),
                startRadius: 0,
                endCenter: CGPoint(x: x, y: y),
                endRadius: radius,
                options: []
            )
        }
    }

    // Subtle top specular glass sheen
    let sheenGrad = makeGradient(
        colors: [rgba(1.0, 1.0, 1.0, 0.16), rgba(1.0, 1.0, 1.0, 0.0)],
        locations: [0.0, 1.0]
    )
    ctx.drawLinearGradient(
        sheenGrad,
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 610),
        options: []
    )

    // End clip
    ctx.restoreGState()

    // 6. Crisp inner rim border around squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setLineWidth(pixelSize <= 32 ? 14 : 5.0)
    ctx.setStrokeColor(rgba(1.0, 1.0, 1.0, 0.24))
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        fatalError("Failed to encode PNG data for \(pixelSize)px icon.")
    }
    return pngData
}

private func main() {
    let args = CommandLine.arguments
    let outputPath = args.count > 1 ? args[1] : "dist/AppIcon.icns"
    let outputURL = URL(fileURLWithPath: outputPath)
    let fm = FileManager.default

    // Ensure parent directory exists
    let parentDir = outputURL.deletingLastPathComponent()
    try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

    let tempRoot = fm.temporaryDirectory.appendingPathComponent("MacPaperIcon-\(UUID().uuidString)")
    let iconsetURL = tempRoot.appendingPathComponent("AppIcon.iconset")
    defer {
        try? fm.removeItem(at: tempRoot)
    }

    do {
        try fm.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

        for spec in iconSpecs {
            let pngData = renderIcon(pixelSize: spec.pixelSize)
            let fileURL = iconsetURL.appendingPathComponent(spec.filename)
            try pngData.write(to: fileURL)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
        process.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]

        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errText = String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            fputs("iconutil failed (\(process.terminationStatus)): \(errText)\n", stderr)
            exit(1)
        }

        print("Generated AppIcon: \(outputURL.path)")
    } catch {
        fputs("Error generating icon: \(error)\n", stderr)
        exit(1)
    }
}

main()
