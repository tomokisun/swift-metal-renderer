import Metal
import simd
import Foundation

public struct ShadowBlur: Equatable, Sendable {
    public var metersPerMeterOfDrop: Float
    public var widestMeters: Float

    public init(metersPerMeterOfDrop: Float, widestMeters: Float) {
        self.metersPerMeterOfDrop = metersPerMeterOfDrop
        self.widestMeters = widestMeters
    }

    var isValid: Bool {
        metersPerMeterOfDrop.isFinite && metersPerMeterOfDrop >= 0 && widestMeters.isFinite && widestMeters > 0
    }
}

/// A directional light. Elevation is measured above the horizon.
public struct Sun: Sendable {
    /// The angle in degrees from +Z toward +X.
    public var azimuth: Float
    /// The height angle in degrees.
    public var elevation: Float
    /// The scale of direct illumination. Set to zero to disable direct sun.
    public var intensity: Float
    /// The apparent radius of the solar disk in degrees for ray-traced shadows.
    public var angularRadius: Float
    /// The center of the orthographic shadow map.
    public var shadowCenter: SIMD3<Float>
    /// Half the width of the shadow map in world units.
    public var shadowRadius: Float
    public var shadowBlur: ShadowBlur?
    public var stillShadows: [StillShadow] = []
    /// The direction from a surface toward the light.
    public var direction: SIMD3<Float> {
        let a = azimuth * (.pi / 180)
        let e = elevation * (.pi / 180)
        return [sin(a) * cos(e), sin(e), cos(a) * cos(e)]
    }

    /// Creates a sun and a shadow volume.
    public init(
        azimuth: Float = 45, elevation: Float = 35,
        shadowCenter: SIMD3<Float> = .zero, shadowRadius: Float = 30, intensity: Float = 1,
        angularRadius: Float = 0.53
    ) {
        self.azimuth = azimuth
        self.elevation = elevation
        self.shadowCenter = shadowCenter
        self.shadowRadius = shadowRadius
        self.intensity = intensity
        self.angularRadius = angularRadius
    }
}

/// A local, unshadowed inverse-square light with a smooth cutoff.
public struct PointLight: Sendable {
    /// The emitting point in world coordinates.
    public var position: SIMD3<Float>
    /// The linear RGB intensity at a distance of one world unit before cutoff.
    public var intensity: SIMD3<Float>
    /// The distance at which the light fades to zero.
    public var range: Float

    /// Creates a local light.
    public init(position: SIMD3<Float>, intensity: SIMD3<Float>, range: Float = 10) {
        self.position = position
        self.intensity = intensity
        self.range = range
    }
}

/// A rectangular emitter for path tracing. Its normal is the cross product of the half axes.
public struct AreaLight: Sendable {
    /// The center of the panel.
    public var center: SIMD3<Float>
    /// One vector from the center to the midpoint of an edge.
    public var halfU: SIMD3<Float>
    /// The perpendicular half-axis of the panel.
    public var halfV: SIMD3<Float>
    /// The linear RGB radiance emitted from its front face.
    public var radiance: SIMD3<Float>

    /// Whether both sides of the panel radiate.
    public var isTwoSided = false
    /// Whether a camera ray can see the emitting panel directly.
    public var isVisibleToCamera = true

    /// Creates a one-sided rectangular light.
    public init(center: SIMD3<Float>, halfU: SIMD3<Float>, halfV: SIMD3<Float>, radiance: SIMD3<Float>) {
        self.center = center
        self.halfU = halfU
        self.halfV = halfV
        self.radiance = radiance
    }
}

/// How water droplets scatter the light reaching each visible cloud sample.
public enum CloudLighting: UInt32, Sendable, CaseIterable {
    /// Direct sunlight after extinction. Useful as a control image.
    case single
    /// Direct sunlight and learned multiple-scattering terms for sunlight and skylight.
    case neural
    /// A low-cost analytical approximation for comparison.
    case approximate
}

/// A finite layer of participating media, measured along the world Y axis.
public struct CloudLayer: Sendable {
    /// The shape of the layer.
    public enum Shape: UInt32, Sendable {
        /// Discrete groups of billowing clouds.
        case cumulus
        /// A rolling continuous deck.
        case stratiform
    }
    /// The altitude of the cloud base.
    public var base: Float
    /// The height of the layer above its base.
    public var thickness: Float
    /// The fraction of sky covered by clouds, between zero and one.
    public var coverage: Float
    /// The extinction multiplier.
    public var density: Float
    /// The horizontal frequency of cloud cells relative to the layer thickness.
    public var cellFrequency: Float
    /// Horizontal displacement of the layer at time zero.
    public var offset: SIMD2<Float>
    /// Horizontal wind in world units per second.
    public var wind: SIMD2<Float>

