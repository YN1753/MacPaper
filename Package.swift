// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MacPaper",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "MacPaperCore", targets: ["MacPaperCore"]),
        .library(name: "MacPaperSteam", targets: ["MacPaperSteam"]),
        .library(name: "MacPaperSceneEngine", targets: ["MacPaperSceneEngine"]),
        .library(name: "MacPaperRenderers", targets: ["MacPaperRenderers"]),
        .executable(name: "MacPaperApp", targets: ["MacPaperApp"])
    ],
    targets: [
        .target(
            name: "MacPaperCore",
            dependencies: [],
            path: "Sources/MacPaperCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "MacPaperSteam",
            dependencies: ["MacPaperCore"],
            path: "Sources/MacPaperSteam",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Foundation"),
                .linkedFramework("Security"),
                .linkedLibrary("z")
            ]
        ),
        .target(
            name: "MacPaperSceneEngine",
            dependencies: ["MacPaperCore"],
            path: "Sources/MacPaperSceneEngine",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreText"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ImageIO"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore")
            ]
        ),
        .target(
            name: "MacPaperRenderers",
            dependencies: ["MacPaperCore", "MacPaperSceneEngine"],
            path: "Sources/MacPaperRenderers",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("WebKit")
            ]
        ),
        .executableTarget(
            name: "MacPaperApp",
            dependencies: [
                "MacPaperCore",
                "MacPaperSteam",
                "MacPaperSceneEngine",
                "MacPaperRenderers"
            ],
            path: "Sources/MacPaperApp",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "MacPaperTests",
            dependencies: [
                "MacPaperCore",
                "MacPaperSteam",
                "MacPaperSceneEngine",
                "MacPaperRenderers"
            ],
            path: "Tests/MacPaperTests",
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Metal")
            ]
        )
    ]
)
