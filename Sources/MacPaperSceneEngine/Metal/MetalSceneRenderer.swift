import Foundation
import AppKit
import CoreGraphics
import Metal
import MetalKit
import simd
import MacPaperCore

public enum MetalSceneRendererError: Error, LocalizedError, Sendable {
    case metalUnavailable
    case commandQueueCreationFailed
    case shaderFunctionMissing(String)
    case pipelineCreationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .metalUnavailable:
            return "Metal GPU device is not available on this system."
        case .commandQueueCreationFailed:
            return "Failed to create Metal command queue."
        case .shaderFunctionMissing(let name):
            return "Embedded Metal shader function '\(name)' was not found."
        case .pipelineCreationFailed(let detail):
            return "Failed to create Metal render pipeline state: \(detail)."
        }
    }
}

/// Pure Metal 3 scene renderer for Wallpaper Engine `.pkg`/`scene.json` wallpapers.
/// Compiles embedded MSL 3.0 shaders at runtime, uses Apple Silicon Unified Memory,
/// triple-buffered uniforms, hardware BC1/BC2/BC3 textures, and instanced particle rendering.
public final class MetalSceneRenderer: NSObject, MTKViewDelegate {
    private static let inFlightCount = 3
    private let maxLayersPerFrame: Int

    public let device: MTLDevice
    public let document: SceneDocument
    public private(set) var currentFPS: Double = 0
    public private(set) var isPaused: Bool = false
    public var fillMode: FillMode = .fill

    /// True if the parsed scene contains at least one visible/renderable layer or particle system.
    public var hasRenderableContent: Bool {
        document.layers.contains { layer in
            if !layer.soundTracks.isEmpty { return false }
            if layer.kind == .solid && (layer.scale.x == 0 || layer.scale.y == 0) { return false }
            return true
        } || !document.layers.isEmpty
    }

    private let commandQueue: MTLCommandQueue
    private let textureCache: TextureCache
    private let linearClampSampler: MTLSamplerState?
    private let linearRepeatSampler: MTLSamplerState?
    private let nearestClampSampler: MTLSamplerState?
    private let nearestRepeatSampler: MTLSamplerState?
    private let backgroundPipeline: MTLRenderPipelineState
    private let layerPipelines: [SceneBlendMode: MTLRenderPipelineState]
    private let particlePipeline: MTLRenderPipelineState
    private let particleAdditivePipeline: MTLRenderPipelineState
    private let pixelFormat: MTLPixelFormat

    // Triple-buffered uniform rings
    private let frameSemaphore = DispatchSemaphore(value: inFlightCount)
    private var frameSlotIndex = 0
    private var bgUniformBuffers: [MTLBuffer] = []
    private var layerUniformBuffers: [MTLBuffer] = []
    private var particleGlobalBuffers: [MTLBuffer] = []

    // Dynamic scene state
    private var particleSystems: [String: ParticleSystem] = [:]
    private var audioPlayers: [SceneAudioPlayer] = []
    private var masterVolume: Double = 0.0
    private var isMuted: Bool = true
    private var properties: [String: WallpaperPropertyValue]
    private var brightness: Float = 0
    private var contrast: Float = 1
    private var saturation: Float = 1
    private var drawableScale: CGFloat = 1.0

    private var targetMouse: SIMD2<Float> = .zero
    private var smoothedMouse: SIMD2<Float> = .zero
    private var elapsedTime: Double = 0
    private var lastFrameTimestamp: CFTimeInterval = 0
    private var fpsAccumulatorTime: CFTimeInterval = 0
    private var fpsFrameCount: Int = 0
    private var isTornDown: Bool = false

    private weak var attachedView: MTKView?
    private let clockFormatter24: DateFormatter
    private let clockFormatter12: DateFormatter
    private let clockFormatter24Sec: DateFormatter
    private let clockFormatter12Sec: DateFormatter

    public static func compileShaderLibrary(device: MTLDevice) throws -> MTLLibrary {
        try MetalShaders.compileLibrary(device: device)
    }

