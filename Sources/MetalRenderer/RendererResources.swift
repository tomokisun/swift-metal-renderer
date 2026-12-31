import Foundation
import Metal
import simd

/// An error detected during setup, resource validation or drawing.
public enum RenderError: Error, LocalizedError, Equatable {
    /// No Metal device was available.
    case unavailable
    /// A GPU resource or command encoder could not be created.
    case allocation(String)
    /// The chosen device cannot run the Metal ray-tracing kernels.
    case rayTracingUnavailable
    /// The path-tracing request uses incompatible geometry or invalid settings.
    case invalidTrace
    /// The shader bundle is absent or damaged.
    case shader(String)
    /// A mesh contains missing, out-of-range, or invalid triangles.
    case invalidMesh
    /// A model has no instances or has an invalid transform.
    case invalidInstance
    /// A resource belongs to another device or has an incompatible format.
    case invalidResource
    /// A scene has more than 64 lights or an invalid intensity or range.
    case invalidLights
    case upscalingUnavailable
    /// A GPU command failed after submission.
    case execution(String)

    /// A description suitable for display in the viewer.
    public var errorDescription: String? {
        switch self {
        case .rayTracingUnavailable: "このデバイスは Metal レイトレーシングに対応していません。"
        case .upscalingUnavailable: "このデバイスは MetalFX の時間方向の拡大に対応していません。"
        case .invalidTrace: "ジオメトリ、光源またはパストレーシングの設定が不正です。"
        case .unavailable: "Metal 対応の GPU が見つかりません。"
        case let .allocation(name): "Metal リソースを確保できませんでした（\(name)）。"
        case let .shader(name): "シェーダーを読み込めませんでした（\(name)）。"
        case .invalidMesh: "頂点または三角形インデックスが不正です。"
        case .invalidInstance: "インスタンスの数または変換が不正です。"
        case .invalidLights: "光源の数、位置、強度または範囲が不正です。"
        case .invalidResource: "デバイス、テクスチャ形式またはサイズが不正です。"
        case let .execution(reason): "GPU の実行に失敗しました。\(reason)"
        }
    }
}

/// Resolution of secondary effects. The output always matches the destination size.
public enum RenderQuality: String, Sendable, CaseIterable {
    /// Lower-resolution clouds and shadows for mobile GPUs.
    case fast
    /// Half-resolution volumetrics for interactive use.
    case balanced
    /// Full-resolution clouds and fine shadow filtering.
    case high

    var shadowSize: Int {
        switch self {
        case .fast: 1024;
        case .balanced: 2048;
        case .high: 4096
        }
    }
    var cloudDivisor: Int {
        switch self {
        case .fast: 3;
        case .balanced: 2;
        case .high: 1
        }
    }
    var cloudSteps: Float {
        switch self {
        case .fast: 32;
        case .balanced: 52;
        case .high: 88
        }
    }
}

/// A final or diagnostic view of the scene.
public enum RenderMode: UInt32, CaseIterable, Sendable {
    /// Fully lit, tone-mapped color.
    case shaded
    /// World-space normals.
    case normals
    /// Logarithmic camera distance.
    case depth
    /// Direct-light visibility.
    case shadows
    /// Triangle edges.
    case wireframe
}

// These records match the layouts in Shared.h. All frame fields are 16-byte aligned.
struct FrameUniforms {
    var viewProjection, shadowMatrix: simd_float4x4
    var camera, right, up, forward, sun, atmosphere, clouds, water, options, environment, illumination, sky, solar,
        volume, hazeAwayAndPresence, hazeToward: V4
    var sampling = V4.zero