    /// The procedural cloud profile.
    public var shape: Shape
    /// The shading model for this bank.
    public var lighting: CloudLighting
    /// A repeatable layout seed.
    public var seed: UInt32

    /// Creates a moving bank of clouds.
    public init(
        base: Float, thickness: Float, coverage: Float = 0.5,
        density: Float = 1, wind: SIMD2<Float> = [8, 0], offset: SIMD2<Float> = .zero, cellFrequency: Float = 1,
        shape: Shape = .cumulus, lighting: CloudLighting = .neural, seed: UInt32 = 31
    ) {
        self.base = base
        self.thickness = thickness
        self.coverage = coverage
        self.density = density
        self.wind = wind
        self.offset = offset
        self.cellFrequency = cellFrequency
        self.shape = shape
        self.lighting = lighting
        self.seed = seed
    }
}

/// A horizontal ocean surface over scene geometry.
public struct Ocean: Sendable {
    /// The water level on the Y axis.
    public var level: Float
    /// The relative wave amplitude.
    public var waves: Float
    /// The relative rate of light absorption.
    public var absorption: Float

    /// Creates a sheet of water with animated waves.
    public init(level: Float = 0, waves: Float = 1, absorption: Float = 1) {
        self.level = level
        self.waves = waves
        self.absorption = absorption
    }
}

/// A set of surface parameters for one batch of instances.
public struct Material {
    /// The built-in procedural surface applied before lighting.
    public enum Surface: UInt32, Sendable {
        /// An opaque material using the supplied color and optional texture.
        case standard
        /// Layered weathered rock with snow on upward-facing slopes.
        case alpine
        /// A blend of green grass and dry patches.
        case meadow
        /// Ripples, shoals and patches of coral.
        case seabed
        /// Fine-grained sediment.
        case soil
        /// Fractured rock.
        case stone
        /// Leaves with light transmission.
        case leaves
        /// Wind-bent blades with the UV's V axis running from root to tip.
        case grass
        /// Fine pores, uneven pigmentation and short-range RGB diffusion of direct illumination.
        case skin
        /// Fine satin finish with directional polishing marks in UV space.
        case satin
    }

    /// The procedural surface type.
    public var surface: Surface
    /// The base reflectance in linear RGB.
    public var color: SIMD3<Float>
    /// The microfacet roughness between zero and one.
    public var roughness: Float
    /// The metallic fraction between zero and one.
    public var metallic: Float
    /// An optional 2D color map sampled at the mesh UV coordinates.
    public var texture: MTLTexture?
    /// A tangent-space normal map in a linear format, with positive green along the bitangent.
    public var normalMap: MTLTexture?
    /// A linear texture packing occlusion, roughness and metalness in RGB, respectively.
    public var surfaceMap: MTLTexture?
    /// The tangent-space normal amplitude.
    public var normalStrength: Float = 1
    /// The UV repetition count along each axis.
    public var uvScale: SIMD2<Float> = .one
    /// The world-space pattern frequency multiplier.
    public var frequency: Float

    /// Emitted linear radiance.
    public var emission: SIMD3<Float> = .zero
    /// When set, the path tracer treats this as solid glass with the given index of refraction.
    public var refractionIndex: Float?
    /// Dielectric specular strength. Zero selects a Lambertian diffuse lobe.
    public var specular: Float = 1
    public var alphaCutoff: Float?
    public var fur: Fur?
    public var translucency: Float = 0
    public var transmittedTint: SIMD3<Float> = .one

    /// Creates an opaque material with optional procedural detail.
    public init(
        _ surface: Surface = .standard, color: SIMD3<Float> = [1, 1, 1],
        roughness: Float = 0.65, metallic: Float = 0,
        texture: MTLTexture? = nil, normalMap: MTLTexture? = nil,
        surfaceMap: MTLTexture? = nil, frequency: Float = 1
    ) {
        self.surface = surface
        self.color = color
        self.roughness = roughness
        self.metallic = metallic
        self.texture = texture
        self.normalMap = normalMap
        self.surfaceMap = surfaceMap
        self.frequency = frequency
    }

