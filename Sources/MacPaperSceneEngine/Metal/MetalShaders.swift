import Foundation
import Metal
import simd

/// Uniform block shared with the background shader (64 bytes, 16-byte aligned).
public struct BackgroundUniforms {
    public var clearColor: SIMD4<Float>       // rgb = clear color, w = time
    public var colorAdjust: SIMD4<Float>      // x = brightness, y = contrast, z = saturation, w = aspect
    public var parallax: SIMD4<Float>         // xy = normalized mouse parallax (-1..1), zw = reserved

    public init(
        clearColor: SIMD4<Float> = SIMD4<Float>(0.02, 0.03, 0.07, 0),
        colorAdjust: SIMD4<Float> = SIMD4<Float>(0, 1, 1, 16.0 / 9.0),
        parallax: SIMD4<Float> = .zero
    ) {
        self.clearColor = clearColor
        self.colorAdjust = colorAdjust
        self.parallax = parallax
    }
}

/// Uniform block shared with the layer quad shader (304 bytes, 16-byte aligned).
public struct LayerUniforms {
    public var positionAndSize: SIMD4<Float>      // xy = center (NDC), zw = half-size (NDC)
    public var rotationAndAlpha: SIMD4<Float>     // x = rotation rad, y = alpha, z = time, w = aspect
    public var color: SIMD4<Float>                // rgb = multiplier color, w = godraysIntensity
    public var scrollAndShake: SIMD4<Float>       // xy = scroll UV offset, zw = camera shake offset (NDC)
    public var waveParams: SIMD4<Float>           // x = waterwave speed, y = scale, z = strength, w = foliageStrength
    public var foliageAndTint: SIMD4<Float>       // x = foliageSpeed, y = foliageFreq, z = tintStrength, w = pulseFactor
    public var tintColor: SIMD4<Float>            // rgb = tint color, w = godraysSpeed
    public var godraysOrigin: SIMD4<Float>        // xy = origin UV, z = godraysEnabled, w = isSolid
    public var colorAdjust: SIMD4<Float>          // x = brightness, y = contrast, z = saturation, w = reserved
    public var uvScaleAndMask: SIMD4<Float>       // xy = imgW/texW, imgH/texH, z = spinSpeed, w = twirlAmount
    public var effectParams: SIMD4<Float>         // xy = effectCenter UV, z = effectRadius, w = twirlSpeed
    public var waveExtra: SIMD4<Float>            // x = waveDirection, y = waveExponent, z = effectRatio, w = effectPhase
    public var spriteUVRect: SIMD4<Float>         // xy = offset, zw = size
    public var maskUVScaleAndGodrays: SIMD4<Float> // xy = maskUVScale, z = godraysThreshold, w = godraysLength
    public var shakeAndPulse: SIMD4<Float>        // x = shakeStrength, y = shakeSpeed, z = shakeFreq, w = pulseMode (0=alpha, 1=brightness)
    public var effectMaskBits: SIMD4<UInt32>      // x = primary masked-effect bitmask, y = hasMaskFlag, z = foliageUsesMask, w = hasSecondaryMaskFlag
    public var waterflowParams: SIMD4<Float>      // x = speed, y = strength, z = phaseScale, w = hasPhaseTex (0/1)
    public var foliageExtra: SIMD4<Float>         // x = power, y = ratio, z = phase, w = scrollDirection
    public var secondaryMaskParams: SIMD4<Float>  // xy = secondaryMaskUVScale, z = secondaryMaskBitmask(float), w = reserved