    init(
        scene: Scene, camera view: Camera, time: Float, width: Int, height: Int,
        mode: RenderMode, quality: RenderQuality
    ) {
        let aspect = Float(width) / Float(height)
        let layer = scene.clouds
        let sea = scene.ocean
        let frequency = max(0.25, min(4, layer?.cellFrequency ?? 1))
        let span = (layer?.shape == .stratiform ? Float(10.5) : 10.8) / frequency
        volume = [
            span, Float(layer?.shape.rawValue ?? 0), Float(layer?.lighting.rawValue ?? 0),
            (layer?.shape == .stratiform ? 51 : 116) * max(0, layer?.density ?? 0),
        ]
        let wind = (layer?.offset ?? .zero) + (layer?.wind ?? .zero) * time
        viewProjection = view.viewProjection(aspectRatio: aspect)
        shadowMatrix = scene.sun.shadowMatrix
        camera = V4(view.position, time)
        right = V4(view.right * (view.halfHeight * aspect), 1 / Float(width))
        up = V4(view.up * view.halfHeight, 1 / Float(height))
        forward = V4(view.forward, view.depthTerms.x)
        sun = V4(scene.sun.direction, view.depthTerms.y)
        atmosphere = [scene.haze, exp2(scene.exposure), scene.sun.shadowRadius, Float(mode.rawValue)]
        clouds = [layer?.base ?? 0, max(1, layer?.thickness ?? 1), layer?.coverage ?? 0, layer?.density ?? 0]
        water = [sea?.level ?? 0, sea?.waves ?? 0, sea?.absorption ?? 0, sea == nil ? 0 : 1]
        options = [wind.x, wind.y, quality.cloudSteps, view.far]
        environment = V4(scene.environment ?? .zero, scene.environment == nil ? 0 : 1)
        if let map = scene.environmentMap {
            let a = map.rotation * Float.pi / 180
            environment = [sin(a), cos(a), map.intensity, 2]
        }
        sky = scene.atmosphere.profile(altitude: view.position.y)
        let transmittance = scene.atmosphere.transmittance(
            altitude: view.position.y, elevation: scene.sun.direction.y)
        solar = V4(transmittance * V3(1.16, 1.14, 1.12), 0)
        illumination = [
            scene.sun.intensity, scene.sun.angularRadius * (.pi / 180), view.near,
            max(0.05, layer?.cellFrequency ?? 1),
        ]
        hazeAwayAndPresence = V4(scene.hazeColor?.awayFromSun ?? .zero, scene.hazeColor == nil ? 0 : 1)
        hazeToward = V4(scene.hazeColor?.towardSun ?? .zero, 0)
    }
}

struct OccluderRecord {
    let sphere: V4
    let first, count: UInt32
    let reach, skin: Float

    init(_ body: Occluder, first: Int) {
        var low = V3(repeating: .infinity), high = V3(repeating: -.infinity)
        for part in body.capsules {
            for (point, radius) in [(part.start, part.startRadius), (part.end, part.endRadius)] {
                low = simd_min(low, point - radius * body.reach)
                high = simd_max(high, point + radius * body.reach)
            }
        }
        let center = (low + high) / 2
        let radius = body.capsules.reduce(Float(0)) { bound, part in
            max(
                bound, distance(center, part.start) + part.startRadius * body.reach,
                distance(center, part.end) + part.endRadius * body.reach)
        }
        sphere = V4(center, radius * radius)
        self.first = UInt32(first)
        count = UInt32(body.capsules.count)
        reach = body.reach
        skin = body.skin
    }
}

extension BakedLight {
    private static let luminance = V3(0.2126, 0.7152, 0.0722)

    var record: [V4] {
        [V4(dot(fill, Self.luminance), Float(lamps.count), 0, 0)]
            + lamps.flatMap {
                [V4($0.position, $0.range), V4(dot($0.intensity, Self.luminance), $0.radius, 0, 0)]
            } + Array(repeating: .zero, count: 2 * (Self.lampLimit - lamps.count))
    }
}

extension Capsule {
    var record: [V4] {
        let axis = end - start
        let shape = SIMD2<Float16>(Float16(endRadius - startRadius), Float16(1 / max(length_squared(axis), 1e-4)))
        return [V4(start, startRadius), V4(axis, unsafeBitCast(shape, to: Float.self))]
    }
}

