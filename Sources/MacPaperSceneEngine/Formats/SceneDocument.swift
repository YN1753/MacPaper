import Foundation
import simd
import MacPaperCore

/// Represents a Wallpaper Engine JSON property that may be either a literal value
/// or a user-property binding `{ "user": "propKey", "value": <default> }`.
public struct PropertyBinding<T: Sendable>: Sendable {
    public let userKey: String?
    public let defaultValue: T

    public init(userKey: String? = nil, defaultValue: T) {
        self.userKey = userKey
        self.defaultValue = defaultValue
    }

    public var isBound: Bool { userKey != nil }
}

public extension PropertyBinding where T == Float {
    func resolve(using properties: [String: WallpaperPropertyValue]) -> Float {
        guard let key = userKey, let prop = properties[key], let num = prop.numberValue else {
            return defaultValue
        }
        return Float(num)
    }
}

public extension PropertyBinding where T == Bool {
    func resolve(using properties: [String: WallpaperPropertyValue]) -> Bool {
        guard let key = userKey, let prop = properties[key], let b = prop.boolValue else {
            return defaultValue
        }
        return b
    }
}

public extension PropertyBinding where T == SIMD3<Float> {
    func resolve(using properties: [String: WallpaperPropertyValue]) -> SIMD3<Float> {
        guard let key = userKey, let prop = properties[key], let c = prop.colorTuple else {
            return defaultValue
        }
        return SIMD3<Float>(Float(c.r), Float(c.g), Float(c.b))
    }
}

public extension PropertyBinding where T == String {
    func resolve(using properties: [String: WallpaperPropertyValue]) -> String {
        guard let key = userKey, let prop = properties[key] else {
            return defaultValue
        }
        return prop.stringValue
    }
}

public enum SceneBlendMode: String, Sendable {
    case normal
    case additive
    case translucent
    case multiply
    case screen

    public static func from(raw: String?) -> SceneBlendMode {
        guard let normalized = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() else {
            return .translucent
        }
        switch normalized {
        case "normal", "opaque": return .normal
        case "additive", "add", "linear_dodge": return .additive
        case "multiply": return .multiply
        case "screen": return .screen
        default: return .translucent
        }
    }
}

public enum SceneLayerKind: String, Sendable {
    case image
    case model
    case solid
    case video
    case text
    case particle
}

public enum SceneEffectKind: String, Sendable {
    case scroll
    case shake
    case waterwaves
    case waterflow
    case pulse
    case tint
    case foliage
    case godrays
    case spin
    case twirl
}

public struct SceneSoundTrack: Sendable {
    public let path: String
    public let volume: Float
    public let loop: Bool
    public let startSilent: Bool

    public init(path: String, volume: Float = 1.0, loop: Bool = true, startSilent: Bool = false) {
        self.path = path
        self.volume = volume
        self.loop = loop
        self.startSilent = startSilent
    }
}

public struct SceneEffect: Sendable {
    public let kind: SceneEffectKind
    public let visible: PropertyBinding<Bool>
    public let speed: PropertyBinding<Float>
    public let speedX: Float
    public let speedY: Float
    public let strength: PropertyBinding<Float>
    public let scale: Float
    public let frequency: Float
    public let minAlpha: Float
    public let maxAlpha: Float
    public let color: PropertyBinding<SIMD3<Float>>
    public let origin: SIMD2<Float>
    public let center: SIMD2<Float>
    public let direction: Float
    public let exponent: Float
    public let amount: Float
    public let radius: Float
    public let angle: Float
    public let feather: Float
    public let ratio: Float
    public let phase: Float
    public let maskTexturePath: String?
    public let threshold: Float
    public let rayLength: Float
    public let phaseTexturePath: String?
    public let phaseScale: Float
    public let power: Float
    public let scrollDirection: Float

    public init(
        kind: SceneEffectKind,
        visible: PropertyBinding<Bool> = PropertyBinding(defaultValue: true),
        speed: PropertyBinding<Float> = PropertyBinding(defaultValue: 1.0),
        speedX: Float = 0,
        speedY: Float = 0,
        strength: PropertyBinding<Float> = PropertyBinding(defaultValue: 1.0),
        scale: Float = 1.0,
        frequency: Float = 1.0,
        minAlpha: Float = 0.4,
        maxAlpha: Float = 1.0,
        color: PropertyBinding<SIMD3<Float>> = PropertyBinding(defaultValue: SIMD3<Float>(1, 1, 1)),
        origin: SIMD2<Float> = SIMD2<Float>(0.5, 0.85),
        center: SIMD2<Float> = SIMD2<Float>(0.5, 0.5),
        direction: Float = 0.0,
        exponent: Float = 1.0,
        amount: Float = 0.0,
        radius: Float = 0.5,
        angle: Float = 0.0,
        feather: Float = 0.01,
        ratio: Float = 1.0,
        phase: Float = 0.0,
        maskTexturePath: String? = nil,
        threshold: Float = 0.65,
        rayLength: Float = 0.45,
        phaseTexturePath: String? = nil,
        phaseScale: Float = 1.0,
        power: Float = 1.0,
        scrollDirection: Float = 0.0
    ) {
        self.kind = kind
        self.visible = visible
        self.speed = speed
        self.speedX = speedX
        self.speedY = speedY
        self.strength = strength
        self.scale = scale
        self.frequency = frequency
        self.minAlpha = minAlpha
        self.maxAlpha = maxAlpha
        self.color = color
        self.origin = origin
        self.center = center
        self.direction = direction
        self.exponent = exponent
        self.amount = amount
        self.radius = radius
        self.angle = angle
        self.feather = feather
        self.ratio = ratio
        self.phase = phase
        self.maskTexturePath = maskTexturePath
        self.threshold = threshold
        self.rayLength = rayLength
        self.phaseTexturePath = phaseTexturePath
        self.phaseScale = phaseScale
        self.power = power
        self.scrollDirection = scrollDirection
    }
}

public struct SceneCamera: Sendable {
    public let orthoWidth: Float
    public let orthoHeight: Float
    public let center: SIMD3<Float>
    public let eye: SIMD3<Float>
    public let up: SIMD3<Float>
    public let clearColor: SIMD3<Float>
    public let ambientColor: SIMD3<Float>
    public let parallaxEnabled: Bool
    public let parallaxAmount: PropertyBinding<Float>
    public let parallaxDelay: Float
    public let parallaxMouseInfluence: Float
    public let bloom: Bool
    public let bloomStrength: Float
    public let shakeEnabled: Bool
    public let shakeAmplitude: Float
    public let shakeRoughness: Float
    public let shakeSpeed: Float