    public init(
        _ surface: Surface = .standard, color: SIMD3<Float> = .one,
        roughness: Float = 0.65, translucency: Float, transmittedTint: SIMD3<Float> = .one,
        texture: MTLTexture? = nil, normalMap: MTLTexture? = nil,
        surfaceMap: MTLTexture? = nil, frequency: Float = 1
    ) {
        self.init(
            surface, color: color, roughness: roughness, texture: texture, normalMap: normalMap,
            surfaceMap: surfaceMap, frequency: frequency)
        self.translucency = translucency
        self.transmittedTint = transmittedTint
    }
}

extension Material {
    var usesTransmission: Bool {
        translucency > 0 || (transmittedTint != .one && (surface == .leaves || surface == .grass))
    }

    var hasValidTransmission: Bool {
        guard (0...1).contains(translucency), length_squared(transmittedTint).isFinite,
            transmittedTint.min() >= 0
        else { return false }
        return !usesTransmission || (metallic == 0 && surface != .skin && refractionIndex == nil)
    }

    var transmission: SIMD4<Float> { SIMD4(transmittedTint, translucency) }

    var hasValidFur: Bool {
        guard let fur else { return true }
        return fur.sheen.isValid && surfaceMap != nil && alphaCutoff == nil && !usesTransmission
    }
}

/// A translation, rotation, and nonuniform scale with an optional color tint.
public struct Instance: Sendable {
    /// The offset in the parent coordinate space.
    public var position: SIMD3<Float>
    /// The orientation about the local origin.
    public var rotation: simd_quatf
    /// The lengths of the transformed basis vectors.
    public var scale: SIMD3<Float>
    /// A multiplier for the object's diffuse color.
    public var tint: SIMD3<Float>

    /// Creates an instance. The default transform is the identity.
    public init(
        position: SIMD3<Float> = .zero, rotation: simd_quatf = .init(angle: 0, axis: [0, 1, 0]),
        scale: SIMD3<Float> = .one, tint: SIMD3<Float> = .one
    ) {
        self.position = position
        self.rotation = rotation
        self.scale = scale
        self.tint = tint
    }
}

/// An indexed mesh and its instances, resident on one Metal device.
public struct Model {
    let geometryID = UUID()
    let vertices: MTLBuffer
    let indices: MTLBuffer
    let instances: MTLBuffer
    let indexCount: Int
    let vertexCount: Int
    let isDeformable: Bool
    var isSilhouette = false
    /// The number of instances in this batch.
    public let instanceCount: Int
    /// The surface applied to every instance.
    public var material: Material
    /// A mutable parent transform applied after the instance transforms.
    public var transform = Instance()
    /// Whether this model casts shadows onto the scene.
    public var castsShadow = true
    /// Whether the camera sees this model. A hidden model still casts its shadow.
    public var isVisible = true
    /// Whether to draw back faces as well as front faces.
    public var isDoubleSided = false
    public var revision = 0
    public var vertexColors: VertexColors?
    public var visibleBeyond: Float?
    public var matte: Matte?
    var neighbors: MTLBuffer?
    public var past = Past.same

    /// The number of triangles in the batch before culling.
    public var triangleCount: Int { indexCount / 3 * instanceCount }
}

public struct Matte: Hashable, Sendable {
    public var coverage: Float
    public var looseness: Float

    public init(coverage: Float = 1, looseness: Float = 0) {
        self.coverage = coverage
        self.looseness = looseness
    }
}

public struct VertexColors {
    public enum Alpha: Sendable {
        case ignored
        case skyVisibility
    }

    let buffer: MTLBuffer
    let count: Int
    public var alpha: Alpha = .ignored
}

public struct Capsule: Equatable, Sendable {
    public var start: SIMD3<Float>
    public var end: SIMD3<Float>
    public var startRadius: Float
    public var endRadius: Float

    public init(from start: SIMD3<Float>, to end: SIMD3<Float>, startRadius: Float, endRadius: Float) {
        self.start = start
        self.end = end
        self.startRadius = startRadius
        self.endRadius = endRadius
    }

    var isValid: Bool {
        length_squared(start).isFinite && length_squared(end).isFinite && startRadius.isFinite
            && endRadius.isFinite && startRadius > 0 && endRadius > 0
    }
}

public struct Occluder: Equatable, Sendable {
    public static let limit = 32
    public static let capsuleLimit = 128