struct DrawUniforms: Equatable {
    var transform: Instance
    var color: V4
    var params, maps, optics: V4

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.transform.position == rhs.transform.position
            && lhs.transform.rotation.vector == rhs.transform.rotation.vector
            && lhs.transform.scale == rhs.transform.scale && lhs.transform.tint == rhs.transform.tint
            && lhs.color == rhs.color && lhs.params == rhs.params && lhs.maps == rhs.maps
            && lhs.optics == rhs.optics
    }

    init(_ model: Model) {
        let material = model.material
        transform = model.transform
        color = V4(material.color, material.roughness)
        optics = V4(material.emission, material.specular)
        maps = [
            material.uvScale.x, material.uvScale.y, material.normalMap == nil ? 0 : material.normalStrength,
            material.surfaceMap == nil ? 0 : 1,
        ]
        params = [
            material.metallic, Float(material.surface.rawValue), material.frequency,
            material.texture == nil ? 0 : 1,
        ]
    }
}

struct TransmissionRecord {
    let optics, transmission: V4

    init(_ material: Material) {
        optics = V4(material.emission, material.specular)
        transmission = material.transmission
    }
}

extension MTLDevice {
    func texture(
        _ name: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int,
        usage: MTLTextureUsage = [.renderTarget, .shaderRead],
        storage: MTLStorageMode = .private
    ) throws -> MTLTexture {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width,
            height: height, mipmapped: false)
        desc.storageMode = storage
        desc.usage = usage
        guard let result = makeTexture(descriptor: desc) else { throw RenderError.allocation(name) }
        result.label = name
        return result
    }

    func buffer<T>(of elements: [T], label: String) throws -> MTLBuffer {
        try elements.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress, bytes.count <= maxBufferLength,
                let buffer = makeBuffer(bytes: address, length: bytes.count, options: .storageModeShared)
            else { throw RenderError.allocation(label) }
            buffer.label = label
            return buffer
        }
    }

    func shaderLibrary() throws -> MTLLibrary {
        // Prefer the compiled resource. Toolchains that copy the shader sources can compile them at runtime.
        if Bundle.module.url(forResource: "default", withExtension: "metallib") != nil {
            return try makeDefaultLibrary(bundle: .module)
        }
        func read(_ file: String) throws -> String {
            guard let url = Bundle.module.url(forResource: file, withExtension: nil) else {
                throw RenderError.shader(file)
            }
            return try String(contentsOf: url, encoding: .utf8)
        }
        var source = try read("Renderer.metal")
        for header in [
            "Shared.h", "Noise.h", "Materials.h", "FurSurface.h", "Upscaling.h", "Environment.h", "ScatteringSky.h",
            "CloudField.h",
            "Atmosphere.h", "CloudTransport.h", "Ocean.h", "Occluders.h", "Plate.h", "Skylight.h", "Lighting.h",
            "Daylight.h",
            "FurLight.h", "Scattering.h", "PathTracing.h",
            "Temporal.h", "Film.h", "Defocus.h", "HalfDefocus.h", "HalfPrint.h",
        ] {
            let body = try read(header)
            source = source.replacingOccurrences(
                of: "#include \"\(header)\"",
                with: "#line 1 \"\(header)\"\n\(body)\n")
        }
        return try makeLibrary(source: source, options: nil)
    }
}

struct RasterFeatures: OptionSet, Hashable {
    let rawValue: UInt32
    static let occluders = Self(rawValue: 1 << 0)
    static let filteredReflections = Self(rawValue: 1 << 1)
    static let defocus = Self(rawValue: 1 << 2)
    static let blurredShadows = Self(rawValue: 1 << 3)
    static let shadedLamps = Self(rawValue: 1 << 4)
    static let parallelProjection = Self(rawValue: 1 << 5)
    static let plate = Self(rawValue: 1 << 6)
    static let stillShadows = Self(rawValue: 1 << 7)
    static let transmission = Self(rawValue: 1 << 8)
    static let skylightField = Self(rawValue: 1 << 9)
    static let fur = Self(rawValue: 1 << 10)
    static let gatheredHalo = Self(rawValue: 1 << 11)
    static let coarseOcclusion = Self(rawValue: 1 << 12)
    static let tiledOccluders = Self(rawValue: 1 << 13)
    static let decidedShadows = Self(rawValue: 1 << 14)
    static let matte = Self(rawValue: 1 << 15)
    static let sharpenedTextures = Self(rawValue: 1 << 16)
    static let gathered = Self(rawValue: 1 << 17)
    static let veiled = Self(rawValue: 1 << 18)
    static let daylight = Self(rawValue: 1 << 19)
    static let halfPrint = Self(rawValue: 1 << 20)
    static let plainSurface = Self(rawValue: 1 << 21)