    public init() {
        self.positionAndSize = SIMD4<Float>(0, 0, 1, 1)
        self.rotationAndAlpha = SIMD4<Float>(0, 1, 0, 16.0 / 9.0)
        self.color = SIMD4<Float>(1, 1, 1, 0)
        self.scrollAndShake = .zero
        self.waveParams = .zero
        self.foliageAndTint = SIMD4<Float>(0, 1, 0, 1)
        self.tintColor = SIMD4<Float>(1, 1, 1, 0)
        self.godraysOrigin = SIMD4<Float>(0.5, 0.5, 0, 0)
        self.colorAdjust = SIMD4<Float>(0, 1, 1, 0)
        self.uvScaleAndMask = SIMD4<Float>(1, 1, 0, 0)
        self.effectParams = SIMD4<Float>(0.5, 0.5, 0.5, 0)
        self.waveExtra = SIMD4<Float>(0, 1, 1, 0)
        self.spriteUVRect = SIMD4<Float>(0, 0, 1, 1)
        self.maskUVScaleAndGodrays = SIMD4<Float>(1, 1, 0.65, 0.45)
        self.shakeAndPulse = SIMD4<Float>(0, 1, 1, 0)
        self.effectMaskBits = .zero
        self.waterflowParams = .zero
        self.foliageExtra = SIMD4<Float>(1, 1, 0, 0)
        self.secondaryMaskParams = SIMD4<Float>(1, 1, 0, 0)
    }
}

/// Per-instance uniform for single-draw-call particle rendering (48 bytes).
public struct ParticleInstanceUniform {
    public var positionAndSize: SIMD4<Float>  // xy = center (NDC), z = halfWidth (NDC), w = halfHeight (NDC)
    public var color: SIMD4<Float>            // rgba
    public var params: SIMD4<Float>           // x = rotation rad, y = softness, z = lifeProgress, w = unused

    public init(
        positionAndSize: SIMD4<Float> = .zero,
        color: SIMD4<Float> = .zero,
        params: SIMD4<Float> = .zero
    ) {
        self.positionAndSize = positionAndSize
        self.color = color
        self.params = params
    }
}

/// Global particle pass uniforms (16 bytes).
public struct ParticleGlobalUniforms {
    public var colorAdjust: SIMD4<Float>      // x = brightness, y = contrast, z = saturation, w = unused

    public init(colorAdjust: SIMD4<Float> = SIMD4<Float>(0, 1, 1, 0)) {
        self.colorAdjust = colorAdjust
    }
}

