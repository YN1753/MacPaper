import Foundation
import Metal
import simd

/// Zero-allocation-per-frame particle pool backed by a shared `MTLBuffer`
/// for single draw-call instanced rendering on Apple Silicon Unified Memory.
public final class ParticleSystem {
    private struct ParticleState {
        var position: SIMD2<Float> = .zero
        var velocity: SIMD2<Float> = .zero
        var age: Float = 0
        var lifetime: Float = 1
        var size: Float = 12
        var rotation: Float = 0
        var angularVelocity: Float = 0
        var colorMix: Float = 0
        var phase: Float = 0
        var alive: Bool = false
    }

    public let definition: SceneParticleDefinition
    public let instanceBuffer: MTLBuffer?
    public let maxCount: Int
    public private(set) var activeCount: Int = 0

    private var pool: ContiguousArray<ParticleState>
    private var spawnAccumulator: Float = 0
    private var rngState: UInt64
    private var elapsed: Float = 0

    public init(device: MTLDevice, definition: SceneParticleDefinition, seed: UInt64 = 0x9E37_79B9_7F4A_7C15) {
        self.definition = definition
        self.maxCount = max(1, min(definition.maxCount, 4096))
        self.pool = ContiguousArray<ParticleState>(repeating: ParticleState(), count: self.maxCount)
        self.rngState = seed == 0 ? 1 : seed

        let byteCount = MemoryLayout<ParticleInstanceUniform>.stride * self.maxCount
        self.instanceBuffer = device.makeBuffer(length: byteCount, options: [.storageModeShared])
        self.instanceBuffer?.label = "MacPaper.ParticleInstances"

        // Pre-warm particles so frame 0 is already rich and animated
        let initialCount = max(4, min(self.maxCount, Int(Float(self.maxCount) * 0.72)))
        for i in 0..<initialCount {
            spawnParticle(at: i, prewarmed: true)
        }
        self.activeCount = initialCount
    }

    /// Updates simulation in-place with zero heap allocations and writes visible instances into `instanceBuffer`.
    public func update(
        dt: Float,
        orthoWidth: Float,
        orthoHeight: Float,
        parallaxOffset: SIMD2<Float>,
        densityScale: Float,
        speedScale: Float,
        baseColor: SIMD3<Float>,
        maxSizeOverride: Float? = nil,
        alphaScale: Float = 1.0,
        rateOverride: Float? = nil,
        emitterScale: SIMD2<Float> = SIMD2<Float>(1, 1)
    ) {
        guard let buffer = instanceBuffer else {
            activeCount = 0
            return
        }

        let safeDT = min(max(dt, 0), 0.05)
        elapsed += safeDT

        let clampedDensity = max(0, min(densityScale, 2.0))
        let targetCap = max(0, min(maxCount, Int(Float(maxCount) * clampedDensity)))
        if targetCap == 0 {
            activeCount = 0
            return
        }

        let effectiveSpeed = max(0.05, speedScale)
        let baseRate = rateOverride ?? definition.rate.defaultValue
        let rate = max(0, baseRate * clampedDensity)
        spawnAccumulator += rate * safeDT

        let safeScale = SIMD2<Float>(max(abs(emitterScale.x), 0.05), max(abs(emitterScale.y), 0.05))
        let pointer = buffer.contents().bindMemory(to: ParticleInstanceUniform.self, capacity: maxCount)
        let invHalfW = 2.0 / max(orthoWidth, 1)
        let invHalfH = 2.0 / max(orthoHeight, 1)
        let dragFactor = max(0, 1.0 - definition.drag * safeDT)
        let isRopeTrail = definition.isRopeTrail

        var aliveNow = 0
        var written = 0

        pool.withUnsafeMutableBufferPointer { states in
            for i in 0..<maxCount {
                if !states[i].alive {
                    if spawnAccumulator >= 1.0 && aliveNow < targetCap {
                        states[i] = makeParticleState(prewarmed: false, emitterScale: safeScale)
                        spawnAccumulator -= 1.0
                    } else {
                        continue
                    }
                }

                states[i].age += safeDT * effectiveSpeed
                if states[i].age >= states[i].lifetime || aliveNow >= targetCap {
                    states[i].alive = false
                    continue
                }

                let turbX = sin(elapsed * 1.15 + states[i].phase) * definition.turbulence
                let turbY = cos(elapsed * 0.92 + states[i].phase * 1.3) * definition.turbulence * 0.7
                states[i].velocity.x += (definition.gravity.x + turbX) * safeDT
                states[i].velocity.y += (definition.gravity.y + turbY) * safeDT
                states[i].velocity *= dragFactor
                states[i].position += states[i].velocity * safeDT * effectiveSpeed
                states[i].rotation += states[i].angularVelocity * safeDT

                // Wrap gently around scene edges so density remains steady
                if states[i].position.x < -80 { states[i].position.x += orthoWidth + 160 }
                if states[i].position.x > orthoWidth + 80 { states[i].position.x -= orthoWidth + 160 }
                if states[i].position.y < -80 { states[i].position.y += orthoHeight + 160 }
                if states[i].position.y > orthoHeight + 80 { states[i].position.y -= orthoHeight + 160 }

                let t = states[i].age / states[i].lifetime
                let fadeIn = smoothstep01(t / 0.22)
                let fadeOut = 1.0 - smoothstep01((t - 0.68) / 0.32)
                let envelope = fadeIn * fadeOut
                let alpha = (definition.startAlpha + (definition.endAlpha - definition.startAlpha) * envelope) * alphaScale

                let mixFactor = states[i].colorMix
                let color = baseColor * (1.0 - mixFactor) + definition.secondaryColor * mixFactor

                let effectiveSize = maxSizeOverride.map { min(states[i].size, $0) } ?? states[i].size
                let ndcX = (states[i].position.x + parallaxOffset.x) * invHalfW - 1.0
                let ndcY = (states[i].position.y + parallaxOffset.y) * invHalfH - 1.0

                let halfSizeNDCX: Float
                let halfSizeNDCY: Float
                let drawRotation: Float
                if isRopeTrail {
                    let speedMag = hypot(states[i].velocity.x, states[i].velocity.y)
                    let stretch = min(max(speedMag / 40.0, 2.5), 6.0)
                    halfSizeNDCX = effectiveSize * 0.5 * stretch * invHalfW
                    halfSizeNDCY = effectiveSize * 0.22 * invHalfH
                    drawRotation = atan2(states[i].velocity.y, states[i].velocity.x)
                } else {
                    halfSizeNDCX = effectiveSize * 0.5 * invHalfW
                    halfSizeNDCY = effectiveSize * 0.5 * invHalfH
                    drawRotation = states[i].rotation
                }

                pointer[written] = ParticleInstanceUniform(
                    positionAndSize: SIMD4<Float>(ndcX, ndcY, halfSizeNDCX, halfSizeNDCY),
                    color: SIMD4<Float>(color.x, color.y, color.z, alpha),
                    params: SIMD4<Float>(drawRotation, isRopeTrail ? 0.45 : 0.85, t, 0)
                )
                written += 1
                aliveNow += 1
            }
        }

        if spawnAccumulator > 4.0 {
            spawnAccumulator = 4.0
        }
        activeCount = written
    }