    init(rawValue: UInt32) { self.rawValue = rawValue }

    init(_ scene: Scene, _ camera: Camera) {
        self = camera.isPerspective ? [] : .parallelProjection
        if scene.occluders.contains(where: { !$0.capsules.isEmpty }) { insert(.occluders) }
        if contains(.occluders), scene.bakedLight != nil { insert(.shadedLamps) }
        if scene.filtersReflections { insert(.filteredReflections) }
        if scene.sun.shadowBlur != nil { insert(.blurredShadows) }
        if scene.plate != nil { insert(.plate) }
        if scene.skylightField != nil { insert(.skylightField) }
        if !scene.sun.stillShadows.isEmpty { insert(.stillShadows) }
        if scene.models.contains(where: { $0.isVisible && $0.material.usesTransmission }) {
            insert(.transmission)
        }
        if scene.models.contains(where: { $0.isVisible && $0.material.fur != nil }) { insert(.fur) }
        if scene.models.contains(where: { $0.isVisible && $0.matte != nil }) { insert(.matte) }
    }

    var geometry: Self { intersection([.filteredReflections, .skylightField, .matte, .sharpenedTextures]) }

    var surfaceFormats: [MTLPixelFormat] {
        let surface: [MTLPixelFormat] = [.rgba16Float, .rgba16Float, .rgba16Float]
        guard contains(.matte) else { return surface + (contains(.skylightField) ? [.r16Float] : []) }
        return surface + [contains(.skylightField) ? .r16Float : .invalid, .rg8Unorm]
    }

    func geometry(for model: Model) -> Self {
        var result = geometry
        if model.material.usesTransmission { result.insert(.transmission) }
        if contains(.plainSurface), model.material.surface == .standard { result.insert(.plainSurface) }
        return result
    }
}

final class SpecializedPipelines {
    private struct Key: Hashable {
        let vertex, fragment: String
        let features: RasterFeatures
        let colors: [MTLPixelFormat]
    }
    private let library: MTLLibrary
    private var states: [Key: MTLRenderPipelineState] = [:]

    init(library: MTLLibrary) { self.library = library }

    func pipeline(
        _ vertex: String, _ fragment: String, _ features: RasterFeatures, colors: [MTLPixelFormat],
        depth: Bool = false, adds: Bool = false
    ) throws -> MTLRenderPipelineState {
        let key = Key(vertex: vertex, fragment: fragment, features: features, colors: colors)
        if let state = states[key] { return state }
        let constants = MTLFunctionConstantValues(), desc = MTLRenderPipelineDescriptor()
        var mask = features.rawValue
        constants.setConstantValue(&mask, type: .uint, index: 1)
        desc.label = "\(fragment) \(features.rawValue)"
        desc.vertexFunction = library.makeFunction(name: vertex)
        desc.fragmentFunction = try library.makeFunction(name: fragment, constantValues: constants)
        for (i, color) in colors.enumerated() {
            let attachment = desc.colorAttachments[i]!
            attachment.pixelFormat = color
            guard adds else { continue }
            attachment.isBlendingEnabled = true
            attachment.destinationRGBBlendFactor = .one
            attachment.destinationAlphaBlendFactor = .one
        }
        if depth { desc.depthAttachmentPixelFormat = .depth32Float }
        let state = try library.device.makeRenderPipelineState(descriptor: desc)
        states[key] = state
        return state
    }
}