    public init(
        orthoWidth: Float = 1920,
        orthoHeight: Float = 1080,
        center: SIMD3<Float> = SIMD3<Float>(960, 540, 0),
        eye: SIMD3<Float> = SIMD3<Float>(960, 540, 1),
        up: SIMD3<Float> = SIMD3<Float>(0, 1, 0),
        clearColor: SIMD3<Float> = SIMD3<Float>(0.02, 0.03, 0.07),
        ambientColor: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        parallaxEnabled: Bool = true,
        parallaxAmount: PropertyBinding<Float> = PropertyBinding(defaultValue: 0.5),
        parallaxDelay: Float = 0.15,
        parallaxMouseInfluence: Float = 1.0,
        bloom: Bool = false,
        bloomStrength: Float = 0.5,
        shakeEnabled: Bool = false,
        shakeAmplitude: Float = 0.0,
        shakeRoughness: Float = 0.5,
        shakeSpeed: Float = 1.0
    ) {
        self.orthoWidth = orthoWidth
        self.orthoHeight = orthoHeight
        self.center = center
        self.eye = eye
        self.up = up
        self.clearColor = clearColor
        self.ambientColor = ambientColor
        self.parallaxEnabled = parallaxEnabled
        self.parallaxAmount = parallaxAmount
        self.parallaxDelay = parallaxDelay
        self.parallaxMouseInfluence = parallaxMouseInfluence
        self.bloom = bloom
        self.bloomStrength = bloomStrength
        self.shakeEnabled = shakeEnabled
        self.shakeAmplitude = shakeAmplitude
        self.shakeRoughness = shakeRoughness
        self.shakeSpeed = shakeSpeed
    }
}

public struct SceneParticleDefinition: Sendable {
    public let maxCount: Int
    public let rate: PropertyBinding<Float>
    public let lifetime: Float
    public let lifetimeVariance: Float
    public let speed: PropertyBinding<Float>
    public let size: Float
    public let sizeVariance: Float
    public let startAlpha: Float
    public let endAlpha: Float
    public let color: PropertyBinding<SIMD3<Float>>
    public let secondaryColor: SIMD3<Float>
    public let origin: SIMD2<Float>
    public let spread: SIMD2<Float>
    public let velocity: SIMD2<Float>
    public let gravity: SIMD2<Float>
    public let turbulence: Float
    public let drag: Float
    public let texturePath: String?
    public let additive: Bool
    public let isRopeTrail: Bool

    public init(
        maxCount: Int = 120,
        rate: PropertyBinding<Float> = PropertyBinding(defaultValue: 20),
        lifetime: Float = 6.0,
        lifetimeVariance: Float = 2.0,
        speed: PropertyBinding<Float> = PropertyBinding(defaultValue: 1.0),
        size: Float = 16.0,
        sizeVariance: Float = 0.5,
        startAlpha: Float = 0.0,
        endAlpha: Float = 0.8,
        color: PropertyBinding<SIMD3<Float>> = PropertyBinding(defaultValue: SIMD3<Float>(0.5, 0.85, 1.0)),
        secondaryColor: SIMD3<Float> = SIMD3<Float>(0.75, 0.5, 1.0),
        origin: SIMD2<Float> = SIMD2<Float>(960, 540),
        spread: SIMD2<Float> = SIMD2<Float>(1920, 1080),
        velocity: SIMD2<Float> = SIMD2<Float>(0, 25),
        gravity: SIMD2<Float> = SIMD2<Float>(0, 0),
        turbulence: Float = 18.0,
        drag: Float = 0.02,
        texturePath: String? = nil,
        additive: Bool = true,
        isRopeTrail: Bool = false
    ) {
        self.maxCount = maxCount
        self.rate = rate
        self.lifetime = lifetime
        self.lifetimeVariance = lifetimeVariance
        self.speed = speed
        self.size = size
        self.sizeVariance = sizeVariance
        self.startAlpha = startAlpha
        self.endAlpha = endAlpha
        self.color = color
        self.secondaryColor = secondaryColor
        self.origin = origin
        self.spread = spread
        self.velocity = velocity
        self.gravity = gravity
        self.turbulence = turbulence
        self.drag = drag
        self.texturePath = texturePath
        self.additive = additive
        self.isRopeTrail = isRopeTrail
    }
}

public struct SceneTextDefinition: Sendable {
    public let text: PropertyBinding<String>
    public let fontName: String
    public let fontSize: Float
    public let color: PropertyBinding<SIMD3<Float>>
    public let isClock: Bool
    public let clockFormat24h: PropertyBinding<Bool>
    public let showSeconds: Bool
    public let clockDelimiter: String

    public init(
        text: PropertyBinding<String>,
        fontName: String = "SF Pro Display",
        fontSize: Float = 84,
        color: PropertyBinding<SIMD3<Float>> = PropertyBinding(defaultValue: SIMD3<Float>(1, 1, 1)),
        isClock: Bool = false,
        clockFormat24h: PropertyBinding<Bool> = PropertyBinding(defaultValue: true),
        showSeconds: Bool = false,
        clockDelimiter: String = ":"
    ) {
        self.text = text
        self.fontName = fontName
        self.fontSize = fontSize
        self.color = color
        self.isClock = isClock
        self.clockFormat24h = clockFormat24h
        self.showSeconds = showSeconds
        self.clockDelimiter = clockDelimiter
    }
}

public struct SceneLayer: Sendable {
    public let id: String
    public let name: String
    public let kind: SceneLayerKind
    public let origin: SIMD3<Float>
    public let scale: SIMD3<Float>
    public let angles: SIMD3<Float>
    public let size: SIMD2<Float>
    public let visible: PropertyBinding<Bool>
    public let alpha: PropertyBinding<Float>
    public let color: PropertyBinding<SIMD3<Float>>
    public let blendMode: SceneBlendMode
    public let texturePath: String?
    public let modelPath: String?
    public let materialPath: String?
    public let parallaxDepth: SIMD2<Float>
    public let effects: [SceneEffect]
    public let particleSystem: SceneParticleDefinition?
    public let textDefinition: SceneTextDefinition?
    public let soundTracks: [SceneSoundTrack]
    public let order: Int