/// Embedded MSL 3.0 shaders compiled at runtime via `MTLDevice.makeLibrary(source:options:)`.
/// Avoids any dependency on the Xcode `xcrun metal` CLI tool.
public enum MetalShaders {
    public static func compileLibrary(device: MTLDevice) throws -> MTLLibrary {
        let options = MTLCompileOptions()
        if #available(macOS 15.0, *) {
            options.mathMode = .fast
        } else {
            options.fastMathEnabled = true
        }
        options.languageVersion = .version3_0
        return try device.makeLibrary(source: source, options: options)
    }

    public static let source: String = #"""
    #include <metal_stdlib>
    using namespace metal;

    struct BackgroundUniforms {
        float4 clearColor;   // rgb = clear color, w = time
        float4 colorAdjust;  // x = brightness, y = contrast, z = saturation, w = aspect
        float4 parallax;     // xy = normalized parallax (-1..1), zw = reserved
    };

    struct LayerUniforms {
        float4 positionAndSize;       // xy = center (NDC), zw = half-size (NDC)
        float4 rotationAndAlpha;      // x = rotation rad, y = alpha, z = time, w = aspect
        float4 color;                 // rgb = multiply color, w = godraysIntensity
        float4 scrollAndShake;        // xy = scroll UV offset, zw = camera shake offset (NDC)
        float4 waveParams;            // x = waterwave speed, y = scale, z = strength, w = foliageStrength
        float4 foliageAndTint;        // x = foliageSpeed, y = foliageFreq, z = tintStrength, w = pulseFactor
        float4 tintColor;             // rgb = tint color, w = godraysSpeed
        float4 godraysOrigin;         // xy = origin UV, z = godraysEnabled, w = isSolid
        float4 colorAdjust;           // x = brightness, y = contrast, z = saturation, w = reserved
        float4 uvScaleAndMask;        // xy = imgW/texW, imgH/texH, z = spinSpeed, w = twirlAmount
        float4 effectParams;          // xy = effectCenter UV, z = effectRadius, w = twirlSpeed
        float4 waveExtra;             // x = waveDirection, y = waveExponent, z = effectRatio, w = effectPhase
        float4 spriteUVRect;          // xy = offset, zw = size
        float4 maskUVScaleAndGodrays; // xy = maskUVScale, z = godraysThreshold, w = godraysLength
        float4 shakeAndPulse;         // x = shakeStrength, y = shakeSpeed, z = shakeFreq, w = pulseMode
        uint4 effectMaskBits;         // x = primary mask bitmask, y = hasMaskFlag, z = foliageUsesMask, w = hasSecondaryMaskFlag
        float4 waterflowParams;       // x = speed, y = strength, z = phaseScale, w = hasPhaseTex
        float4 foliageExtra;          // x = power, y = ratio, z = phase, w = scrollDirection
        float4 secondaryMaskParams;   // xy = secondaryMaskUVScale, z = secondaryMaskBitmask(float), w = reserved
    };

    struct ParticleInstance {
        float4 positionAndSize;   // xy = center (NDC), z = halfW (NDC), w = halfH (NDC)
        float4 color;             // rgba
        float4 params;            // x = rotation rad, y = softness, z = lifeProgress, w = unused
    };

    struct ParticleGlobalUniforms {
        float4 colorAdjust;       // x = brightness, y = contrast, z = saturation, w = unused
    };

    static inline float3 srgbToLinear(float3 c) {
        float3 lo = c / 12.92;
        float3 hi = pow(max((c + 0.055) / 1.055, float3(0.0)), float3(2.4));
        return select(lo, hi, c > 0.04045);
    }

    static inline float3 linearToSrgb(float3 c) {
        float3 lo = c * 12.92;
        float3 hi = 1.055 * pow(max(c, float3(0.0)), float3(1.0 / 2.4)) - 0.055;
        return select(lo, hi, c > 0.0031308);
    }

    static inline float interleavedGradientNoise(float2 p) {
        return fract(52.9829189 * fract(dot(p, float2(0.06711056, 0.00583715))));
    }

    static inline float3 applyColorGrading(float3 rgb, float4 adjust) {
        float brightness = adjust.x;
        float contrast = adjust.y;
        float saturation = adjust.z;
        // Exact identity fast-path when adjustments are neutral
        if (abs(brightness) < 0.0005 && abs(contrast - 1.0) < 0.0005 && abs(saturation - 1.0) < 0.0005) {
            return rgb;
        }
        float3 lin = srgbToLinear(clamp(rgb, 0.0, 1.0));
        float3 c = (lin - 0.21404) * contrast + 0.21404 + brightness * 0.5;
        float luma = dot(c, float3(0.2126, 0.7152, 0.0722));
        c = mix(float3(luma), c, saturation);
        return clamp(linearToSrgb(max(c, float3(0.0))), 0.0, 1.0);
    }

    // -------------------------------------------------------------------------
    // Background Pass
    // -------------------------------------------------------------------------

    struct BgOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex BgOut backgroundVertex(uint vid [[vertex_id]]) {
        constexpr float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };
        BgOut out;
        out.position = float4(positions[vid], 0.0, 1.0);
        out.uv = uvs[vid];
        return out;
    }

    fragment float4 backgroundFragment(
        BgOut in [[stage_in]],
        constant BackgroundUniforms& u [[buffer(0)]]
    ) {
        float3 base = u.clearColor.rgb;
        float t = u.clearColor.w;
        float2 centered = in.uv - float2(0.5) + u.parallax.xy * 0.04;
        float dist = length(centered * float2(max(u.colorAdjust.w, 0.5), 1.0));
        float glow = exp(-dist * 1.45) * (0.14 + 0.03 * sin(t * 0.6));
        float3 accent = float3(0.06, 0.14, 0.28) * glow;
        float vertical = mix(0.85, 1.15, 1.0 - in.uv.y);
        float3 rgb = applyColorGrading(base * vertical + accent, u.colorAdjust);
        return float4(rgb, 1.0);
    }

    // -------------------------------------------------------------------------
    // Layer Quad Pass (supports scroll, shake, waterwaves, foliage, pulse, tint, godrays)
    // -------------------------------------------------------------------------

    struct LayerOut {
        float4 position [[position]];
        float2 uv;       // Logical [0..1] artwork UV (for masks & effects)
        float2 sampleUV; // Sprite/padding-adjusted UV for tex sampling
    };

    vertex LayerOut layerVertex(
        uint vid [[vertex_id]],
        constant LayerUniforms& u [[buffer(0)]]
    ) {
        constexpr float2 corners[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };

        float2 corner = corners[vid];
        float2 uv = uvs[vid];
        float time = u.rotationAndAlpha.z;

        // Foliage wind sway (vertex path only when unmasked)
        if (u.waveParams.w > 0.0001 && u.effectMaskBits.z == 0u) {
            float topWeight = clamp(1.0 - uv.y, 0.0, 1.0);
            float sway = sin(time * u.foliageAndTint.x + uv.x * 4.0 * u.foliageAndTint.y)
                       * u.waveParams.w * topWeight * topWeight;
            corner.x += sway;
        }

        // Apply quad size, rotation, center position, and shake
        float2 localPos = corner * u.positionAndSize.zw;
        float c = cos(u.rotationAndAlpha.x);
        float s = sin(u.rotationAndAlpha.x);
        float aspect = max(u.rotationAndAlpha.w, 0.0001);
        float2 aspectPos = float2(localPos.x * aspect, localPos.y);
        float2 rotated = float2(
            aspectPos.x * c - aspectPos.y * s,
            aspectPos.x * s + aspectPos.y * c
        );
        float2 ndc = float2(rotated.x / aspect, rotated.y)
                   + u.positionAndSize.xy
                   + u.scrollAndShake.zw;

        LayerOut out;
        out.position = float4(ndc, 0.0, 1.0);
        out.uv = uv;
        float2 spriteUV = u.spriteUVRect.xy + uv * u.spriteUVRect.zw;
        out.sampleUV = spriteUV * u.uvScaleAndMask.xy;
        return out;
    }

    fragment float4 layerFragment(
        LayerOut in [[stage_in]],
        constant LayerUniforms& u [[buffer(0)]],
        texture2d<float> tex [[texture(0)]],
        texture2d<float> maskTex [[texture(1)]],
        texture2d<float> phaseTex [[texture(2)]],
        texture2d<float> secondaryMaskTex [[texture(3)]],
        sampler samp [[sampler(0)]],
        sampler maskSamp [[sampler(1)]],
        sampler repeatSamp [[sampler(2)]]
    ) {
        float2 logicalUV = in.uv;
        float time = u.rotationAndAlpha.z;

        float4 rawMaskSample = float4(1.0);
        if (u.effectMaskBits.y > 0u) {
            rawMaskSample = maskTex.sample(maskSamp, logicalUV * u.maskUVScaleAndGodrays.xy);
        }
        float rawMask = rawMaskSample.r;
        float rawMask2 = 1.0;
        if (u.effectMaskBits.w > 0u) {
            rawMask2 = secondaryMaskTex.sample(maskSamp, logicalUV * u.secondaryMaskParams.xy).r;
        }
        uint maskBits = u.effectMaskBits.x;
        uint secondaryBits = uint(u.secondaryMaskParams.z + 0.5);

        // Resolve weight for a given effect bit from primary or secondary mask
        #define EFFECT_WEIGHT(bit) \
            (((secondaryBits & (bit)) != 0u) ? rawMask2 : (((maskBits & (bit)) != 0u) ? rawMask : 1.0))

        // Scroll (bit 0)
        float2 uv = logicalUV + u.scrollAndShake.xy * EFFECT_WEIGHT(1u << 0);

        // Shake (bit 1) — localized UV shimmer instead of whole-quad shift
        if (u.shakeAndPulse.x > 0.0001) {
            float shakeW = EFFECT_WEIGHT(1u << 1);
            uv += float2(
                sin(time * u.shakeAndPulse.y * 3.1 + uv.y * u.shakeAndPulse.z * 6.28318),
                cos(time * u.shakeAndPulse.y * 2.7 + uv.x * u.shakeAndPulse.z * 6.28318)
            ) * u.shakeAndPulse.x * 0.0035 * shakeW;
        }

        // Masked foliage sway (bit 5) — directional organic dual-frequency wind wave
        if (u.waveParams.w > 0.0001 && u.effectMaskBits.z > 0u) {
            float rawFoliageMask = EFFECT_WEIGHT(1u << 5);
            float fPower = max(u.foliageExtra.x, 0.05);
            float fRatio = clamp(u.foliageExtra.y, 0.0, 2.0);
            float fPhase = u.foliageExtra.z;
            float fDir = u.foliageExtra.w;
            float fWeight = pow(clamp(rawFoliageMask, 0.0, 1.0), fPower);
            float fSpeed = u.foliageAndTint.x;
            float fScale = max(u.foliageAndTint.y, 0.005);
            float2 windDir = float2(cos(fDir), sin(fDir));
            float2 perpDir = float2(-windDir.y, windDir.x);
            float freqFactor = max(fScale * 40.0, 0.8);
            float wave1 = sin(time * fSpeed + dot(uv, windDir) * freqFactor + fPhase);
            float wave2 = sin(time * fSpeed * 1.37 + dot(uv, perpDir) * freqFactor * 1.31 + fPhase * 1.7) * 0.45;
            float amp = u.waveParams.w * 0.16 * fWeight;
            uv += (windDir * wave1 + perpDir * wave2 * fRatio) * amp;
        }

        // Spin effect (bit 3)
        if (abs(u.uvScaleAndMask.z) > 0.0001) {
            float spinW = EFFECT_WEIGHT(1u << 3);
            float2 center = u.effectParams.xy;
            float2 d = uv - center;
            float ratio = max(u.waveExtra.z, 0.1);
            float2 scaledD = float2(d.x, d.y / ratio);
            float dist = length(scaledD);
            float radius = max(u.effectParams.z, 0.001);
            float falloff = smoothstep(radius, max(radius - 0.015, 0.0), dist);
            float ang = time * u.uvScaleAndMask.z * spinW * falloff;
            float ca = cos(ang);
            float sa = sin(ang);
            float2 rot = float2(scaledD.x * ca - scaledD.y * sa, scaledD.x * sa + scaledD.y * ca);
            uv = center + float2(rot.x, rot.y * ratio);
        }

        // Twirl effect (bit 4)
        if (abs(u.uvScaleAndMask.w) > 0.0001) {
            float twirlW = EFFECT_WEIGHT(1u << 4);
            float2 center = u.effectParams.xy;
            float2 d = uv - center;
            float dist = length(d);
            float radius = max(u.effectParams.z, 0.001);
            if (dist < radius) {
                float pct = (radius - dist) / radius;
                float osc = (abs(u.effectParams.w) > 0.0001) ? sin(time * u.effectParams.w + u.waveExtra.w) : 1.0;
                float theta = pct * pct * u.uvScaleAndMask.w * 12.0 * osc * twirlW;
                float ca = cos(theta);
                float sa = sin(theta);
                uv = center + float2(d.x * ca - d.y * sa, d.x * sa + d.y * ca);
            }
        }

        // Water waves directional sinusoidal UV distortion (bit 2)
        if (u.waveParams.z > 0.0001) {
            float waveW = EFFECT_WEIGHT(1u << 2);
            float waveScale = max(u.waveParams.y, 0.1);
            float wavePhase = time * u.waveParams.x;
            float dir = u.waveExtra.x;
            float exponent = max(u.waveExtra.y, 0.1);
            float2 waveDir = float2(cos(dir), sin(dir));
            float2 perpDir = float2(-waveDir.y, waveDir.x);
            float proj = dot(uv, waveDir);
            float s = sin(proj * waveScale * 3.14159 + wavePhase);
            float wave = sign(s) * pow(abs(s), exponent);
            uv += perpDir * wave * u.waveParams.z * 0.025 * waveW;
        }

        float4 sampleColor;
        if (u.godraysOrigin.w > 0.5) {
            sampleColor = float4(1.0, 1.0, 1.0, 1.0);
        } else if (u.waterflowParams.y > 0.0001 && u.effectMaskBits.y > 0u) {
            // Dual-phase flow-map advection (Valve / Wallpaper Engine waterflow)
            float2 flowVec = rawMaskSample.rg * 2.0 - 1.0;
            // Attenuate where flow is near neutral (0.5, 0.5) or blue/alpha mask is zero
            float flowMag = length(flowVec);
            float flowMask = rawMaskSample.a;
            float phaseOffset = 0.0;
            if (u.waterflowParams.w > 0.5) {
                phaseOffset = phaseTex.sample(repeatSamp, logicalUV * u.waterflowParams.z).r;
            } else {
                phaseOffset = fract(sin(dot(floor(logicalUV * 16.0 * u.waterflowParams.z), float2(12.9898, 78.233))) * 43758.5453);
            }
            float cycle = time * u.waterflowParams.x + phaseOffset;
            float t0 = fract(cycle);
            float t1 = fract(cycle + 0.5);
            float blend = abs(2.0 * t0 - 1.0);
            float amp = clamp(u.waterflowParams.y, 0.0, 0.6) * 0.18 * flowMask;
            float2 flowDelta = (flowMag > 0.015) ? (flowVec * amp) : float2(0.0);
            float2 uv0 = (u.spriteUVRect.xy + (uv - flowDelta * (t0 - 0.5)) * u.spriteUVRect.zw) * u.uvScaleAndMask.xy;
            float2 uv1 = (u.spriteUVRect.xy + (uv - flowDelta * (t1 - 0.5)) * u.spriteUVRect.zw) * u.uvScaleAndMask.xy;
            float4 c0 = tex.sample(samp, uv0);
            float4 c1 = tex.sample(samp, uv1);
            sampleColor = mix(c0, c1, blend);
        } else {
            float2 finalSampleUV = (u.spriteUVRect.xy + uv * u.spriteUVRect.zw) * u.uvScaleAndMask.xy;
            sampleColor = tex.sample(samp, finalSampleUV);
        }

        float3 rgb = sampleColor.rgb * u.color.rgb;

        // Tint effect blend (bit 7)
        if (u.foliageAndTint.z > 0.0001) {
            float tintW = EFFECT_WEIGHT(1u << 7);
            float3 tinted = rgb * u.tintColor.rgb * 1.35 + u.tintColor.rgb * 0.18;
            rgb = mix(rgb, tinted, clamp(u.foliageAndTint.z * tintW, 0.0, 1.0));
        }

        // God rays (bit 8)
        if (u.godraysOrigin.z > 0.5 && u.color.w > 0.0001) {
            if (u.godraysOrigin.w > 0.5) {
                // Procedural volumetric shaft overlay for solid layers (e.g. SampleSceneGenerator)
                float2 origin = u.godraysOrigin.xy;
                float2 delta = in.uv - origin;
                float angle = atan2(delta.y, delta.x);
                float radius = length(delta);
                float raySpeed = u.tintColor.w;
                float rays = 0.5 + 0.5 * sin(angle * 10.0 + time * raySpeed);
                rays *= 0.55 + 0.45 * sin(angle * 17.0 - time * raySpeed * 0.7);
                float falloff = exp(-radius * 1.65);
                float shaft = pow(clamp(rays, 0.0, 1.0), 2.5) * falloff * u.color.w;
                rgb += u.tintColor.rgb * shaft;
                sampleColor.a = max(sampleColor.a, clamp(shaft * 0.85, 0.0, 1.0));
            } else {
                // Dithered 12-tap screen-space radial light-shaft blur for real WE image/model layers
                float2 origin = u.godraysOrigin.xy;
                float thresh = clamp(u.maskUVScaleAndGodrays.z, 0.0, 1.0);
                float rayLen = clamp(u.maskUVScaleAndGodrays.w, 0.0, 1.0);
                float godraysW = EFFECT_WEIGHT(1u << 8);
                float jitter = (interleavedGradientNoise(in.position.xy) - 0.5) / 11.0;
                float3 acc = float3(0.0);
                for (int i = 0; i < 12; ++i) {
                    float frac = clamp(float(i) / 11.0 + jitter, 0.0, 1.0);
                    float2 tapUV = mix(uv, origin, frac * rayLen);
                    float2 tapSampleUV = (u.spriteUVRect.xy + tapUV * u.spriteUVRect.zw) * u.uvScaleAndMask.xy;
                    float3 tapRGB = tex.sample(samp, tapSampleUV).rgb;
                    float luma = dot(tapRGB, float3(0.2126, 0.7152, 0.0722));
                    float bright = smoothstep(thresh, min(thresh + 0.25, 1.0), luma);
                    float decay = pow(1.0 - frac, 1.35);
                    acc += tapRGB * bright * decay;
                }
                rgb += (acc / 12.0) * u.tintColor.rgb * clamp(u.color.w, 0.0, 1.5) * 0.14 * godraysW;
            }
        }

        // Pulse (bit 6): brightness modulation for masked/opaque layers, alpha fade otherwise
        float alpha;
        if (u.shakeAndPulse.w > 0.5) {
            float pulseW = EFFECT_WEIGHT(1u << 6);
            rgb *= mix(1.0, u.foliageAndTint.w, pulseW);
            alpha = clamp(sampleColor.a * u.rotationAndAlpha.y, 0.0, 1.0);
        } else {
            alpha = clamp(sampleColor.a * u.rotationAndAlpha.y * u.foliageAndTint.w, 0.0, 1.0);
        }
        #undef EFFECT_WEIGHT

        rgb = applyColorGrading(rgb, u.colorAdjust);
        return float4(rgb, alpha);
    }

    // -------------------------------------------------------------------------
    // Instanced Particle Pass (Single Draw Call)
    // -------------------------------------------------------------------------

    struct ParticleOut {
        float4 position [[position]];
        float2 uv;
        float4 color;
        float softness;
    };

    vertex ParticleOut particleVertex(
        uint vid [[vertex_id]],
        uint iid [[instance_id]],
        const device ParticleInstance* instances [[buffer(0)]]
    ) {
        constexpr float2 corners[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };

        ParticleInstance inst = instances[iid];
        float2 corner = corners[vid];
        float angle = inst.params.x;
        float c = cos(angle);
        float s = sin(angle);
        float2 rotCorner = float2(
            corner.x * c - corner.y * s,
            corner.x * s + corner.y * c
        );
        float2 ndc = inst.positionAndSize.xy + rotCorner * inst.positionAndSize.zw;

        ParticleOut out;
        out.position = float4(ndc, 0.0, 1.0);
        out.uv = uvs[vid];
        out.color = inst.color;
        out.softness = inst.params.y;
        return out;
    }

    fragment float4 particleFragment(
        ParticleOut in [[stage_in]],
        constant ParticleGlobalUniforms& u [[buffer(1)]],
        texture2d<float> tex [[texture(0)]],
        sampler samp [[sampler(0)]]
    ) {
        float2 centered = (in.uv - float2(0.5)) * 2.0;
        float dist = length(centered);
        float procedural = smoothstep(1.0, clamp(1.0 - in.softness, 0.0, 0.95), dist);
        procedural = procedural * procedural;

        float4 sprite = tex.sample(samp, in.uv);
        float alpha = in.color.a * sprite.a * procedural;
        if (alpha <= 0.002) {
            discard_fragment();
        }
        float3 rgb = applyColorGrading(in.color.rgb * sprite.rgb, u.colorAdjust);
        return float4(rgb, alpha);
    }
    """#
}