struct Pipelines {
    let library: MTLLibrary
    let specialized: SpecializedPipelines
    let scatterSun, resolveSun: MTLComputePipelineState
    let shadow, geometry, clouds, lighting, occludedLighting, composite: MTLRenderPipelineState
    let coloredGeometry, cutoutGeometry, coloredCutoutGeometry, cutoutShadow: MTLRenderPipelineState
    let silhouetteShadow, silhouetteCutoutShadow: MTLRenderPipelineState
    let depth, shadowDepth: MTLDepthStencilState
    let noise2D, noise3D, gradients, sky, density, probes: MTLComputePipelineState
    let diffusion, gatheredDiffusion, halo: MTLComputePipelineState

    init(device: MTLDevice) throws {
        let library = try device.shaderLibrary()
        self.library = library
        specialized = SpecializedPipelines(library: library)
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw RenderError.shader(name) }
            return f
        }
        func render(
            _ name: String, _ vertex: String, _ fragment: String?, _ colors: [MTLPixelFormat],
            depth: Bool = false
        ) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.label = name
            desc.vertexFunction = try function(vertex)
            desc.fragmentFunction = try fragment.map(function)
            for (i, color) in colors.enumerated() { desc.colorAttachments[i].pixelFormat = color }
            if depth { desc.depthAttachmentPixelFormat = .depth32Float }
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        func depthState(_ compare: MTLCompareFunction) throws -> MTLDepthStencilState {
            let desc = MTLDepthStencilDescriptor()
            desc.depthCompareFunction = compare
            desc.isDepthWriteEnabled = true
            guard let state = device.makeDepthStencilState(descriptor: desc) else {
                throw RenderError.allocation("Depth")
            }
            return state
        }
        depth = try depthState(.greater)
        shadowDepth = try depthState(.less)
        shadow = try render("Shadow", "shadowVertex", nil, [], depth: true)
        geometry = try render(
            "Geometry", "meshVertex", "geometryFragment",
            [.rgba16Float, .rgba16Float, .rgba16Float], depth: true)
        coloredGeometry = try render(
            "Geometry with vertex colors", "coloredMeshVertex", "geometryFragment",
            [.rgba16Float, .rgba16Float, .rgba16Float], depth: true)
        cutoutGeometry = try render(
            "Cutout geometry", "meshVertex", "cutoutFragment",
            [.rgba16Float, .rgba16Float, .rgba16Float], depth: true)
        coloredCutoutGeometry = try render(
            "Cutout geometry with vertex colors", "coloredMeshVertex", "cutoutFragment",
            [.rgba16Float, .rgba16Float, .rgba16Float], depth: true)
        cutoutShadow = try render("Cutout shadow", "cutoutShadowVertex", "cutoutShadowFragment", [], depth: true)
        silhouetteShadow = try render("Silhouette shadow", "silhouetteShadowVertex", nil, [], depth: true)
        silhouetteCutoutShadow = try render(
            "Cutout silhouette shadow", "silhouetteCutoutShadowVertex", "cutoutShadowFragment", [], depth: true)
        clouds = try render("Clouds", "fullscreen", "cloudFragment", [.rgba16Float])
        lighting = try render("Lighting", "fullscreen", "lightingFragment", [.rgba16Float])
        occludedLighting = try render(
            "Lighting among occluders", "fullscreen", "occludedLightingFragment", [.rgba16Float])
        composite = try render("Composite", "fullscreen", "compositeFragment", [.bgra8Unorm_srgb])
        diffusion = try device.makeComputePipelineState(function: function("integrateGate"))
        gatheredDiffusion = try device.makeComputePipelineState(function: function("integrateGatheredGate"))
        halo = try device.makeComputePipelineState(function: function("gatherHalo"))
        scatterSun = try device.makeComputePipelineState(function: function("scatterSun"))
        resolveSun = try device.makeComputePipelineState(function: function("resolveSun"))
        sky = try device.makeComputePipelineState(function: function("integrateAtmosphere"))
        noise2D = try device.makeComputePipelineState(function: function("generateMap"))
        density = try device.makeComputePipelineState(function: function("buildCloudShape"))
        probes = try device.makeComputePipelineState(function: function("lightCloudShape"))
        gradients = try device.makeComputePipelineState(function: function("generateSlopes"))
        noise3D = try device.makeComputePipelineState(function: function("generateVolume"))
    }

    func lighting(_ features: RasterFeatures) throws -> MTLRenderPipelineState {
        switch features {
        case []: lighting
        case .occluders: occludedLighting
        default:
            try specialized.pipeline(
                "fullscreen", features.contains(.daylight) ? "daylightFragment" : "specializedLightingFragment",
                features, colors: [.rgba16Float], adds: features.contains(.gathered))
        }
    }

    func occlusion(_ features: RasterFeatures) throws -> MTLRenderPipelineState {
        try specialized.pipeline("fullscreen", "occlusionFragment", features, colors: [.rg16Float])
    }

    func display(_ features: RasterFeatures, onto output: MTLTexture) throws -> MTLRenderPipelineState {
        guard !features.isEmpty || output.pixelFormat != .bgra8Unorm_srgb else { return composite }
        return try specialized.pipeline(
            "fullscreen", features.contains(.halfPrint) ? "halfCompositeFragment" : "specializedCompositeFragment",
            features, colors: [output.pixelFormat])
    }

    func pipeline(for model: Model, shadows: Bool, features: RasterFeatures) throws -> MTLRenderPipelineState {
        let isColored = model.vertexColors != nil, isCutout = model.material.alphaCutoff != nil
        let isTrimmed = model.visibleBeyond != nil && !shadows
        let geometryFeatures = shadows ? [] : features.geometry(for: model)
        let usesSkyVisibility = !shadows && model.vertexColors?.alpha == .skyVisibility
        if model.material.fur != nil && !shadows {
            let vertex =
                switch model.vertexColors?.alpha {
                case nil: "combedMeshVertex"
                case .ignored: "combedColoredMeshVertex"
                case .skyVisibility: "combedSkyMeshVertex"
                }
            return try specialized.pipeline(
                vertex, usesSkyVisibility ? "skyFurFragment" : "furFragment", geometryFeatures,
                colors: geometryFeatures.surfaceFormats, depth: true)
        }
        guard geometryFeatures.isEmpty && !isTrimmed && !usesSkyVisibility else {
            let vertex =
                switch (isTrimmed, model.vertexColors?.alpha) {
                case (false, nil): "meshVertex"
                case (false, .ignored): "coloredMeshVertex"
                case (false, .skyVisibility): "skyMeshVertex"
                case (true, nil): "trimmedMeshVertex"
                case (true, .ignored): "trimmedColoredMeshVertex"
                case (true, .skyVisibility): "trimmedSkyMeshVertex"
                }
            let fragment =
                switch (isCutout, usesSkyVisibility) {
                case (false, false): "specializedGeometryFragment"
                case (true, false): "specializedCutoutFragment"
                case (false, true): "skyGeometryFragment"
                case (true, true): "skyCutoutFragment"
                }
            return try specialized.pipeline(
                vertex, fragment, geometryFeatures, colors: geometryFeatures.surfaceFormats, depth: true)
        }
        if shadows, model.isSilhouette { return isCutout ? silhouetteCutoutShadow : silhouetteShadow }
        return switch (shadows, isCutout, isColored) {
        case (true, false, _): shadow
        case (true, true, _): cutoutShadow
        case (false, false, false): geometry
        case (false, false, true): coloredGeometry
        case (false, true, false): cutoutGeometry
        case (false, true, true): coloredCutoutGeometry
        }
    }
}

struct RenderTargets {
    let albedo, normal, effects, depth: MTLTexture
    let skyVisibility: MTLTexture?
    let quality: RenderQuality

    init(device: MTLDevice, width: Int, height: Int, quality: RenderQuality, usesSkylight: Bool) throws {
        self.quality = quality
        albedo = try device.texture("Albedo + metallic", .rgba16Float, width, height)
        normal = try device.texture("Normal + roughness", .rgba16Float, width, height)
        effects = try device.texture("Emission + specular", .rgba16Float, width, height)
        skyVisibility = usesSkylight ? try device.texture("Sky visibility", .r16Float, width, height) : nil
        depth = try device.texture("Scene depth", .depth32Float, width, height)
    }
}