    public init(
        id: String,
        name: String,
        kind: SceneLayerKind,
        origin: SIMD3<Float> = SIMD3<Float>(960, 540, 0),
        scale: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
        angles: SIMD3<Float> = .zero,
        size: SIMD2<Float> = SIMD2<Float>(1920, 1080),
        visible: PropertyBinding<Bool> = PropertyBinding(defaultValue: true),
        alpha: PropertyBinding<Float> = PropertyBinding(defaultValue: 1.0),
        color: PropertyBinding<SIMD3<Float>> = PropertyBinding(defaultValue: SIMD3<Float>(1, 1, 1)),
        blendMode: SceneBlendMode = .translucent,
        texturePath: String? = nil,
        modelPath: String? = nil,
        materialPath: String? = nil,
        parallaxDepth: SIMD2<Float> = .zero,
        effects: [SceneEffect] = [],
        particleSystem: SceneParticleDefinition? = nil,
        textDefinition: SceneTextDefinition? = nil,
        soundTracks: [SceneSoundTrack] = [],
        order: Int = 0
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.origin = origin
        self.scale = scale
        self.angles = angles
        self.size = size
        self.visible = visible
        self.alpha = alpha
        self.color = color
        self.blendMode = blendMode
        self.texturePath = texturePath
        self.modelPath = modelPath
        self.materialPath = materialPath
        self.parallaxDepth = parallaxDepth
        self.effects = effects
        self.particleSystem = particleSystem
        self.textDefinition = textDefinition
        self.soundTracks = soundTracks
        self.order = order
    }
}

public enum SceneDocumentError: Error, LocalizedError, Sendable {
    case sceneJSONNotFound(URL)
    case invalidJSON(String)

    public var errorDescription: String? {
        switch self {
        case .sceneJSONNotFound(let url):
            return "scene.json could not be located from \(url.path)."
        case .invalidJSON(let detail):
            return "Failed to parse scene JSON: \(detail)."
        }
    }
}

/// Parsed Wallpaper Engine scene graph with archive/loose-file asset resolution.
public final class SceneDocument: @unchecked Sendable {
    public let camera: SceneCamera
    public let layers: [SceneLayer]
    public let archive: PKGArchive?
    public let directoryURL: URL?

    public var soundTracks: [SceneSoundTrack] {
        layers.flatMap(\.soundTracks)
    }

    public init(camera: SceneCamera, layers: [SceneLayer], archive: PKGArchive? = nil, directoryURL: URL? = nil) {
        self.camera = camera
        self.layers = layers
        self.archive = archive
        self.directoryURL = directoryURL
    }

    public static func load(from item: WallpaperItem) throws -> SceneDocument {
        let entry = item.entryFileURL ?? item.directoryURL.appendingPathComponent("scene.pkg")
        return try load(entryURL: entry, directoryURL: item.directoryURL)
    }

    public static func load(entryURL: URL, directoryURL: URL) throws -> SceneDocument {
        let ext = entryURL.pathExtension.lowercased()
        let fm = FileManager.default

        let looseSceneURL: URL = (ext == "json") ? entryURL : directoryURL.appendingPathComponent("scene.json")
        if ext == "json", fm.fileExists(atPath: looseSceneURL.path) {
            let data = try Data(contentsOf: looseSceneURL)
            return try parse(data: data, archive: nil, directoryURL: directoryURL)
        }

        // Prefer explicit .pkg entry, or fall back to scene.pkg when project.json declares a virtual scene.json
        let pkgCandidate: URL = (ext == "pkg" && fm.fileExists(atPath: entryURL.path))
            ? entryURL
            : directoryURL.appendingPathComponent("scene.pkg")

        if fm.fileExists(atPath: pkgCandidate.path) {
            let archive = try PKGArchive(url: pkgCandidate)
            if let sceneData = archive.data(forPath: "scene.json") {
                return try parse(data: sceneData, archive: archive, directoryURL: directoryURL)
            }
            if let anyScene = archive.listPaths().first(where: { $0.lowercased().hasSuffix("scene.json") }),
               let sceneData = archive.data(forPath: anyScene) {
                return try parse(data: sceneData, archive: archive, directoryURL: directoryURL)
            }
            throw SceneDocumentError.sceneJSONNotFound(pkgCandidate)
        }

        if fm.fileExists(atPath: looseSceneURL.path) {
            let data = try Data(contentsOf: looseSceneURL)
            return try parse(data: data, archive: nil, directoryURL: directoryURL)
        }
        throw SceneDocumentError.sceneJSONNotFound(entryURL)
    }

    public static func parse(
        data: Data,
        archive: PKGArchive? = nil,
        directoryURL: URL? = nil
    ) throws -> SceneDocument {
        let sanitized = ProjectJSONParser.sanitizeJSON(data)
        guard let root = try JSONSerialization.jsonObject(with: sanitized, options: [.fragmentsAllowed]) as? [String: Any] else {
            throw SceneDocumentError.invalidJSON("Root value is not an object")
        }

        let camera = parseCamera(root: root)
        var layers: [SceneLayer] = []
        if let rawObjects = root["objects"] as? [[String: Any]] {
            layers.reserveCapacity(rawObjects.count)
            for (index, obj) in rawObjects.enumerated() {
                if let layer = parseLayer(obj: obj, index: index, camera: camera, archive: archive, directoryURL: directoryURL) {
                    layers.append(layer)
                }
            }
        }
        return SceneDocument(camera: camera, layers: layers, archive: archive, directoryURL: directoryURL)
    }

    /// Reads an asset from the attached PKGArchive first, falling back to loose files under `directoryURL`.
    public func readAsset(path: String) -> Data? {
        Self.readAssetData(path: path, archive: archive, directoryURL: directoryURL)
    }

    public static func readAssetData(path: String, archive: PKGArchive?, directoryURL: URL?) -> Data? {
        let normalized = path.replacingOccurrences(of: "\\", with: "/")
        if let archive, let data = archive.data(forPath: normalized) {
            return data
        }
        guard let directoryURL else { return nil }
        let trimmed = normalized.hasPrefix("/") ? String(normalized.dropFirst()) : normalized
        let candidate = directoryURL.appendingPathComponent(trimmed).standardizedFileURL
        // Guard against escaping the wallpaper directory
        let basePath = directoryURL.standardizedFileURL.path
        if candidate.path.hasPrefix(basePath) && FileManager.default.fileExists(atPath: candidate.path) {
            return try? Data(contentsOf: candidate)
        }
        return nil
    }

