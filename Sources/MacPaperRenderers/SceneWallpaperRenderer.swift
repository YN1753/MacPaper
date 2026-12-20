import AppKit
import CoreGraphics
import Foundation
import MacPaperCore
import MacPaperSceneEngine
import Metal
import MetalKit

public enum SceneWallpaperRendererError: Error, LocalizedError, Sendable {
    case emptyScene(String)

    public var errorDescription: String? {
        switch self {
        case .emptyScene(let title):
            return "Scene wallpaper '\(title)' has no renderable content."
        }
    }
}

@MainActor
public final class SceneWallpaperRenderer: NSObject, WallpaperRenderer {
    public let view: NSView
    public let mtkView: MTKView
    public let metalRenderer: MetalSceneRenderer

    private var lastKnownSize: CGSize
    private var lastKnownScale: CGFloat
    private var isTornDown: Bool = false

    public var currentFPS: Double {
        guard !isTornDown else { return 0 }
        return metalRenderer.currentFPS
    }

    public init(
        item: WallpaperItem,
        initialProperties: [String: WallpaperPropertyValue] = [:],
        fillMode: FillMode = .fill,
        fpsLimit: Int = 60,
        volume: Double = 0.0,
        muted: Bool = true,
        paused: Bool = false,
        brightness: Double = 0.0,
        contrast: Double = 1.0,
        saturation: Double = 1.0,
        initialSize: CGSize = CGSize(width: 1280, height: 720),
        backingScaleFactor: CGFloat = 2.0
    ) throws {
        let renderer = try MetalSceneRenderer(item: item, initialProperties: initialProperties)
        guard renderer.hasRenderableContent else {
            renderer.teardown()
            throw SceneWallpaperRendererError.emptyScene(item.title)
        }

        let resolvedSize = CGSize(width: max(1, initialSize.width), height: max(1, initialSize.height))
        let resolvedScale = max(1.0, backingScaleFactor)
        let metalView = MTKView(frame: NSRect(origin: .zero, size: resolvedSize), device: renderer.device)
        metalView.wantsLayer = true
        metalView.autoResizeDrawable = true
        metalView.layer?.isOpaque = true
        metalView.layer?.backgroundColor = NSColor.black.cgColor
        metalView.layer?.contentsScale = resolvedScale
        metalView.drawableSize = CGSize(
            width: resolvedSize.width * resolvedScale,
            height: resolvedSize.height * resolvedScale
        )

        self.metalRenderer = renderer
        self.mtkView = metalView
        self.view = metalView
        self.lastKnownSize = resolvedSize
        self.lastKnownScale = resolvedScale

        super.init()

        renderer.attach(to: metalView)
        renderer.updateDrawableScale(resolvedScale, size: resolvedSize)
        renderer.setFillMode(fillMode)
        renderer.setFPSLimit(fpsLimit > 0 ? fpsLimit : 60)
        renderer.setVolume(volume)
        renderer.setMuted(muted)
        renderer.setColorAdjustments(brightness: brightness, contrast: contrast, saturation: saturation)
        renderer.setPaused(paused)
    }

    public init(
        device: MTLDevice,
        document: SceneDocument,
        initialProperties: [String: WallpaperPropertyValue] = [:],
        fillMode: FillMode = .fill,
        fpsLimit: Int = 60,
        volume: Double = 0.0,
        muted: Bool = true,
        paused: Bool = false,
        initialSize: CGSize = CGSize(width: 1280, height: 720),
        backingScaleFactor: CGFloat = 2.0
    ) throws {
        let renderer = try MetalSceneRenderer(
            device: device,
            document: document,
            initialProperties: initialProperties
        )
        guard renderer.hasRenderableContent else {
            renderer.teardown()
            throw SceneWallpaperRendererError.emptyScene("Scene")
        }

        let resolvedSize = CGSize(width: max(1, initialSize.width), height: max(1, initialSize.height))
        let resolvedScale = max(1.0, backingScaleFactor)
        let metalView = MTKView(frame: NSRect(origin: .zero, size: resolvedSize), device: device)
        metalView.wantsLayer = true
        metalView.autoResizeDrawable = true
        metalView.layer?.isOpaque = true
        metalView.layer?.backgroundColor = NSColor.black.cgColor
        metalView.layer?.contentsScale = resolvedScale
        metalView.drawableSize = CGSize(
            width: resolvedSize.width * resolvedScale,
            height: resolvedSize.height * resolvedScale
        )

        self.metalRenderer = renderer
        self.mtkView = metalView
        self.view = metalView
        self.lastKnownSize = resolvedSize
        self.lastKnownScale = resolvedScale

        super.init()

        renderer.attach(to: metalView)
        renderer.updateDrawableScale(resolvedScale, size: resolvedSize)
        renderer.setFillMode(fillMode)
        renderer.setFPSLimit(fpsLimit > 0 ? fpsLimit : 60)
        renderer.setVolume(volume)
        renderer.setMuted(muted)
        renderer.setPaused(paused)
    }

    public func updateDrawableScale(_ scale: CGFloat, size: CGSize) {
        guard !isTornDown else { return }
        let resolvedScale = max(1.0, scale)
        let resolvedSize = CGSize(width: max(1, size.width), height: max(1, size.height))
        lastKnownScale = resolvedScale
        lastKnownSize = resolvedSize
        mtkView.layer?.contentsScale = resolvedScale
        mtkView.drawableSize = CGSize(
            width: resolvedSize.width * resolvedScale,
            height: resolvedSize.height * resolvedScale
        )
        metalRenderer.updateDrawableScale(resolvedScale, size: resolvedSize)
    }

    public func setPaused(_ paused: Bool) {
        guard !isTornDown else { return }
        metalRenderer.setPaused(paused)
    }

    public func setFPSLimit(_ fps: Int) {
        guard !isTornDown, fps > 0 else { return }
        metalRenderer.setFPSLimit(fps)
    }

    public func setVolume(_ volume: Double) {
        guard !isTornDown else { return }
        metalRenderer.setVolume(volume)
    }

    public func setMuted(_ muted: Bool) {
        guard !isTornDown else { return }
        metalRenderer.setMuted(muted)
    }

    public func setPlaybackRate(_ rate: Double) {
        _ = rate
    }

    public func setFillMode(_ mode: FillMode) {
        guard !isTornDown else { return }
        metalRenderer.setFillMode(mode)
    }

    public func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double) {
        guard !isTornDown else { return }
        metalRenderer.setColorAdjustments(brightness: brightness, contrast: contrast, saturation: saturation)
    }

    public func applyProperties(_ properties: [String: WallpaperPropertyValue]) {
        guard !isTornDown else { return }
        metalRenderer.applyProperties(properties)
    }

    public func updateMouseLocation(normalized point: CGPoint) {
        guard !isTornDown else { return }
        metalRenderer.updateMouseLocation(normalized: point)
    }

    public func captureSnapshot() -> NSImage? {
        guard !isTornDown else { return nil }
        let rawWidth = mtkView.bounds.width > 1 ? mtkView.bounds.width : lastKnownSize.width
        let rawHeight = mtkView.bounds.height > 1 ? mtkView.bounds.height : lastKnownSize.height
        let scale = min(1.0, 1280.0 / Double(max(rawWidth, 1)))
        let targetSize = CGSize(
            width: max(320, round(Double(rawWidth) * scale)),
            height: max(180, round(Double(rawHeight) * scale))
        )
        return metalRenderer.renderOffscreenFrame(size: targetSize)
    }

    public func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        metalRenderer.teardown()
    }
}