    private func spawnParticle(at index: Int, prewarmed: Bool) {
        pool[index] = makeParticleState(prewarmed: prewarmed, emitterScale: SIMD2<Float>(1, 1))
    }

    private func makeParticleState(prewarmed: Bool, emitterScale: SIMD2<Float>) -> ParticleState {
        let rx = nextFloat() - 0.5
        let ry = nextFloat() - 0.5
        let lifeVar = (nextFloat() - 0.5) * 2.0 * definition.lifetimeVariance
        let lifetime = max(0.5, definition.lifetime + lifeVar)
        let sizeScale = 1.0 + (nextFloat() - 0.5) * 2.0 * definition.sizeVariance
        let size = max(2.0, definition.size * sizeScale)
        let speedJitter = 0.65 + nextFloat() * 0.7

        return ParticleState(
            position: SIMD2<Float>(
                definition.origin.x + rx * definition.spread.x * emitterScale.x,
                definition.origin.y + ry * definition.spread.y * emitterScale.y
            ),
            velocity: SIMD2<Float>(
                definition.velocity.x * speedJitter + (nextFloat() - 0.5) * 24.0,
                definition.velocity.y * speedJitter + (nextFloat() - 0.5) * 16.0
            ),
            age: prewarmed ? nextFloat() * lifetime : 0,
            lifetime: lifetime,
            size: size,
            rotation: nextFloat() * .pi * 2.0,
            angularVelocity: (nextFloat() - 0.5) * 0.5,
            colorMix: nextFloat(),
            phase: nextFloat() * .pi * 2.0,
            alive: true
        )
    }

    @inline(__always)
    private func nextFloat() -> Float {
        // SplitMix64 fast deterministic PRNG (zero allocation)
        var z = rngState &+ 0x9E37_79B9_7F4A_7C15
        rngState = z
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        let top24 = (z ^ (z >> 31)) >> 40
        return Float(top24) / Float(1 << 24)
    }

    @inline(__always)
    private func smoothstep01(_ x: Float) -> Float {
        let t = min(max(x, 0), 1)
        return t * t * (3.0 - 2.0 * t)
    }
}