    // MARK: - Vector Parsing Helpers

    public static func parseVec2(_ raw: Any?, default defaultValue: SIMD2<Float> = .zero) -> SIMD2<Float> {
        let floats = parseFloatComponents(raw)
        if floats.count >= 2 {
            return SIMD2<Float>(floats[0], floats[1])
        }
        if floats.count == 1 {
            return SIMD2<Float>(floats[0], floats[0])
        }
        return defaultValue
    }

    public static func parseVec3(_ raw: Any?, default defaultValue: SIMD3<Float> = .zero) -> SIMD3<Float> {
        let floats = parseFloatComponents(raw)
        if floats.count >= 3 {
            return SIMD3<Float>(floats[0], floats[1], floats[2])
        }
        if floats.count == 2 {
            return SIMD3<Float>(floats[0], floats[1], defaultValue.z)
        }
        if floats.count == 1 {
            return SIMD3<Float>(floats[0], floats[0], floats[0])
        }
        return defaultValue
    }

    public static func parseVec4(_ raw: Any?, default defaultValue: SIMD4<Float> = .zero) -> SIMD4<Float> {
        let floats = parseFloatComponents(raw)
        if floats.count >= 4 {
            return SIMD4<Float>(floats[0], floats[1], floats[2], floats[3])
        }
        if floats.count == 3 {
            return SIMD4<Float>(floats[0], floats[1], floats[2], defaultValue.w)
        }
        if floats.count == 2 {
            return SIMD4<Float>(floats[0], floats[1], defaultValue.z, defaultValue.w)
        }
        if floats.count == 1 {
            return SIMD4<Float>(floats[0], floats[0], floats[0], floats[0])
        }
        return defaultValue
    }

    private static func parseFloatComponents(_ raw: Any?) -> [Float] {
        guard let raw else { return [] }
        if let str = raw as? String {
            return str
                .split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" })
                .compactMap { Float($0) }
        }
        if let arr = raw as? [Any] {
            return arr.compactMap { floatValue($0) }
        }
        if let dict = raw as? [String: Any] {
            if let value = dict["value"] {
                return parseFloatComponents(value)
            }
            var result: [Float] = []
            if let x = floatValue(dict["x"]) ?? floatValue(dict["r"]) { result.append(x) }
            if let y = floatValue(dict["y"]) ?? floatValue(dict["g"]) { result.append(y) }
            if let z = floatValue(dict["z"]) ?? floatValue(dict["b"]) { result.append(z) }
            if let w = floatValue(dict["w"]) ?? floatValue(dict["a"]) { result.append(w) }
            return result
        }
        if let f = floatValue(raw) {
            return [f]
        }
        return []
    }

    // MARK: - Camera & Layer Parsing

    private static func parseCamera(root: [String: Any]) -> SceneCamera {
        let general = root["general"] as? [String: Any] ?? [:]
        let ortho = general["orthogonalprojection"] as? [String: Any] ?? [:]
        let cam = root["camera"] as? [String: Any] ?? [:]

        let orthoWidth = floatValue(ortho["width"]) ?? 1920
        let orthoHeight = floatValue(ortho["height"]) ?? 1080
        let center = parseVec3(cam["center"], default: SIMD3<Float>(orthoWidth * 0.5, orthoHeight * 0.5, 0))
        let eye = parseVec3(cam["eye"], default: SIMD3<Float>(orthoWidth * 0.5, orthoHeight * 0.5, 1))
        let up = parseVec3(cam["up"], default: SIMD3<Float>(0, 1, 0))
        let clearColor = parseVec3(general["clearcolor"], default: SIMD3<Float>(0.02, 0.03, 0.07))
        let ambientColor = parseVec3(general["ambientcolor"], default: SIMD3<Float>(1, 1, 1))

        let parallaxEnabled = boolValue(general["cameraparallax"]) ?? false
        let parallaxAmount = parseFloatBinding(general["cameraparallaxamount"], default: 0.5)
        let parallaxDelay = floatValue(general["cameraparallaxdelay"]) ?? 0.15
        let parallaxMouseInfluence = floatValue(general["cameraparallaxmouseinfluence"]) ?? 1.0

        let bloom = boolValue(general["bloom"]) ?? false
        let bloomStrength = floatValue(general["bloomstrength"]) ?? 0.5
        let shakeEnabled = boolValue(general["camerashake"]) ?? false
        let shakeAmplitude = floatValue(general["camerashakeamplitude"]) ?? 0.0
        let shakeRoughness = floatValue(general["camerashakeroughness"]) ?? 0.5
        let shakeSpeed = floatValue(general["camerashakespeed"]) ?? 1.0

        return SceneCamera(
            orthoWidth: orthoWidth,
            orthoHeight: orthoHeight,
            center: center,
            eye: eye,
            up: up,
            clearColor: clearColor,
            ambientColor: ambientColor,
            parallaxEnabled: parallaxEnabled,
            parallaxAmount: parallaxAmount,
            parallaxDelay: parallaxDelay,
            parallaxMouseInfluence: parallaxMouseInfluence,
            bloom: bloom,
            bloomStrength: bloomStrength,
            shakeEnabled: shakeEnabled,
            shakeAmplitude: shakeAmplitude,
            shakeRoughness: shakeRoughness,
            shakeSpeed: shakeSpeed
        )
    }