    public var capsules: [Capsule]
    public var reach: Float
    public var skin: Float

    public init(capsules: [Capsule], reach: Float = 6, skin: Float = 0.08) {
        self.capsules = capsules
        self.reach = reach
        self.skin = skin
    }
}

extension Occluder {
    var isValid: Bool {
        reach.isFinite && reach > 0 && skin.isFinite && skin > 0
            && capsules.allSatisfy(\.isValid)
    }
}

public struct BakedLamp: Equatable, Sendable {
    public var position: SIMD3<Float>
    public var intensity: SIMD3<Float>
    public var range: Float
    public var radius: Float

    public init(position: SIMD3<Float>, intensity: SIMD3<Float>, range: Float, radius: Float) {
        self.position = position
        self.intensity = intensity
        self.range = range
        self.radius = radius
    }

    var isValid: Bool {
        length_squared(position).isFinite && length_squared(intensity).isFinite && intensity.min() >= 0
            && range.isFinite && range > 0 && radius.isFinite && radius > 0
    }
}

public struct BakedLight: Equatable, Sendable {
    public static let lampLimit = 8

    public var fill: SIMD3<Float>
    public var lamps: [BakedLamp]

    public init(fill: SIMD3<Float>, lamps: [BakedLamp]) {
        self.fill = fill
        self.lamps = lamps
    }

    var isValid: Bool {
        length_squared(fill).isFinite && fill.min() >= 0 && lamps.count <= Self.lampLimit
            && lamps.allSatisfy(\.isValid)
    }
}

public struct Focus: Equatable, Sendable {
    public var distance: Float
    public var apertureRadius: Float

    public init(distance: Float, apertureRadius: Float) {
        self.distance = distance
        self.apertureRadius = apertureRadius
    }

    var isValid: Bool {
        distance.isFinite && distance > 0 && apertureRadius.isFinite && apertureRadius >= 0
    }
}

public struct HazeColor: Equatable, Sendable {
    public var awayFromSun: SIMD3<Float>
    public var towardSun: SIMD3<Float>

    public init(awayFromSun: SIMD3<Float>, towardSun: SIMD3<Float>) {
        self.awayFromSun = awayFromSun
        self.towardSun = towardSun
    }
}

/// The reusable geometry and environmental effects for a frame.
public struct Scene {
    /// The batches submitted to Metal.
    public var models: [Model]
    /// The main light and its shadow projection.
    public var sun: Sun
    /// Up to 64 local lights, in addition to the sun.
    public var lights: [PointLight]
    /// Rectangular sources, integrated stochastically by the ray tracers.
    public var areaLights: [AreaLight] = []
    /// Uniform environment radiance. A nil value selects the procedural sky.
    public var environment: SIMD3<Float>?
    public var occluders: [Occluder] = []
    public var bakedLight: BakedLight?
    public var plate: Plate?
    public var skylightField: SkylightField?
    public var filtersReflections = false
    public var focus: Focus?
    /// An optional volumetric cloud layer.
    public var clouds: CloudLayer?
    /// An optional ocean.
    public var ocean: Ocean?
    /// A latitude-longitude light probe. Takes precedence over the sky and constant environment.
    public var environmentMap: EnvironmentMap?
    /// The physical atmospheric profile for the procedural sky.
    public var atmosphere = Atmosphere()
    /// The exponential aerial extinction coefficient per world unit.
    public var haze: Float
    public var hazeColor: HazeColor?
    /// The exposure offset in photographic stops.
    public var exposure: Float

    /// Creates a scene with a procedural sky.
    public init(
        models: [Model] = [], sun: Sun = Sun(), lights: [PointLight] = [], clouds: CloudLayer? = nil,
        ocean: Ocean? = nil, haze: Float = 0.00015, exposure: Float = 0
    ) {
        self.models = models
        self.sun = sun
        self.lights = lights
        self.clouds = clouds
        self.ocean = ocean
        self.haze = haze
        self.exposure = exposure
    }
}

extension Scene {
    var allowsParallelProjection: Bool { clouds == nil && ocean == nil && focus == nil && plate == nil }
}

extension Scene {
    var isLitOnlyByItsSurroundings: Bool {
        environmentMap != nil && filtersReflections && lights.isEmpty && areaLights.isEmpty && bakedLight == nil
            && ocean == nil && clouds == nil && plate == nil && skylightField == nil && sun.shadowBlur == nil
    }
}
