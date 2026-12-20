import AppKit
import CoreGraphics
import Foundation
import MacPaperCore

@MainActor
public protocol WallpaperRenderer: AnyObject {
    var view: NSView { get }
    var currentFPS: Double { get }

    func setPaused(_ paused: Bool)
    func setFPSLimit(_ fps: Int)
    func setVolume(_ volume: Double)
    func setMuted(_ muted: Bool)
    func setPlaybackRate(_ rate: Double)
    func setFillMode(_ mode: FillMode)
    func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double)
    func applyProperties(_ properties: [String: WallpaperPropertyValue])
    func updateMouseLocation(normalized point: CGPoint)
    func captureSnapshot() -> NSImage?
    func teardown()
}

public extension WallpaperRenderer {
    static func isNeutralColorAdjustment(brightness: Double, contrast: Double, saturation: Double) -> Bool {
        abs(brightness) <= 0.001 && abs(contrast - 1.0) <= 0.001 && abs(saturation - 1.0) <= 0.001
    }
}