    private static func parseLayer(
        obj: [String: Any],
        index: Int,
        camera: SceneCamera,
        archive: PKGArchive?,
        directoryURL: URL?
    ) -> SceneLayer? {
        let id = stringValue(obj["id"]) ?? "layer-\(index)"
        let name = stringValue(obj["name"]) ?? id
        let origin = parseVec3(obj["origin"], default: SIMD3<Float>(camera.orthoWidth * 0.5, camera.orthoHeight * 0.5, 0))
        let scale = parseVec3(obj["scale"], default: SIMD3<Float>(1, 1, 1))
        let angles = parseVec3(obj["angles"], default: .zero)
        let visible = parseBoolBinding(obj["visible"], default: true)
        let alpha = parseFloatBinding(obj["alpha"], default: 1.0)
        let color = parseColorBinding(obj["color"], default: SIMD3<Float>(1, 1, 1))
        let parallaxDepth = parseVec2(obj["parallaxDepth"] ?? obj["parallaxdepth"], default: .zero)
        var size = parseVec2(obj["size"], default: SIMD2<Float>(camera.orthoWidth, camera.orthoHeight))
        var blendMode = SceneBlendMode.from(raw: stringValue(obj["blendmode"] ?? obj["blendMode"]))
        var texturePath = stringValue(obj["texture"])
        let modelPath = stringValue(obj["image"] ?? obj["model"])
        var materialPath = stringValue(obj["material"])

        var kind: SceneLayerKind = .image
        var particleDef: SceneParticleDefinition?
        var textDef: SceneTextDefinition?
        var soundTracks: [SceneSoundTrack] = []
        let objSolid = boolValue(obj["solid"]) ?? false
        var modelSolid = false

        if let rawSounds = obj["sound"] as? [Any] {
            let vol = floatValue(obj["volume"]) ?? 1.0
            let playbackMode = (stringValue(obj["playbackmode"]) ?? "loop").lowercased()
            let loop = playbackMode != "single" && playbackMode != "once"
            let startSilent = boolValue(obj["startsilent"]) ?? false
            for entry in rawSounds {
                if let path = stringValue(entry)?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                    soundTracks.append(SceneSoundTrack(path: path, volume: vol, loop: loop, startSilent: startSilent))
                }
            }
        }

        let instanceOverride = obj["instanceoverride"] as? [String: Any]
        if let particleRef = stringValue(obj["particle"]) {
            kind = .particle
            particleDef = resolveParticle(
                path: particleRef,
                origin: SIMD2<Float>(origin.x, origin.y),
                archive: archive,
                directoryURL: directoryURL,
                instanceOverride: instanceOverride
            )
        } else if let particleInline = obj["particleSystem"] as? [String: Any] {
            kind = .particle
            particleDef = parseParticleDict(
                particleInline,
                defaultOrigin: SIMD2<Float>(origin.x, origin.y),
                archive: archive,
                directoryURL: directoryURL,
                instanceOverride: instanceOverride
            )
        } else if let textObj = obj["text"] as? [String: Any] {
            kind = .text
            textDef = parseTextDict(textObj, layerObj: obj)
        } else if let textString = obj["text"] as? String {
            kind = .text
            textDef = SceneTextDefinition(text: PropertyBinding(defaultValue: textString))
        } else if let mPath = modelPath, mPath.lowercased().hasSuffix(".json") {
            kind = .model
            // Resolve models/*.json -> materials/*.json -> texture before checking solid
            if let modelData = readAssetData(path: mPath, archive: archive, directoryURL: directoryURL),
               let modelJSON = parseJSONObject(modelData) {
                if obj["size"] == nil {
                    let mw = floatValue(modelJSON["width"]) ?? size.x
                    let mh = floatValue(modelJSON["height"]) ?? size.y
                    size = SIMD2<Float>(mw, mh)
                }
                if let resolvedMat = stringValue(modelJSON["material"]) {
                    materialPath = resolvedMat
                }
                if let resolvedTex = stringValue(modelJSON["texture"]) {
                    texturePath = resolvedTex
                }
                modelSolid = boolValue(modelJSON["solid"]) ?? false
            }
        }

        if let matPath = materialPath,
           let matData = readAssetData(path: matPath, archive: archive, directoryURL: directoryURL),
           let matJSON = parseJSONObject(matData) {
            if let passes = matJSON["passes"] as? [[String: Any]], let firstPass = passes.first {
                if texturePath == nil, let textures = firstPass["textures"] as? [Any], let firstTex = textures.first {
                    texturePath = stringValue(firstTex)
                }
                if obj["blendmode"] == nil && obj["blendMode"] == nil,
                   let passBlend = stringValue(firstPass["blending"]) {
                    blendMode = SceneBlendMode.from(raw: passBlend)
                }
            }
            if texturePath == nil {
                texturePath = stringValue(matJSON["texture"])
            }
        }

        // Only treat as a solid color quad when no image/texture was resolved
        if kind != .particle && kind != .text && texturePath == nil && (objSolid || modelSolid) {
            kind = .solid
        }

        var effects: [SceneEffect] = []
        if let rawEffects = obj["effects"] as? [[String: Any]] {
            effects = rawEffects.compactMap { parseEffect($0) }
        }