    public convenience init(
        item: WallpaperItem,
        initialProperties: [String: WallpaperPropertyValue] = [:]
    ) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw MetalSceneRendererError.metalUnavailable
        }
        let document = try SceneDocument.load(from: item)
        var merged = item.defaultPropertyValues
        for (k, v) in initialProperties {
            merged[k] = v
        }
        try self.init(device: device, document: document, initialProperties: merged)
    }

    public init(
        device: MTLDevice,
        document: SceneDocument,
        initialProperties: [String: WallpaperPropertyValue] = [:],
        pixelFormat: MTLPixelFormat = .bgra8Unorm
    ) throws {
        self.device = device
        self.document = document
        self.properties = initialProperties
        self.pixelFormat = pixelFormat

        guard let queue = device.makeCommandQueue() else {
            throw MetalSceneRendererError.commandQueueCreationFailed
        }
        self.commandQueue = queue
        self.textureCache = TextureCache(device: device)
        self.maxLayersPerFrame = max(256, document.layers.count)

        // Samplers (honoring TEXFlags.clampUVs and TEXFlags.noInterpolation)
        let linearClampDesc = MTLSamplerDescriptor()
        linearClampDesc.minFilter = .linear
        linearClampDesc.magFilter = .linear
        linearClampDesc.sAddressMode = .clampToEdge
        linearClampDesc.tAddressMode = .clampToEdge
        self.linearClampSampler = device.makeSamplerState(descriptor: linearClampDesc)

        let linearRepeatDesc = MTLSamplerDescriptor()
        linearRepeatDesc.minFilter = .linear
        linearRepeatDesc.magFilter = .linear
        linearRepeatDesc.sAddressMode = .repeat
        linearRepeatDesc.tAddressMode = .repeat
        self.linearRepeatSampler = device.makeSamplerState(descriptor: linearRepeatDesc)

        let nearestClampDesc = MTLSamplerDescriptor()
        nearestClampDesc.minFilter = .nearest
        nearestClampDesc.magFilter = .nearest
        nearestClampDesc.sAddressMode = .clampToEdge
        nearestClampDesc.tAddressMode = .clampToEdge
        self.nearestClampSampler = device.makeSamplerState(descriptor: nearestClampDesc)

        let nearestRepeatDesc = MTLSamplerDescriptor()
        nearestRepeatDesc.minFilter = .nearest
        nearestRepeatDesc.magFilter = .nearest
        nearestRepeatDesc.sAddressMode = .repeat
        nearestRepeatDesc.tAddressMode = .repeat
        self.nearestRepeatSampler = device.makeSamplerState(descriptor: nearestRepeatDesc)

        // Compile embedded MSL 3.0 shaders at runtime
        let library = try MetalShaders.compileLibrary(device: device)
        guard let bgVert = library.makeFunction(name: "backgroundVertex"),
              let bgFrag = library.makeFunction(name: "backgroundFragment"),
              let layerVert = library.makeFunction(name: "layerVertex"),
              let layerFrag = library.makeFunction(name: "layerFragment"),
              let partVert = library.makeFunction(name: "particleVertex"),
              let partFrag = library.makeFunction(name: "particleFragment") else {
            throw MetalSceneRendererError.shaderFunctionMissing("background/layer/particle")
        }

        // Background pipeline
        let bgDesc = MTLRenderPipelineDescriptor()
        bgDesc.label = "MacPaper.BackgroundPipeline"
        bgDesc.vertexFunction = bgVert
        bgDesc.fragmentFunction = bgFrag
        bgDesc.colorAttachments[0].pixelFormat = pixelFormat
        self.backgroundPipeline = try device.makeRenderPipelineState(descriptor: bgDesc)

        // Layer pipelines for each blend mode
        var pipelines: [SceneBlendMode: MTLRenderPipelineState] = [:]
        for mode in [SceneBlendMode.normal, .translucent, .additive, .multiply, .screen] {
            let desc = MTLRenderPipelineDescriptor()
            desc.label = "MacPaper.LayerPipeline.\(mode.rawValue)"
            desc.vertexFunction = layerVert
            desc.fragmentFunction = layerFrag
            if let att = desc.colorAttachments[0] {
                att.pixelFormat = pixelFormat
                switch mode {
                case .normal:
                    att.isBlendingEnabled = false
                case .translucent:
                    att.isBlendingEnabled = true
                    att.sourceRGBBlendFactor = .sourceAlpha
                    att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    att.rgbBlendOperation = .add
                    att.sourceAlphaBlendFactor = .one
                    att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                    att.alphaBlendOperation = .add
                case .additive:
                    att.isBlendingEnabled = true
                    att.sourceRGBBlendFactor = .sourceAlpha
                    att.destinationRGBBlendFactor = .one
                    att.rgbBlendOperation = .add
                    att.sourceAlphaBlendFactor = .zero
                    att.destinationAlphaBlendFactor = .one
                    att.alphaBlendOperation = .add
                case .multiply:
                    att.isBlendingEnabled = true
                    att.sourceRGBBlendFactor = .destinationColor
                    att.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    att.rgbBlendOperation = .add
                    att.sourceAlphaBlendFactor = .one
                    att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                    att.alphaBlendOperation = .add
                case .screen:
                    att.isBlendingEnabled = true
                    att.sourceRGBBlendFactor = .one
                    att.destinationRGBBlendFactor = .oneMinusSourceColor
                    att.rgbBlendOperation = .add
                    att.sourceAlphaBlendFactor = .one
                    att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                    att.alphaBlendOperation = .add
                }
            }
            pipelines[mode] = try device.makeRenderPipelineState(descriptor: desc)
        }
        self.layerPipelines = pipelines

        // Particle pipelines
        let partDesc = MTLRenderPipelineDescriptor()
        partDesc.label = "MacPaper.ParticlePipeline"
        partDesc.vertexFunction = partVert
        partDesc.fragmentFunction = partFrag
        if let att = partDesc.colorAttachments[0] {
            att.pixelFormat = pixelFormat
            att.isBlendingEnabled = true
            att.sourceRGBBlendFactor = .sourceAlpha
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.sourceAlphaBlendFactor = .one
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        self.particlePipeline = try device.makeRenderPipelineState(descriptor: partDesc)

        let partAddDesc = MTLRenderPipelineDescriptor()
        partAddDesc.label = "MacPaper.ParticleAdditivePipeline"
        partAddDesc.vertexFunction = partVert
        partAddDesc.fragmentFunction = partFrag
        if let att = partAddDesc.colorAttachments[0] {
            att.pixelFormat = pixelFormat
            att.isBlendingEnabled = true
            att.sourceRGBBlendFactor = .sourceAlpha
            att.destinationRGBBlendFactor = .one
            att.sourceAlphaBlendFactor = .zero
            att.destinationAlphaBlendFactor = .one
        }
        self.particleAdditivePipeline = try device.makeRenderPipelineState(descriptor: partAddDesc)

        // Triple-buffered uniform buffers in Unified Memory
        let layerStride = MemoryLayout<LayerUniforms>.stride
        let alignedLayerStride = (layerStride + 255) & ~255
        for i in 0..<Self.inFlightCount {
            if let bgBuf = device.makeBuffer(length: MemoryLayout<BackgroundUniforms>.stride, options: [.storageModeShared]) {
                bgBuf.label = "MacPaper.BGUniform.\(i)"
                bgUniformBuffers.append(bgBuf)
            }
            if let layerBuf = device.makeBuffer(length: alignedLayerStride * self.maxLayersPerFrame, options: [.storageModeShared]) {
                layerBuf.label = "MacPaper.LayerUniform.\(i)"
                layerUniformBuffers.append(layerBuf)
            }
            if let partBuf = device.makeBuffer(length: MemoryLayout<ParticleGlobalUniforms>.stride, options: [.storageModeShared]) {
                partBuf.label = "MacPaper.ParticleGlobal.\(i)"
                particleGlobalBuffers.append(partBuf)
            }
        }

        // Formatters
        let f24 = DateFormatter()
        f24.dateFormat = "HH:mm"
        self.clockFormatter24 = f24

        let f12 = DateFormatter()
        f12.dateFormat = "h:mm a"
        self.clockFormatter12 = f12

        let f24s = DateFormatter()
        f24s.dateFormat = "HH:mm:ss"
        self.clockFormatter24Sec = f24s

        let f12s = DateFormatter()
        f12s.dateFormat = "h:mm:ss a"
        self.clockFormatter12Sec = f12s

        super.init()

        // Initialize particle pools up front
        var seed: UInt64 = 0x517C_C1B7_2722_0A95
        for layer in document.layers {
            if let pDef = layer.particleSystem {
                seed &+= 0x9E37_79B9_7F4A_7C15
                particleSystems[layer.id] = ParticleSystem(device: device, definition: pDef, seed: seed)
            }
        }

        // Load embedded scene sound tracks (sounds/*.mp3) for BGM playback
        for track in document.soundTracks {
            if let audioData = document.readAsset(path: track.path) {
                let ext = URL(fileURLWithPath: track.path).pathExtension
                if let player = SceneAudioPlayer(
                    data: audioData,
                    fileExtension: ext,
                    volume: track.volume,
                    loop: track.loop,
                    startSilent: track.startSilent
                ) {
                    player.updateAudio(masterVolume: masterVolume, muted: isMuted, paused: isPaused)
                    audioPlayers.append(player)
                }
            }
        }
    }

    public func attach(to mtkView: MTKView) {
        mtkView.device = device
        mtkView.colorPixelFormat = pixelFormat
        mtkView.framebufferOnly = true
        mtkView.clearColor = MTLClearColor(
            red: Double(document.camera.clearColor.x),
            green: Double(document.camera.clearColor.y),
            blue: Double(document.camera.clearColor.z),
            alpha: 1.0
        )
        let scale = mtkView.window?.screen?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        self.drawableScale = max(1.0, scale)
        mtkView.layer?.contentsScale = self.drawableScale
        if mtkView.bounds.width > 0 && mtkView.bounds.height > 0 {
            mtkView.drawableSize = CGSize(
                width: mtkView.bounds.width * self.drawableScale,
                height: mtkView.bounds.height * self.drawableScale
            )
        }
        mtkView.isPaused = isPaused
        mtkView.enableSetNeedsDisplay = false
        mtkView.delegate = self
        self.attachedView = mtkView
    }

    // MARK: - Public Controls

    public func setPaused(_ paused: Bool) {
        self.isPaused = paused
        attachedView?.isPaused = paused
        textureCache.setPaused(paused)
        syncAudioPlayers()
        if !paused {
            lastFrameTimestamp = CACurrentMediaTime()
        } else {
            currentFPS = 0
        }
    }

    public func setVolume(_ volume: Double) {
        self.masterVolume = min(max(volume, 0), 1)
        syncAudioPlayers()
    }

    public func setMuted(_ muted: Bool) {
        self.isMuted = muted
        syncAudioPlayers()
    }

    public func updateDrawableScale(_ scale: CGFloat, size: CGSize) {
        let safeScale = max(1.0, scale)
        self.drawableScale = safeScale
        guard let view = attachedView else { return }
        view.layer?.contentsScale = safeScale
        if size.width > 0 && size.height > 0 {
            view.drawableSize = CGSize(width: size.width * safeScale, height: size.height * safeScale)
        }
    }

    private func syncAudioPlayers() {
        for player in audioPlayers {
            player.updateAudio(masterVolume: masterVolume, muted: isMuted, paused: isPaused || isTornDown)
        }
    }

    public func setFPSLimit(_ fps: Int) {
        let clamped = max(1, min(fps, 120))
        attachedView?.preferredFramesPerSecond = clamped
    }

    public func setFillMode(_ mode: FillMode) {
        self.fillMode = mode
    }

    public func setColorAdjustments(brightness: Double, contrast: Double, saturation: Double) {
        self.brightness = Float(brightness)
        self.contrast = Float(contrast)
        self.saturation = Float(saturation)
    }

    public func applyProperties(_ properties: [String: WallpaperPropertyValue]) {
        for (k, v) in properties {
            self.properties[k] = v
        }
    }

    /// Expects normalized screen coordinates in `[0, 1] x [0, 1]`.
    public func updateMouseLocation(normalized: CGPoint) {
        let x = Float(min(max(normalized.x, 0), 1)) * 2.0 - 1.0
        let y = Float(min(max(normalized.y, 0), 1)) * 2.0 - 1.0
        targetMouse = SIMD2<Float>(x, y)
    }

    public func teardown() {
        isTornDown = true
        isPaused = true
        attachedView?.isPaused = true
        attachedView?.delegate = nil
        for player in audioPlayers {
            player.teardown()
        }
        audioPlayers.removeAll()
        textureCache.teardown()
        particleSystems.removeAll()
    }

    // MARK: - MTKViewDelegate

    public func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if let screenScale = view.window?.screen?.backingScaleFactor, screenScale >= 1.0 {
            self.drawableScale = screenScale
        }
    }

    public func draw(in view: MTKView) {
        guard !isPaused, !isTornDown else { return }
        if let screenScale = view.window?.screen?.backingScaleFactor,
           abs(screenScale - drawableScale) > 0.01 {
            updateDrawableScale(screenScale, size: view.bounds.size)
        }
        guard let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor else {
            return
        }

        // Prevent uniform-buffer overwrite and semaphore inflation on GPU stall
        guard frameSemaphore.wait(timeout: .now() + .milliseconds(50)) == .success else {
            return
        }

        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            frameSemaphore.signal()
            return
        }
        commandBuffer.label = "MacPaper.SceneFrame"

        let dt = advanceClockAndFPS()
        let viewportSize = view.drawableSize
        encodeScene(
            into: commandBuffer,
            renderPassDescriptor: renderPass,
            viewportSize: viewportSize,
            dt: dt,
            slotIndex: frameSlotIndex
        )

        frameSlotIndex = (frameSlotIndex + 1) % Self.inFlightCount

        let sem = frameSemaphore
        commandBuffer.addCompletedHandler { _ in
            sem.signal()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - Offscreen Rendering (Snapshots & Unit Tests)

    public func renderOffscreenFrame(size: CGSize) -> NSImage? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        guard let rgbaData = renderOffscreenRGBA(width: width, height: height) else {
            return nil
        }

        let bytesPerRow = width * 4
        guard let provider = CGDataProvider(data: rgbaData as CFData),
              let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
              ) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: width, height: height))
    }

    /// Renders a single frame offscreen into an RGBA8888 `Data` buffer (`width * height * 4` bytes).
    public func renderOffscreenRGBA(width: Int, height: Int, advanceSeconds: Float = 0.016) -> Data? {
        guard width > 0 && height > 0 else { return nil }
        guard let commandBuffer = commandQueue.makeCommandBuffer() else { return nil }

        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        texDesc.usage = [.renderTarget, .shaderRead]
        texDesc.storageMode = .shared
        guard let offscreenTex = device.makeTexture(descriptor: texDesc) else { return nil }

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = offscreenTex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(document.camera.clearColor.x),
            green: Double(document.camera.clearColor.y),
            blue: Double(document.camera.clearColor.z),
            alpha: 1.0
        )

        elapsedTime += Double(advanceSeconds)
        encodeScene(
            into: commandBuffer,
            renderPassDescriptor: rpd,
            viewportSize: CGSize(width: width, height: height),
            dt: advanceSeconds,
            slotIndex: 0
        )

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        let bytesPerRow = width * 4
        var raw = Data(count: height * bytesPerRow)
        raw.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            offscreenTex.getBytes(
                base,
                bytesPerRow: bytesPerRow,
                from: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0
            )
        }

        // Convert BGRA -> RGBA when pixelFormat is bgra8Unorm
        if pixelFormat == .bgra8Unorm {
            raw.withUnsafeMutableBytes { ptr in
                guard let bytes = ptr.bindMemory(to: UInt8.self).baseAddress else { return }
                let count = width * height
                for i in 0..<count {
                    let idx = i * 4
                    let b = bytes[idx]
                    bytes[idx] = bytes[idx + 2]
                    bytes[idx + 2] = b
                }
            }
        }
        return raw
    }

    // MARK: - Core Scene Encoding

    private func encodeScene(
        into commandBuffer: MTLCommandBuffer,
        renderPassDescriptor: MTLRenderPassDescriptor,
        viewportSize: CGSize,
        dt: Float,
        slotIndex: Int
    ) {
        guard slotIndex < bgUniformBuffers.count,
              slotIndex < layerUniformBuffers.count,
              slotIndex < particleGlobalBuffers.count,
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
            return
        }
        encoder.label = "MacPaper.ScenePass"

        let vw = max(Float(viewportSize.width), 1)
        let vh = max(Float(viewportSize.height), 1)
        let viewAspect = vw / vh
        let orthoW = max(document.camera.orthoWidth, 1)
        let orthoH = max(document.camera.orthoHeight, 1)
        let fitScale = computeProjectionScale(orthoW: orthoW, orthoH: orthoH, viewW: vw, viewH: vh)

        // Smooth mouse parallax
        let lerpRate = min(1.0, dt / max(document.camera.parallaxDelay, 0.04))
        smoothedMouse = smoothedMouse + (targetMouse - smoothedMouse) * lerpRate
        let parallaxStrength = document.camera.parallaxEnabled
            ? document.camera.parallaxAmount.resolve(using: properties) * document.camera.parallaxMouseInfluence
            : 0

        let colorAdj = SIMD4<Float>(brightness, contrast, saturation, viewAspect)
        let t = Float(elapsedTime)

        // 1. Background Pass
        var bgUniform = BackgroundUniforms(
            clearColor: SIMD4<Float>(document.camera.clearColor, t),
            colorAdjust: colorAdj,
            parallax: SIMD4<Float>(smoothedMouse.x * parallaxStrength, smoothedMouse.y * parallaxStrength, 0, 0)
        )
        memcpy(bgUniformBuffers[slotIndex].contents(), &bgUniform, MemoryLayout<BackgroundUniforms>.stride)
        encoder.setRenderPipelineState(backgroundPipeline)
        encoder.setFragmentBuffer(bgUniformBuffers[slotIndex], offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

        // 2. Layers & Particles
        let alignedLayerStride = (MemoryLayout<LayerUniforms>.stride + 255) & ~255
        let layerBuffer = layerUniformBuffers[slotIndex]
        let particleGlobalBuf = particleGlobalBuffers[slotIndex]
        var pGlobal = ParticleGlobalUniforms(colorAdjust: colorAdj)
        memcpy(particleGlobalBuf.contents(), &pGlobal, MemoryLayout<ParticleGlobalUniforms>.stride)

        var layerUniformSlot = 0
        for layer in document.layers {
            guard layer.visible.resolve(using: properties) else { continue }

            let parallaxShift = SIMD2<Float>(
                smoothedMouse.x * layer.parallaxDepth.x * parallaxStrength * 64.0,
                smoothedMouse.y * layer.parallaxDepth.y * parallaxStrength * 64.0
            )

            // Particle Layer
            if layer.kind == .particle, let system = particleSystems[layer.id], let instBuf = system.instanceBuffer {
                let density = resolveParticleDensity(for: system.definition)
                let speed = resolveGlobalSpeed(for: system.definition.speed)
                let pColor = system.definition.color.resolve(using: properties)

                let resolvedParticleTex = system.definition.texturePath
                    .flatMap { textureCache.texture(forPath: $0, in: document) }
                let usingFallbackParticleTex = (resolvedParticleTex == nil)

                system.update(
                    dt: dt,
                    orthoWidth: orthoW,
                    orthoHeight: orthoH,
                    parallaxOffset: parallaxShift,
                    densityScale: density,
                    speedScale: speed,
                    baseColor: pColor,
                    maxSizeOverride: usingFallbackParticleTex ? 48.0 : nil,
                    alphaScale: usingFallbackParticleTex ? 0.35 : 1.0
                )

                if system.activeCount > 0 {
                    let tex = resolvedParticleTex
                        ?? textureCache.defaultParticleTexture
                        ?? textureCache.fallbackWhiteTexture

                    encoder.setRenderPipelineState(system.definition.additive ? particleAdditivePipeline : particlePipeline)
                    encoder.setVertexBuffer(instBuf, offset: 0, index: 0)
                    encoder.setFragmentBuffer(particleGlobalBuf, offset: 0, index: 1)
                    if let tex {
                        encoder.setFragmentTexture(tex, index: 0)
                    }
                    if let sampler = linearClampSampler {
                        encoder.setFragmentSamplerState(sampler, index: 0)
                    }
                    encoder.drawPrimitives(
                        type: .triangleStrip,
                        vertexStart: 0,
                        vertexCount: 4,
                        instanceCount: system.activeCount
                    )
                }
                continue
            }

            // Skip sound-only helper layers and zero-scale solid helper objects
            if !layer.soundTracks.isEmpty { continue }
            if layer.kind == .solid && (layer.scale.x == 0 || layer.scale.y == 0) { continue }

            // Text / Image / Model / Solid Layer
            guard layerUniformSlot < maxLayersPerFrame else { continue }

            var texInfo: CachedTextureInfo?
            var texture: MTLTexture?
            var isSolid = false
            if layer.kind == .text, let textDef = layer.textDefinition {
                let displayText = resolveText(textDef)
                let textColor = textDef.color.resolve(using: properties)
                texture = textureCache.textureForText(
                    layerID: layer.id,
                    text: displayText,
                    fontName: textDef.fontName,
                    fontSize: CGFloat(textDef.fontSize),
                    color: textColor,
                    canvasSize: CGSize(width: CGFloat(max(layer.size.x, 300)), height: CGFloat(max(layer.size.y, 140)))
                )
            } else if layer.kind == .solid {
                isSolid = true
                texture = textureCache.fallbackWhiteTexture
            } else if let texPath = layer.texturePath {
                texInfo = textureCache.textureInfo(forPath: texPath, in: document)
                texture = texInfo?.texture
            }

            guard let boundTexture = texture ?? textureCache.fallbackWhiteTexture else { continue }

            // Resolve optional effect mask texture (e.g. masks/waterwaves_mask_*.tex) preserving mask uvScale
            let maskPath = layer.effects.first(where: { $0.maskTexturePath != nil && $0.visible.resolve(using: properties) })?.maskTexturePath
            let maskTexInfo = maskPath.flatMap { textureCache.textureInfo(forPath: $0, in: document) }

            let uvScale = texInfo?.uvScale ?? SIMD2<Float>(1, 1)
            let maskUVScale = maskTexInfo?.uvScale ?? SIMD2<Float>(1, 1)
            let spriteUVRect = resolveSpriteUVRect(for: texInfo, time: t)

            let uniforms = buildLayerUniforms(
                layer: layer,
                orthoW: orthoW,
                orthoH: orthoH,
                fitScale: fitScale,
                viewAspect: viewAspect,
                parallaxShift: parallaxShift,
                time: t,
                isSolid: isSolid,
                colorAdjust: colorAdj,
                uvScale: uvScale,
                maskUVScale: maskUVScale,
                spriteUVRect: spriteUVRect,
                hasMask: maskTexInfo != nil
            )

            let offset = layerUniformSlot * alignedLayerStride
            let dst = layerBuffer.contents().advanced(by: offset)
            var uCopy = uniforms
            memcpy(dst, &uCopy, MemoryLayout<LayerUniforms>.stride)

            let pipeline = layerPipelines[layer.blendMode] ?? layerPipelines[.translucent]!
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(layerBuffer, offset: offset, index: 0)
            encoder.setFragmentBuffer(layerBuffer, offset: offset, index: 0)
            encoder.setFragmentTexture(boundTexture, index: 0)
            if let maskTex = maskTexInfo?.texture ?? textureCache.fallbackWhiteTexture {
                encoder.setFragmentTexture(maskTex, index: 1)
            }
            if let maskSamp = linearClampSampler {
                encoder.setFragmentSamplerState(maskSamp, index: 1)
            }

            let hasScroll = layer.effects.contains { $0.kind == .scroll && $0.visible.resolve(using: properties) }
            let wantsNearest = (layer.kind == .text) || (texInfo?.flags.contains(.noInterpolation) == true)
            let wantsClamp = hasScroll ? false : (texInfo?.flags.contains(.clampUVs) ?? true)
            let selectedSampler: MTLSamplerState?
            if wantsNearest {
                selectedSampler = wantsClamp ? nearestClampSampler : nearestRepeatSampler
            } else {
                selectedSampler = wantsClamp ? linearClampSampler : linearRepeatSampler
            }
            if let sampler = selectedSampler {
                encoder.setFragmentSamplerState(sampler, index: 0)
            }
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            layerUniformSlot += 1
        }

        encoder.endEncoding()
    }

    private func resolveSpriteUVRect(for info: CachedTextureInfo?, time: Float) -> SIMD4<Float> {
        guard let info, let sheet = info.spriteSheet, !sheet.frames.isEmpty else {
            return SIMD4<Float>(0, 0, 1, 1)
        }
        let totalDuration = sheet.frames.reduce(Float(0)) { $0 + max($1.frameTime, 0.016) }
        guard totalDuration > 0 else {
            return SIMD4<Float>(0, 0, 1, 1)
        }
        var target = time.truncatingRemainder(dividingBy: totalDuration)
        var chosen = sheet.frames[0]
        for frame in sheet.frames {
            let dt = max(frame.frameTime, 0.016)
            if target <= dt {
                chosen = frame
                break
            }
            target -= dt
        }
        let invW = 1.0 / Float(max(info.textureWidth, 1))
        let invH = 1.0 / Float(max(info.textureHeight, 1))
        return SIMD4<Float>(chosen.x * invW, chosen.y * invH, chosen.width * invW, chosen.height * invH)
    }

    private func buildLayerUniforms(
        layer: SceneLayer,
        orthoW: Float,
        orthoH: Float,
        fitScale: SIMD2<Float>,
        viewAspect: Float,
        parallaxShift: SIMD2<Float>,
        time: Float,
        isSolid: Bool,
        colorAdjust: SIMD4<Float>,
        uvScale: SIMD2<Float>,
        maskUVScale: SIMD2<Float>,
        spriteUVRect: SIMD4<Float>,
        hasMask: Bool
    ) -> LayerUniforms {
        var u = LayerUniforms()

        let worldX = layer.origin.x + parallaxShift.x
        let worldY = layer.origin.y + parallaxShift.y
        let ndcCenterX = ((worldX / orthoW) * 2.0 - 1.0) * fitScale.x
        let ndcCenterY = ((worldY / orthoH) * 2.0 - 1.0) * fitScale.y
        let halfW = (layer.size.x * layer.scale.x * 0.5 / orthoW) * 2.0 * fitScale.x
        let halfH = (layer.size.y * layer.scale.y * 0.5 / orthoH) * 2.0 * fitScale.y

        u.positionAndSize = SIMD4<Float>(ndcCenterX, ndcCenterY, halfW, halfH)
        let alpha = max(0, min(1, layer.alpha.resolve(using: properties)))
        // Wallpaper Engine stores layer angles directly in radians
        let rotationRad = layer.angles.z
        u.rotationAndAlpha = SIMD4<Float>(rotationRad, alpha, time, viewAspect)

        let baseColor = layer.color.resolve(using: properties)
        u.color = SIMD4<Float>(baseColor, 0)
        u.godraysOrigin = SIMD4<Float>(0.5, 0.5, 0, isSolid ? 1 : 0)
        u.colorAdjust = SIMD4<Float>(colorAdjust.x, colorAdjust.y, colorAdjust.z, 0)
        u.uvScaleAndMask = SIMD4<Float>(uvScale.x, uvScale.y, 0, 0)
        u.spriteUVRect = spriteUVRect
        u.maskUVScaleAndGodrays = SIMD4<Float>(maskUVScale.x, maskUVScale.y, 0.65, 0.45)

        var pulseFactor: Float = 1.0
        var maskBits: UInt32 = 0
        var foliageUsesMask: UInt32 = 0
        for effect in layer.effects {
            guard effect.visible.resolve(using: properties) else { continue }
            let speed = effect.speed.resolve(using: properties)
            let strength = effect.strength.resolve(using: properties)
            let effectHasMask = hasMask && (effect.maskTexturePath != nil)

            switch effect.kind {
            case .scroll:
                if effectHasMask { maskBits |= (1 << 0) }
                u.scrollAndShake.x += effect.speedX * speed * time
                u.scrollAndShake.y += effect.speedY * speed * time
            case .shake:
                if effectHasMask { maskBits |= (1 << 1) }
                u.shakeAndPulse.x = strength
                u.shakeAndPulse.y = max(0.0, speed)
                u.shakeAndPulse.z = max(0.1, effect.frequency)
            case .waterwaves:
                if effectHasMask { maskBits |= (1 << 2) }
                u.waveParams.x = speed
                u.waveParams.y = effect.scale
                u.waveParams.z = strength
                u.waveExtra.x = effect.direction
                u.waveExtra.y = effect.exponent
            case .spin:
                if effectHasMask { maskBits |= (1 << 3) }
                u.uvScaleAndMask.z = speed
                u.effectParams.x = effect.center.x
                u.effectParams.y = effect.center.y
                u.effectParams.z = effect.radius
                u.waveExtra.z = effect.ratio
            case .twirl:
                if effectHasMask { maskBits |= (1 << 4) }
                u.uvScaleAndMask.w = effect.amount
                u.effectParams.x = effect.center.x
                u.effectParams.y = effect.center.y
                u.effectParams.z = effect.radius
                u.effectParams.w = speed
                u.waveExtra.w = effect.phase
            case .foliage:
                if effectHasMask {
                    maskBits |= (1 << 5)
                    foliageUsesMask = 1
                }
                u.waveParams.w = strength * 0.06
                u.foliageAndTint.x = speed
                u.foliageAndTint.y = effect.frequency
            case .pulse:
                if effectHasMask { maskBits |= (1 << 6) }
                let wave = 0.5 + 0.5 * sin(time * speed)
                pulseFactor *= effect.minAlpha + (effect.maxAlpha - effect.minAlpha) * wave
                if layer.blendMode == .normal || effect.maskTexturePath != nil {
                    u.shakeAndPulse.w = 1.0
                }
            case .tint:
                if effectHasMask { maskBits |= (1 << 7) }
                let tc = effect.color.resolve(using: properties)
                u.tintColor.x = tc.x
                u.tintColor.y = tc.y
                u.tintColor.z = tc.z
                u.foliageAndTint.z = strength
            case .godrays:
                if effectHasMask { maskBits |= (1 << 8) }
                let rc = effect.color.resolve(using: properties)
                u.tintColor.x = rc.x
                u.tintColor.y = rc.y
                u.tintColor.z = rc.z
                u.tintColor.w = speed
                u.color.w = strength
                u.godraysOrigin.x = effect.origin.x
                u.godraysOrigin.y = effect.origin.y
                u.godraysOrigin.z = 1.0
                u.maskUVScaleAndGodrays.z = effect.threshold
                u.maskUVScaleAndGodrays.w = effect.rayLength
            }
        }
        u.foliageAndTint.w = pulseFactor
        u.effectMaskBits = SIMD4<UInt32>(maskBits, hasMask ? 1 : 0, foliageUsesMask, 0)

        // Add subtle camera shake if enabled
        if document.camera.shakeEnabled && document.camera.shakeAmplitude > 0 {
            let amp = document.camera.shakeAmplitude * 0.01
            let spd = document.camera.shakeSpeed
            u.scrollAndShake.z += sin(time * 4.1 * spd) * amp
            u.scrollAndShake.w += cos(time * 3.7 * spd) * amp * 0.7
        }

        return u
    }

    private func computeProjectionScale(orthoW: Float, orthoH: Float, viewW: Float, viewH: Float) -> SIMD2<Float> {
        let sceneAspect = orthoW / orthoH
        let viewAspect = viewW / viewH
        switch fillMode {
        case .stretch:
            return SIMD2<Float>(1, 1)
        case .fill:
            if viewAspect > sceneAspect {
                return SIMD2<Float>(1, viewAspect / sceneAspect)
            } else {
                return SIMD2<Float>(sceneAspect / viewAspect, 1)
            }
        case .fit:
            if viewAspect > sceneAspect {
                return SIMD2<Float>(sceneAspect / viewAspect, 1)
            } else {
                return SIMD2<Float>(1, viewAspect / sceneAspect)
            }
        case .center:
            return SIMD2<Float>(orthoW / max(viewW, 1), orthoH / max(viewH, 1))
        }
    }

    private func resolveText(_ def: SceneTextDefinition) -> String {
        if def.isClock {
            let use24 = def.clockFormat24h.resolve(using: properties)
            let formatter: DateFormatter
            if use24 {
                formatter = def.showSeconds ? clockFormatter24Sec : clockFormatter24
            } else {
                formatter = def.showSeconds ? clockFormatter12Sec : clockFormatter12
            }
            let formatted = formatter.string(from: Date())
            if def.clockDelimiter != ":" {
                return formatted.replacingOccurrences(of: ":", with: def.clockDelimiter)
            }
            return formatted
        }
        return def.text.resolve(using: properties)
    }

    private func resolveParticleDensity(for def: SceneParticleDefinition) -> Float {
        if let key = def.rate.userKey, let val = properties[key]?.numberValue {
            return Float(val)
        }
        if let global = properties["particle_density"]?.numberValue {
            return Float(global)
        }
        return 1.0
    }

    private func resolveGlobalSpeed(for binding: PropertyBinding<Float>) -> Float {
        if let key = binding.userKey, let val = properties[key]?.numberValue {
            return Float(val)
        }
        if let global = properties["motion_speed"]?.numberValue {
            return Float(global)
        }
        return binding.defaultValue
    }

    private func advanceClockAndFPS() -> Float {
        let now = CACurrentMediaTime()
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = now
            return 1.0 / 60.0
        }
        let rawDT = max(0, now - lastFrameTimestamp)
        lastFrameTimestamp = now
        let clampedDT = min(rawDT, 0.1)
        elapsedTime += clampedDT

        fpsAccumulatorTime += rawDT
        fpsFrameCount += 1
        if fpsAccumulatorTime >= 0.5 {
            currentFPS = Double(fpsFrameCount) / fpsAccumulatorTime
            fpsAccumulatorTime = 0
            fpsFrameCount = 0
        }
        return Float(clampedDT)
    }

    deinit {
        teardown()
    }
}
