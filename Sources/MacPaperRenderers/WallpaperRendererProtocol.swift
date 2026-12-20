import AppKit
import CoreGraphics
import Foundation
import MacPaperCore

@MainActor
public protocol WallpaperRenderer: AnyObject {
    var view: NSView { get }
    var currentFPS: Double { get }
    var isReadyForDisplay: Bool { get }
    var onReadyForDisplay: (() -> Void)? { get set }

    func setPaused(_ paused: Bool)
    func setFPSLimit(_ fps: Int)
    func setVolume(_ volume: Double)
    func setMuted(_ muted: Bool)
    func setPlaybackRate(_ rate: Double)
    func setFillMode(_ mode: FillMode)
    func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double)
    func applyProperties(_ properties: [String: WallpaperPropertyValue])

    /// Normalized pointer coordinates using AppKit bottom-left origin: `(0, 0)` bottom-left to `(1, 1)` top-right.
    /// Renderers targeting top-left coordinate systems (e.g. DOM/WKWebView) must flip Y internally (`1.0 - y`).
    func updateMouseLocation(normalized point: CGPoint)
    func captureSnapshot() -> NSImage?
    func teardown()
}

public extension WallpaperRenderer {
    var isReadyForDisplay: Bool { true }
    var onReadyForDisplay: (() -> Void)? {
        get { nil }
        set {}
    }

    static func isNeutralColorAdjustment(brightness: Double, contrast: Double, saturation: Double) -> Bool {
        abs(brightness) <= 0.005 && abs(contrast - 1.0) <= 0.005 && abs(saturation - 1.0) <= 0.005
    }
}