        return SceneLayer(
            id: id,
            name: name,
            kind: kind,
            origin: origin,
            scale: scale,
            angles: angles,
            size: size,
            visible: visible,
            alpha: alpha,
            color: color,
            blendMode: blendMode,
            texturePath: texturePath,
            modelPath: modelPath,
            materialPath: materialPath,
            parallaxDepth: parallaxDepth,
            effects: effects,
            particleSystem: particleDef,
            textDefinition: textDef,
            soundTracks: soundTracks,
            order: index
        )
    }

    private static func firstNonEmptyString(_ candidates: Any?...) -> String? {
        for raw in candidates {
            if let s = stringValue(raw)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                return s
            }
        }
        return nil
    }

    private static func parseEffect(_ dict: [String: Any]) -> SceneEffect? {
        let rawType = (firstNonEmptyString(dict["file"], dict["type"], dict["name"]) ?? "").lowercased()
        let kind: SceneEffectKind
        if rawType.contains("waterflow") || rawType.contains("effects/waterflow") {
            kind = .waterflow
        } else if rawType.contains("scroll") {
            kind = .scroll
        } else if rawType.contains("shake") {
            kind = .shake
        } else if rawType.contains("water") || rawType.contains("wave") {
            kind = .waterwaves
        } else if rawType.contains("pulse") {
            kind = .pulse
        } else if rawType.contains("tint") {
            kind = .tint
        } else if rawType.contains("foliage") || rawType.contains("sway") {
            kind = .foliage
        } else if rawType.contains("godray") || rawType.contains("lightshaft") || rawType.contains("sunshaft") || rawType.contains("effects/rays") {
            kind = .godrays
        } else if rawType.contains("spin") {
            kind = .spin
        } else if rawType.contains("twirl") {
            kind = .twirl
        } else {
            return nil
        }

        // Merge constantshadervalues and locate mask/phase textures across ALL passes
        var params = dict
        var maskTexturePath: String?
        var phaseTexturePath: String?
        if let passes = dict["passes"] as? [[String: Any]] {
            for pass in passes {
                if let constants = pass["constantshadervalues"] as? [String: Any] {
                    for (k, v) in constants where params[k] == nil {
                        params[k] = v
                    }
                }
                if let textures = pass["textures"] as? [Any], textures.count >= 2 {
                    var fallbackMask: String?
                    for idx in 1..<textures.count {
                        if let candidate = firstNonEmptyString(textures[idx]) {
                            let lower = candidate.lowercased()
                            if lower.contains("phase") {
                                if phaseTexturePath == nil { phaseTexturePath = candidate }
                            } else if lower.contains("masks/") {
                                if maskTexturePath == nil { maskTexturePath = candidate }
                            } else if idx == 2 && kind == .waterflow && phaseTexturePath == nil {
                                phaseTexturePath = candidate
                            } else if fallbackMask == nil {
                                fallbackMask = candidate
                            }
                        }
                    }
                    if maskTexturePath == nil {
                        maskTexturePath = fallbackMask
                    }
                }
            }
        }
        if maskTexturePath == nil {
            maskTexturePath = firstNonEmptyString(params["mask"])
        }

        let visible = parseBoolBinding(params["visible"], default: true)
        let defaultSpeed: Float = (kind == .godrays || kind == .spin || kind == .twirl) ? 0.0 : (kind == .waterflow ? 0.2 : 1.0)
        let speedRaw = (kind == .foliage)
            ? (params["speeduv"] ?? params["speed"] ?? params["g_speed"])
            : (params["speed"] ?? params["g_speed"])
        let speed = parseFloatBinding(speedRaw, default: defaultSpeed)
        let speedX = floatValue(params["speedx"] ?? params["g_speedx"] ?? params["scrollx"]) ?? 0
        let speedY = floatValue(params["speedy"] ?? params["g_speedy"] ?? params["scrolly"]) ?? 0
        let defaultStrength: Float
        switch kind {
        case .tint: defaultStrength = 0.5
        case .waterwaves: defaultStrength = 0.12
        case .waterflow: defaultStrength = 0.15
        case .godrays: defaultStrength = 0.35
        default: defaultStrength = 1.0
        }
        let strength = parseFloatBinding(
            params["strength"] ?? params["intensity"] ?? params["g_intensity"] ?? params["u_intensity"] ?? params["amplitude"] ?? params["g_strength"],
            default: defaultStrength
        )
        let scale = floatValue(params["scale"] ?? params["g_scale"]) ?? 1.0
        let frequency = floatValue(params["frequency"] ?? params["roughness"] ?? params["g_frequency"]) ?? 1.0
        let minAlpha = floatValue(params["minalpha"] ?? params["min"]) ?? 0.45
        let maxAlpha = floatValue(params["maxalpha"] ?? params["max"]) ?? 1.0
        let color = parseColorBinding(params["color"] ?? params["g_color"], default: SIMD3<Float>(1, 1, 1))
        let defaultOrigin = (kind == .godrays) ? SIMD2<Float>(0.5, 0.5) : SIMD2<Float>(0.5, 0.85)
        let origin = parseVec2(params["center"] ?? params["g_center"] ?? params["origin"], default: defaultOrigin)
        let center = parseVec2(params["center"] ?? params["g_center"], default: SIMD2<Float>(0.5, 0.5))
        let direction = floatValue(params["direction"]) ?? 0.0
        let exponent = floatValue(params["exponent"]) ?? 1.0
        let amount = floatValue(params["amount"]) ?? 0.0
        let radius = floatValue(params["size"] ?? params["radius"]) ?? 0.5
        let angle = floatValue(params["angle"]) ?? 0.0
        let feather = floatValue(params["feather"]) ?? 0.01
        let ratio = floatValue(params["ratio"]) ?? 1.0
        let phase = floatValue(params["phase"]) ?? 0.0
        let threshold = floatValue(params["threshold"] ?? params["g_threshold"]) ?? 0.65
        let rayLength = floatValue(params["length"] ?? params["g_length"]) ?? 0.45
        let phaseScale = floatValue(params["phasescale"] ?? params["g_phasescale"]) ?? 1.0
        let power = floatValue(params["power"] ?? params["g_power"]) ?? 1.0
        let scrollDirection = floatValue(params["scrolldirection"] ?? params["g_scrolldirection"]) ?? 0.0

        return SceneEffect(
            kind: kind,
            visible: visible,
            speed: speed,
            speedX: speedX,
            speedY: speedY,
            strength: strength,
            scale: scale,
            frequency: frequency,
            minAlpha: minAlpha,
            maxAlpha: maxAlpha,
            color: color,
            origin: origin,
            center: center,
            direction: direction,
            exponent: exponent,
            amount: amount,
            radius: radius,
            angle: angle,
            feather: feather,
            ratio: ratio,
            phase: phase,
            maskTexturePath: maskTexturePath,
            threshold: threshold,
            rayLength: rayLength,
            phaseTexturePath: phaseTexturePath,
            phaseScale: phaseScale,
            power: power,
            scrollDirection: scrollDirection
        )
    }

    private static func resolveParticle(
        path: String,
        origin: SIMD2<Float>,
        archive: PKGArchive?,
        directoryURL: URL?,
        instanceOverride: [String: Any]? = nil
    ) -> SceneParticleDefinition {
        if let data = readAssetData(path: path, archive: archive, directoryURL: directoryURL),
           let dict = parseJSONObject(data) {
            return parseParticleDict(
                dict,
                defaultOrigin: origin,
                archive: archive,
                directoryURL: directoryURL,
                instanceOverride: instanceOverride
            )
        }
        return SceneParticleDefinition(origin: origin)
    }

    private static func parseParticleDict(
        _ dict: [String: Any],
        defaultOrigin: SIMD2<Float>,
        archive: PKGArchive? = nil,
        directoryURL: URL? = nil,
        instanceOverride: [String: Any]? = nil
    ) -> SceneParticleDefinition {
        var maxCount = Int(floatValue(dict["maxcount"] ?? dict["maxCount"]) ?? 120)
        var rate = parseFloatBinding(dict["rate"], default: 20)
        var lifetime = floatValue(dict["lifetime"]) ?? 6.0
        var lifetimeVariance = floatValue(dict["lifetimeVariance"] ?? dict["lifetimevariance"]) ?? 2.0
        var speed = parseFloatBinding(dict["speed"], default: 1.0)
        var size = floatValue(dict["size"]) ?? 18.0
        var sizeVariance = floatValue(dict["sizeVariance"] ?? dict["sizevariance"]) ?? 0.5
        var startAlpha = floatValue(dict["startAlpha"] ?? dict["startalpha"]) ?? 0.0
        var endAlpha = floatValue(dict["endAlpha"] ?? dict["endalpha"]) ?? 0.85
        var color = parseColorBinding(dict["color"], default: SIMD3<Float>(0.55, 0.85, 1.0))
        var secondaryColor = parseVec3(dict["secondaryColor"] ?? dict["color2"], default: SIMD3<Float>(0.75, 0.55, 1.0))
        var origin = parseVec2(dict["origin"], default: defaultOrigin)
        var spread = parseVec2(dict["spread"], default: SIMD2<Float>(1920, 1080))
        var velocity = parseVec2(dict["velocity"], default: SIMD2<Float>(0, 20))
        var gravity = parseVec2(dict["gravity"], default: .zero)
        var turbulence = floatValue(dict["turbulence"]) ?? 14.0
        var drag = floatValue(dict["drag"]) ?? 0.02
        var texturePath = stringValue(dict["texture"])
        var additive = boolValue(dict["additive"]) ?? true

        // Resolve real Wallpaper Engine particles/*.json material reference
        if let matPath = firstNonEmptyString(dict["material"]),
           let matData = readAssetData(path: matPath, archive: archive, directoryURL: directoryURL),
           let matJSON = parseJSONObject(matData) {
            if let passes = matJSON["passes"] as? [[String: Any]], let firstPass = passes.first {
                if texturePath == nil, let textures = firstPass["textures"] as? [Any],
                   let firstTex = firstNonEmptyString(textures.first) {
                    texturePath = firstTex
                }
                if dict["additive"] == nil, let blending = stringValue(firstPass["blending"])?.lowercased() {
                    additive = (blending == "additive" || blending == "add")
                }
            }
            if texturePath == nil {
                texturePath = firstNonEmptyString(matJSON["texture"])
            }
        }

        // Real WE `emitter` array
        if let emitters = dict["emitter"] as? [[String: Any]], let emitter = emitters.first {
            if dict["rate"] == nil, emitter["rate"] != nil {
                rate = parseFloatBinding(emitter["rate"], default: 20)
            }
            if dict["spread"] == nil, let distMax = emitter["distancemax"] {
                let comps = parseFloatComponents(distMax)
                if comps.count == 1 {
                    let d = max(0, comps[0])
                    spread = SIMD2<Float>(d * 2.0, d * 2.0)
                } else if comps.count >= 2 {
                    let dVec = SIMD2<Float>(max(0, comps[0]), max(0, comps[1]))
                    if dVec.x > 0 || dVec.y > 0 {
                        spread = dVec * 2.0
                    }
                }
            }
            if dict["origin"] == nil, let emOrigin = emitter["origin"] {
                origin = parseVec2(emOrigin, default: origin)
            }
        }

        // Real WE `initializer` array
        if let initializers = dict["initializer"] as? [[String: Any]] {
            for initDict in initializers {
                let name = (stringValue(initDict["name"]) ?? "").lowercased()
                switch name {
                case "lifetimerandom":
                    if let lo = floatValue(initDict["min"]), let hi = floatValue(initDict["max"]) {
                        lifetime = (lo + hi) * 0.5
                        lifetimeVariance = max(0, (hi - lo) * 0.5)
                    }
                case "sizerandom":
                    if let lo = floatValue(initDict["min"]), let hi = floatValue(initDict["max"]) {
                        let mid = max(1, (lo + hi) * 0.5)
                        size = mid
                        sizeVariance = max(0, min((hi - lo) * 0.5 / mid, 0.95))
                    }
                case "colorrandom":
                    if let rawMin = initDict["min"] {
                        let c1 = normalizeColorVec3(parseVec3(rawMin, default: color.defaultValue))
                        color = PropertyBinding(userKey: color.userKey, defaultValue: c1)
                    }
                    if let rawMax = initDict["max"] {
                        secondaryColor = normalizeColorVec3(parseVec3(rawMax, default: secondaryColor))
                    }
                case "alpharandom":
                    if let lo = floatValue(initDict["min"]), let hi = floatValue(initDict["max"]) {
                        startAlpha = min(max(lo, 0), 1)
                        endAlpha = min(max(hi, 0), 1)
                    }
                case "velocityrandom":
                    if let rawMin = initDict["min"], let rawMax = initDict["max"] {
                        let vMin = parseVec2(rawMin, default: velocity)
                        let vMax = parseVec2(rawMax, default: velocity)
                        velocity = (vMin + vMax) * 0.5
                    }
                default:
                    break
                }
            }
        }

        // Real WE `operator` array
        if let operators = dict["operator"] as? [[String: Any]] {
            for opDict in operators {
                let name = (stringValue(opDict["name"]) ?? "").lowercased()
                switch name {
                case "movement":
                    if let d = floatValue(opDict["drag"]) {
                        drag = d
                    }
                    if let rawGrav = opDict["gravity"] {
                        gravity = parseVec2(rawGrav, default: gravity)
                    }
                case "turbulence":
                    if let s = floatValue(opDict["scale"] ?? opDict["speed"]) {
                        turbulence = s
                    }
                default:
                    break
                }
            }
        }

        // Per-instance overrides from scene object `instanceoverride`
        if let ov = instanceOverride {
            if let rateMul = floatValue(ov["rate"]) {
                rate = PropertyBinding(userKey: rate.userKey, defaultValue: max(0, rate.defaultValue * rateMul))
            }
            if let sizeMul = floatValue(ov["size"]) {
                size = max(1, size * sizeMul)
            }
            if let speedMul = floatValue(ov["speed"]) {
                speed = PropertyBinding(userKey: speed.userKey, defaultValue: max(0.01, speed.defaultValue * speedMul))
            }
            if let lifeMul = floatValue(ov["lifetime"]) {
                lifetime = max(0.2, lifetime * lifeMul)
                lifetimeVariance = max(0, lifetimeVariance * lifeMul)
            }
            if let countMul = floatValue(ov["count"]) {
                maxCount = Int((Float(maxCount) * max(0, countMul)).rounded())
            }
            if let alphaMul = floatValue(ov["alpha"]) {
                endAlpha = min(max(endAlpha * alphaMul, 0), 1)
            }
            if let rawColorN = ov["colorn"] {
                let c = normalizeColorVec3(parseVec3(rawColorN, default: color.defaultValue))
                color = PropertyBinding(userKey: color.userKey, defaultValue: c)
                secondaryColor = c
            }
        }

        // Detect ropetrail renderer for velocity-aligned streak particles
        var isRopeTrail = false
        if let renderers = dict["renderer"] as? [[String: Any]],
           let firstRenderer = renderers.first,
           let rName = stringValue(firstRenderer["name"])?.lowercased(),
           rName.contains("rope") || rName.contains("trail") {
            isRopeTrail = true
        }

        return SceneParticleDefinition(
            maxCount: max(1, min(maxCount, 4096)),
            rate: rate,
            lifetime: max(0.2, lifetime),
            lifetimeVariance: max(0, lifetimeVariance),
            speed: speed,
            size: max(1, size),
            sizeVariance: max(0, min(sizeVariance, 0.95)),
            startAlpha: startAlpha,
            endAlpha: endAlpha,
            color: color,
            secondaryColor: secondaryColor,
            origin: origin,
            spread: spread,
            velocity: velocity,
            gravity: gravity,
            turbulence: turbulence,
            drag: drag,
            texturePath: texturePath,
            additive: additive,
            isRopeTrail: isRopeTrail
        )
    }

    private static func normalizeColorVec3(_ v: SIMD3<Float>) -> SIMD3<Float> {
        if v.x > 1.0 || v.y > 1.0 || v.z > 1.0 {
            return SIMD3<Float>(min(max(v.x / 255.0, 0), 1), min(max(v.y / 255.0, 0), 1), min(max(v.z / 255.0, 0), 1))
        }
        return SIMD3<Float>(min(max(v.x, 0), 1), min(max(v.y, 0), 1), min(max(v.z, 0), 1))
    }

    private static func parseTextDict(_ dict: [String: Any], layerObj: [String: Any] = [:]) -> SceneTextDefinition {
        let text = parseStringBinding(dict["value"] ?? dict["text"], default: "")
        let fontName = stringValue(dict["font"] ?? layerObj["font"]) ?? "SF Pro Display"
        let fontSize = floatValue(dict["pointsize"] ?? dict["fontSize"] ?? layerObj["pointsize"] ?? layerObj["fontSize"]) ?? 84
        let color = parseColorBinding(dict["color"] ?? layerObj["color"], default: SIMD3<Float>(1, 1, 1))

        // Detect both explicit `isClock`/`clock` flags and Wallpaper Engine SceneScript live clocks
        var isClock = boolValue(dict["isClock"] ?? dict["clock"]) ?? false
        var clock24h = parseBoolBinding(dict["use24h"] ?? dict["clockFormat24h"], default: true)
        var showSeconds = boolValue(dict["showSeconds"]) ?? false
        var delimiter = ":"

        if let script = dict["script"] as? String {
            if script.contains("new Date()") && (script.contains("getHours") || script.contains("getMinutes")) {
                isClock = true
            }
        }
        if let scriptProps = dict["scriptproperties"] as? [String: Any] {
            if let raw24 = scriptProps["use24hFormat"] {
                clock24h = parseBoolBinding(raw24, default: true)
            }
            if let rawSec = scriptProps["showSeconds"] {
                showSeconds = boolValue(rawSec) ?? showSeconds
            }
            if let rawDelim = stringValue(scriptProps["delimiter"]), !rawDelim.isEmpty {
                delimiter = rawDelim
            }
        }

        return SceneTextDefinition(
            text: text,
            fontName: fontName,
            fontSize: fontSize,
            color: color,
            isClock: isClock,
            clockFormat24h: clock24h,
            showSeconds: showSeconds,
            clockDelimiter: delimiter
        )
    }

    // MARK: - PropertyBinding Parsers

    private static func parseFloatBinding(_ raw: Any?, default defaultValue: Float) -> PropertyBinding<Float> {
        if let dict = raw as? [String: Any] {
            let userKey = stringValue(dict["user"])
            let val = floatValue(dict["value"]) ?? defaultValue
            return PropertyBinding(userKey: userKey, defaultValue: val)
        }
        return PropertyBinding(defaultValue: floatValue(raw) ?? defaultValue)
    }

    private static func parseBoolBinding(_ raw: Any?, default defaultValue: Bool) -> PropertyBinding<Bool> {
        if let dict = raw as? [String: Any] {
            let userKey = stringValue(dict["user"])
            let val = boolValue(dict["value"]) ?? defaultValue
            return PropertyBinding(userKey: userKey, defaultValue: val)
        }
        return PropertyBinding(defaultValue: boolValue(raw) ?? defaultValue)
    }

    private static func parseColorBinding(_ raw: Any?, default defaultValue: SIMD3<Float>) -> PropertyBinding<SIMD3<Float>> {
        if let dict = raw as? [String: Any] {
            let userKey = stringValue(dict["user"])
            let val = dict["value"].map { parseVec3($0, default: defaultValue) } ?? defaultValue
            return PropertyBinding(userKey: userKey, defaultValue: val)
        }
        return PropertyBinding(defaultValue: raw.map { parseVec3($0, default: defaultValue) } ?? defaultValue)
    }

    private static func parseStringBinding(_ raw: Any?, default defaultValue: String) -> PropertyBinding<String> {
        if let dict = raw as? [String: Any] {
            let userKey = stringValue(dict["user"])
            let val = stringValue(dict["value"]) ?? defaultValue
            return PropertyBinding(userKey: userKey, defaultValue: val)
        }
        return PropertyBinding(defaultValue: stringValue(raw) ?? defaultValue)
    }

    // MARK: - Primitive JSON Helpers

    private static func parseJSONObject(_ data: Data) -> [String: Any]? {
        let sanitized = ProjectJSONParser.sanitizeJSON(data)
        return (try? JSONSerialization.jsonObject(with: sanitized, options: [.fragmentsAllowed])) as? [String: Any]
    }

    private static func stringValue(_ raw: Any?) -> String? {
        if let s = raw as? String { return s }
        if let n = raw as? NSNumber { return n.stringValue }
        return nil
    }

    private static func floatValue(_ raw: Any?) -> Float? {
        if let f = raw as? Float { return f }
        if let d = raw as? Double { return Float(d) }
        if let n = raw as? NSNumber { return n.floatValue }
        if let s = raw as? String { return Float(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    private static func boolValue(_ raw: Any?) -> Bool? {
        if let b = raw as? Bool { return b }
        if let n = raw as? NSNumber { return n.boolValue }
        if let s = raw as? String {
            let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower == "true" || lower == "1" { return true }
            if lower == "false" || lower == "0" { return false }
        }
        return nil
    }
}
