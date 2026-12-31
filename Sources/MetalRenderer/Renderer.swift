import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

/// A Metal renderer with a single command queue. Use one instance per serial drawing context.
public final class Renderer {
    /// The device owning the renderer's resources.
    public let device: MTLDevice
    /// The resolution preset for secondary passes.
    public var quality: RenderQuality
    /// The visualization produced by the final pass.
    public var mode: RenderMode = .shaded
    /// Optional optical diffusion, print response and color balance for display output.
    public var filmResponse: FilmResponse?
    public var shortcuts: RenderShortcuts = []
    var diffusionPyramid: MTLTexture?
    var halo: MTLTexture?
    private var openness: MTLTexture?
    private var cloudRadiance: MTLTexture?
    public private(set) var matte: MTLTexture?
    public var depth: MTLTexture? { targets?.depth }

    let queue: MTLCommandQueue
    let pipelines: Pipelines
    var tracePipelines: TracePipelines?
    let noise: NoiseTextures
    let sky: SkyLookup
    let waterLight = WaterLight()
    let cloudField: CloudField
    private let lensDefocus: LensDefocus
    private var targets: RenderTargets?
    private var ordinaryLight: MTLTexture?
    private var shadow: MTLTexture?
    private var shadowHistory: ShadowSignature?

    /// Creates the pipelines and procedural textures for a Metal device.
    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), quality: RenderQuality = .balanced) throws {
        guard let device else { throw RenderError.unavailable }
        guard let queue = device.makeCommandQueue() else { throw RenderError.allocation("Command queue") }
        self.quality = quality
        self.device = device
        self.queue = queue
        pipelines = try Pipelines(device: device)
        cloudField = try CloudField(device: device)
        lensDefocus = LensDefocus(library: pipelines.library)
        sky = try SkyLookup(device: device)
        noise = try NoiseTextures.shared(bakingOn: queue, with: pipelines)
    }

    /// Uploads an indexed mesh once and batches its instances into one draw call per geometry pass.
    public func makeModel(
        mesh: Mesh, material: Material = Material(),
        instances: [Instance] = [Instance()]
    ) throws -> Model {
        try loader.makeModel(mesh: mesh, material: material, instances: instances)
    }

    public var commandQueue: MTLCommandQueue { queue }

    /// A stateless uploader that can prepare scenes on a background task.
    public var loader: MeshLoader { MeshLoader(device: device) }

    /// Encodes and submits a frame, presenting the sRGB drawable when the work finishes.
    @discardableResult
    public func draw(
        _ scene: Scene, camera: Camera, time: Float, to drawable: CAMetalDrawable,
        completion: MTLCommandBufferHandler? = nil
    ) throws -> MTLCommandBuffer {
        let command = try encode(scene, camera: camera, time: time, to: drawable.texture)
        if let completion { command.addCompletedHandler(completion) }
        command.present(drawable)
        command.commit()
        return command
    }

    /// Submits an off-screen frame to a single-sampled BGRA8 sRGB render target.
    /// An RGBA16Float target receives the same picture as linear light, before it is rounded to 8 bits.
    @discardableResult
    public func render(_ scene: Scene, camera: Camera, time: Float, to texture: MTLTexture) throws
        -> MTLCommandBuffer
    {
        let command = try encode(scene, camera: camera, time: time, to: texture)
        command.commit()
        return command
    }

    /// Renders a deterministic still and waits for readback. Use draw for interactive work.
    public func snapshot(
        _ scene: Scene, camera: Camera, time: Float = 0,
        width: Int, height: Int
    ) throws -> CGImage {
        guard (1...16384).contains(width), (1...16384).contains(height),
            width * height <= 40_000_000
        else { throw RenderError.invalidResource }
        let texture = try device.texture(
            "Snapshot", .bgra8Unorm_srgb, width, height,
            usage: .renderTarget, storage: .shared)
        let command = try render(scene, camera: camera, time: time, to: texture)
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
        return try texture.sRGBImage()
    }

    func validate(_ scene: Scene) throws {
        guard Set(scene.models.lazy.filter(\.isVisible).compactMap(\.material.fur?.sheen)).count <= Fur.Sheen.limit
        else { throw RenderError.invalidResource }
        guard scene.exposure.isFinite, scene.haze.isFinite, scene.haze >= 0,
            scene.sun.intensity >= 0, scene.sun.intensity.isFinite, scene.sun.azimuth.isFinite,
            scene.sun.elevation.isFinite, scene.sun.shadowRadius.isFinite, scene.sun.shadowRadius > 0,
            scene.sun.angularRadius.isFinite, scene.sun.angularRadius >= 0, scene.sun.angularRadius < 90,
            length_squared(scene.sun.shadowCenter).isFinite, scene.sun.shadowBlur?.isValid ?? true,
            scene.sun.stillShadows.count <= StillShadow.limit,
            scene.sun.stillShadows.allSatisfy(\.isValid)
        else { throw RenderError.invalidLights }
        if let haze = scene.hazeColor {
            guard length_squared(haze.awayFromSun).isFinite, length_squared(haze.towardSun).isFinite,
                haze.awayFromSun.min() >= 0, haze.towardSun.min() >= 0
            else { throw RenderError.invalidLights }
        }
        guard scene.focus?.isValid ?? true else { throw RenderError.invalidResource }
        if let field = scene.skylightField {
            guard scene.plate == nil, field.isValid(on: device) else { throw RenderError.invalidResource }
        }
        if let plate = scene.plate {
            guard scene.ocean == nil, scene.clouds == nil, plate.isValid(on: device) else {
                throw RenderError.invalidResource
            }
        }
        guard scene.occluders.count <= Occluder.limit,
            scene.occluders.reduce(0, { $0 + $1.capsules.count }) <= Occluder.capsuleLimit,
            scene.occluders.allSatisfy(\.isValid), scene.bakedLight?.isValid ?? true
        else { throw RenderError.invalidResource }
        if let rgb = scene.environment, !length_squared(rgb).isFinite || rgb.min() < 0 {
            throw RenderError.invalidLights
        }
        if let clouds = scene.clouds {
            guard clouds.base.isFinite, clouds.thickness > 0, clouds.thickness.isFinite, clouds.density >= 0,
                clouds.density.isFinite, (0...1).contains(clouds.coverage), clouds.cellFrequency > 0,
                clouds.cellFrequency.isFinite, length_squared(clouds.wind).isFinite,
                length_squared(clouds.offset).isFinite
            else { throw RenderError.invalidResource }
        }
        if let ocean = scene.ocean {
            guard ocean.level.isFinite, ocean.waves.isFinite, ocean.absorption.isFinite,
                ocean.absorption >= 0
            else { throw RenderError.invalidResource }
        }
        if let map = scene.environmentMap {
            guard map.image.device === device, map.intensity.isFinite, map.intensity >= 0, map.rotation.isFinite
            else {
                throw RenderError.invalidResource
            }
        }
        guard scene.lights.count <= 64,
            scene.lights.allSatisfy({
                $0.range.isFinite && $0.range > 0 && simd_length_squared($0.position).isFinite
                    && simd_length_squared($0.intensity).isFinite && $0.intensity.min() >= 0
            })
        else { throw RenderError.invalidLights }
        guard scene.areaLights.count <= 64,
            scene.areaLights.allSatisfy({ source in
                let u = source.halfU, v = source.halfV
                return length(u) > 1e-6 && length(v) > 1e-6 && abs(dot(normalize(u), normalize(v))) < 1e-4
                    && length_squared(source.radiance).isFinite && source.radiance.min() >= 0
                    && length_squared(source.center).isFinite
            })
        else { throw RenderError.invalidLights }
        for model in scene.models {
            guard model.vertices.device === device, !(model.isSilhouette && model.isVisible) else {
                throw RenderError.invalidResource
            }
            if let colors = model.vertexColors {
                guard colors.buffer.device === device, colors.count >= model.vertexCount else {
                    throw RenderError.invalidResource
                }
            }
            let material = model.material
            if let cutoff = material.alphaCutoff {
                guard (0...1).contains(cutoff), material.texture != nil else { throw RenderError.invalidResource }
            }
            guard length_squared(material.color).isFinite, length_squared(material.emission).isFinite,
                (material.refractionIndex.map { $0 > 1 && $0.isFinite } ?? true),
                material.specular.isFinite, material.roughness.isFinite, material.metallic.isFinite,
                material.frequency.isFinite, length_squared(material.uvScale).isFinite,
                material.normalStrength.isFinite, material.hasValidTransmission, material.hasValidFur,
                material.fur == nil || model.neighbors != nil
            else { throw RenderError.invalidResource }
            let textures = [material.texture, material.normalMap, material.surfaceMap, material.fur?.flow]
            for case let map? in textures {
                guard map.device === device, map.textureType == .type2D, map.pixelFormat.isSampleableColor,
                    map.usage.contains(.shaderRead) || map.usage == .unknown
                else { throw RenderError.invalidResource }
            }
            guard model.transform.isValid, model.visibleBeyond?.isFinite ?? true else {
                throw RenderError.invalidInstance
            }
        }
    }

    func encode(
        _ given: Scene, camera: Camera, time: Float, to output: MTLTexture, by method: DrawMethod = .once
    ) throws -> MTLCommandBuffer {
        let upscaler = method.upscaler, turn = method.turn
        let scene = turn?.lit(given) ?? given
        guard camera.isValid, camera.isPerspective || scene.allowsParallelProjection,
            time.isFinite, output.device === device, method.canDevelop(onto: output.pixelFormat),
            output.textureType == .type2D, output.sampleCount == 1,
            output.usage.contains(.renderTarget) || output.usage == .unknown
        else { throw RenderError.invalidResource }
        guard scene.plate?.lens.matchesEye(of: camera) ?? true else { throw RenderError.invalidResource }
        try validate(given)
        if let turn {
            guard turn.light.width == output.width, turn.light.height == output.height,
                turn.light.device === device, camera.isPerspective, mode == .shaded, scene.plate == nil
            else { throw RenderError.invalidResource }
        }
        if let upscaler {
            guard upscaler.output == [output.width, output.height], camera.isPerspective, mode == .shaded
            else { throw RenderError.invalidResource }
        }
        let w = upscaler?.input.x ?? output.width, h = upscaler?.input.y ?? output.height
        let usesSkylight = scene.skylightField != nil
        if targets?.depth.width != w || targets?.depth.height != h || targets?.quality != quality
            || (targets?.skyVisibility != nil) != usesSkylight
        {
            targets = try RenderTargets(
                device: device, width: w, height: h, quality: quality, usesSkylight: usesSkylight)
            cloudRadiance = nil
            ordinaryLight = nil
        }
        if shadow?.width != quality.shadowSize {
            shadowHistory = nil
            shadow = try device.texture("Sun depth", .depth32Float, quality.shadowSize, quality.shadowSize)
        }
        guard let t = targets, let shadow, let command = queue.makeCommandBuffer() else {
            throw RenderError.allocation("Frame")
        }
        let hdr = try turn?.light ?? ordinaryLight ?? device.texture("HDR", .rgba16Float, w, h)
        if turn == nil { ordinaryLight = hdr }
        command.label = "Landscape"
        var frame = FrameUniforms(
            scene: given, camera: camera, time: time, width: w, height: h,
            mode: mode, quality: quality)

        try sky.update(frame, pipeline: pipelines.sky, in: command)
        if usesSkylight {
            try sky.projectSkylight(frame, library: pipelines.library, in: command)
        }
        let skyTexture = scene.environmentMap?.image ?? sky.texture
        let (shape, probes) = try cloudField.textures(for: scene.clouds, frame: frame, renderer: self, in: command)
        let waterFlux = try waterLight.texture(frame: frame, renderer: self, command: command)
        if let upscaler {
            frame.shift(by: upscaler.nextJitter)
            frame.sampling.x = upscaler.textureBias
        }
        if let turn { frame = turn.frame(frame, of: given, seenFrom: camera, litBy: scene.sun) }
        func pass(
            _ name: String, _ pipeline: MTLRenderPipelineState?, colors: [MTLTexture?],
            depth: MTLTexture? = nil, clearDepth: Double = 0, load: MTLLoadAction = .dontCare
        ) throws -> MTLRenderCommandEncoder {
            let desc = MTLRenderPassDescriptor()
            for (i, texture) in colors.enumerated() {
                let color = desc.colorAttachments[i]!
                color.texture = texture
                color.loadAction = depth == nil ? load : .clear
                if load == .clear { color.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0) }
                color.storeAction = .store
            }
            if let depth {
                desc.depthAttachment.texture = depth
                desc.depthAttachment.loadAction = .clear
                desc.depthAttachment.storeAction = .store
                desc.depthAttachment.clearDepth = clearDepth
            }
            guard let encoder = command.makeRenderCommandEncoder(descriptor: desc) else {
                throw RenderError.allocation(name)
            }
            encoder.label = name
            if let pipeline { encoder.setRenderPipelineState(pipeline) }
            let length = MemoryLayout<FrameUniforms>.stride
            encoder.setVertexBytes(&frame, length: length, index: 0)
            encoder.setFragmentBytes(&frame, length: length, index: 0)
            return encoder
        }

        var features = RasterFeatures(scene, camera)
        if mode == .shaded, shortcuts.contains(.gatheredHalo), filmResponse.map({ $0.diffusion > 0 }) ?? false {
            features.insert(.gatheredHalo)
        }
        let bodies = scene.occluders.filter { !$0.capsules.isEmpty }
        if shortcuts.contains(.coarseOcclusion), mode == .shaded { features.insert(.coarseOcclusion) }
        if shortcuts.contains(.decidedShadows) { features.insert(.decidedShadows) }
        if shortcuts.contains(.tiledOccluders), (1...OccluderTiles.widestField).contains(bodies.count) {
            features.insert(.tiledOccluders)
        }
        if shortcuts.contains(.plainSurfaces) { features.insert(.plainSurface) }
        if shortcuts.contains(.halfPrecisionDaylight), mode == .shaded, turn == nil, camera.isPerspective,
            scene.isLitOnlyByItsSurroundings
        {
            features.insert(.daylight)
        }
        if upscaler != nil || turn != nil { features.insert(.sharpenedTextures) }
        if turn != nil { features.insert(.gathered) }
        let furs = FurRack(scene)
        var transmissions = [TransmissionRecord]()
        func drawModels(_ encoder: MTLRenderCommandEncoder, shadows: Bool) throws {
            defer { encoder.endEncoding() }
            encoder.setFrontFacing(.counterClockwise)
            encoder.setDepthStencilState(shadows ? pipelines.shadowDepth : pipelines.depth)
            if shadows {
                encoder.setDepthBias(1.5, slopeScale: 1.7, clamp: 0.005)
                if !scene.sun.stillShadows.isEmpty { encoder.setDepthClipMode(.clamp) }
            } else {
                encoder.setFragmentTexture(noise.map, index: 0)
                encoder.setFragmentTexture(noise.slopes, index: 2)
                if mode == .wireframe { encoder.setTriangleFillMode(.lines) }
            }
            var pipeline: MTLRenderPipelineState? = shadows ? pipelines.shadow : nil
            if !shadows {
                var unmarked = SIMD2<Float>.zero
                encoder.setFragmentBytes(&unmarked, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
            }
            for model in scene.models where shadows ? model.castsShadow : model.isVisible {
                let required = try pipelines.pipeline(for: model, shadows: shadows, features: features)
                if required !== pipeline {
                    encoder.setRenderPipelineState(required)
                    pipeline = required
                }
                var draw = DrawUniforms(model)
                let length = MemoryLayout<DrawUniforms>.stride
                encoder.setCullMode(model.isDoubleSided ? .none : .back)
                encoder.setVertexBytes(&draw, length: length, index: 1)
                encoder.setVertexBuffer(model.vertices, offset: 0, index: 2)
                encoder.setVertexBuffer(model.instances, offset: 0, index: 3)
                if var cutoff = model.material.alphaCutoff {
                    encoder.setFragmentBytes(&cutoff, length: MemoryLayout<Float>.stride, index: 2)
                    if shadows { encoder.setFragmentTexture(model.material.texture, index: 1) }
                }
                if !shadows {
                    if let colors = model.vertexColors {
                        encoder.setVertexBuffer(colors.buffer, offset: 0, index: 4)
                    }
                    if var nearest = model.visibleBeyond {
                        encoder.setVertexBytes(&nearest, length: MemoryLayout<Float>.stride, index: 5)
                    }
                    if let fur = model.material.fur {
                        var place = furs.place(of: fur), nearest = model.visibleBeyond ?? -camera.far
                        encoder.setVertexBytes(&nearest, length: MemoryLayout<Float>.stride, index: 5)
                        encoder.setVertexBuffer(model.neighbors, offset: 0, index: 6)
                        encoder.setFragmentBytes(&place, length: MemoryLayout<UInt32>.stride, index: 3)
                        encoder.setFragmentTexture(fur.flow, index: 5)
                    }
                    if model.material.usesTransmission {
                        var index = UInt32(transmissions.count)
                        transmissions.append(TransmissionRecord(model.material))
                        encoder.setFragmentBytes(&index, length: MemoryLayout<UInt32>.stride, index: 3)
                    }
                    encoder.setFragmentBytes(&draw, length: length, index: 1)
                    if features.contains(.matte) {
                        var mark = model.matte.map { SIMD2($0.coverage, $0.looseness) } ?? .zero
                        encoder.setFragmentBytes(&mark, length: MemoryLayout<SIMD2<Float>>.stride, index: 4)
                    }
                    encoder.setFragmentTexture(model.material.texture ?? noise.map, index: 1)
                    encoder.setFragmentTexture(model.material.normalMap ?? noise.map, index: 3)
                    encoder.setFragmentTexture(model.material.surfaceMap ?? noise.map, index: 4)
                }
                encoder.drawIndexedPrimitives(
                    type: .triangle, indexCount: model.indexCount, indexType: .uint32,
                    indexBuffer: model.indices, indexBufferOffset: 0,
                    instanceCount: model.instanceCount)
            }
        }

        func bind(_ bodies: [Occluder], to encoder: MTLRenderCommandEncoder) {
            var records: [OccluderRecord] = [], capsules: [V4] = [], count = UInt32(bodies.count)
            for body in bodies {
                records.append(OccluderRecord(body, first: capsules.count / 2))
                for part in body.capsules {
                    capsules += part.record
                }
            }
            records.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 5) }
            capsules.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 6) }
            encoder.setFragmentBytes(&count, length: MemoryLayout<UInt32>.stride, index: 7)
        }

        func fullscreen(_ encoder: MTLRenderCommandEncoder, _ inputs: [MTLTexture]) {
            for (i, texture) in inputs.enumerated() { encoder.setFragmentTexture(texture, index: i) }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
        }

        let signature = ShadowSignature(scene: scene, time: time)
        if signature != shadowHistory {
            try drawModels(
                pass("Sun shadows", pipelines.shadow, colors: [], depth: shadow, clearDepth: 1), shadows: true)
        }
        if !features.contains(.matte) {
            matte = nil
        } else if matte?.width != w || matte?.height != h {
            matte = try device.texture("Matte", .rg8Unorm, w, h)
        }
        let surfaces: [MTLTexture?] = [t.albedo, t.normal, t.effects, t.skyVisibility, matte]
        try drawModels(pass("Opaque surfaces", nil, colors: surfaces, depth: t.depth), shadows: false)
        if scene.clouds != nil && mode == .shaded {
            if cloudRadiance == nil {
                let divisor = quality.cloudDivisor
                cloudRadiance = try device.texture(
                    "Cloud radiance", .rgba16Float, max(1, w / divisor), max(1, h / divisor))
            }
            let encoder = try pass("Volume integration", pipelines.clouds, colors: [cloudRadiance])
            encoder.setFragmentBuffer(cloudField.network, offset: 0, index: 1)
            fullscreen(encoder, [shape, noise.volume, t.depth, skyTexture, probes])
        }
        if features.contains(.coarseOcclusion) {
            if openness?.width != (w + 1) / 2 || openness?.height != (h + 1) / 2 {
                openness = try device.texture("Coarse occlusion", .rg16Float, (w + 1) / 2, (h + 1) / 2)
            }
            let coarse = try pass(
                "Coarse occlusion",
                pipelines.occlusion(
                    features.intersection([.parallelProjection, .filteredReflections, .gathered])),
                colors: [openness!])
            fullscreen(coarse, [t.normal, t.depth])
        }
        let veil = try turn?.veil?(command)
        if veil != nil { features.insert(.veiled) }
        let transmissionBuffer =
            transmissions.isEmpty ? nil : try device.buffer(of: transmissions, label: "Thin materials")
        let lighting = try pass(
            "Deferred lighting", pipelines.lighting(features.subtracting([.sharpenedTextures, .plainSurface])),
            colors: [hdr], load: turn?.load ?? .dontCare)
        if let transmissionBuffer {
            lighting.setFragmentBuffer(transmissionBuffer, offset: 0, index: 13)
        }
        if !bodies.isEmpty { bind(bodies, to: lighting) }
        if features.contains(.tiledOccluders) {
            OccluderTiles(bodies, seenThrough: frame.viewProjection, width: w, height: h).withUnsafeBytes {
                lighting.setFragmentBytes($0.baseAddress!, length: $0.count, index: 18)
            }
        }
        if features.contains(.coarseOcclusion) { lighting.setFragmentTexture(openness, index: 21) }
        if let veil { lighting.setFragmentTexture(veil, index: 22) }
        if features.contains(.fur) { furs.bind(to: lighting, index: 17) }
        if let baked = scene.bakedLight {
            baked.record.withUnsafeBytes { lighting.setFragmentBytes($0.baseAddress!, length: $0.count, index: 9) }
        }
        if let first = scene.sun.stillShadows.first {
            let layers = scene.sun.stillShadows
            var records = (0..<StillShadow.limit).map { layers.indices.contains($0) ? layers[$0].record : .absent }
            lighting.setFragmentBytes(
                &records, length: MemoryLayout<StillShadow.Record>.stride * StillShadow.limit, index: 10)
            for layer in 0..<StillShadow.limit {
                lighting.setFragmentTexture((layers.dropFirst(layer).first ?? first).depth, index: 10 + layer)
            }
        }
        scene.plate?.bind(to: lighting)
        if let field = scene.skylightField {
            field.bind(to: lighting)
            lighting.setFragmentTexture(t.skyVisibility, index: 20)
            lighting.setFragmentBuffer(
                scene.environmentMap?.skylight ?? sky.skylight ?? sky.zeroIrradiance, offset: 0, index: 16)
        }
        if var blur = scene.sun.shadowBlur {
            lighting.setFragmentBytes(&blur, length: MemoryLayout<ShadowBlur>.stride, index: 8)
        }
        var counts = SIMD2<UInt32>(UInt32(scene.lights.count), UInt32(scene.areaLights.count))
        lighting.setFragmentBytes(&counts, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
        var panels = [V4]()
        for p in scene.areaLights {
            panels += [V4(p.center, 0), V4(p.radiance, p.isTwoSided ? 1 : 0), V4(p.halfU, 0), V4(p.halfV, 0)]
        }
        if panels.isEmpty { panels = [.zero, .zero, .zero, .zero] }
        panels.withUnsafeBytes { bytes in
            lighting.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 4)
        }
        // Keep the Metal binding valid even for a scene with no point lights.
        var lights = [V4]()
        lights.reserveCapacity(max(2, scene.lights.count * 2))
        for light in scene.lights {
            lights.append(V4(light.position, light.range))
            lights.append(V4(light.intensity, 0))
        }
        if lights.isEmpty { lights = [.zero, .zero] }
        lights.withUnsafeBytes { bytes in
            lighting.setFragmentBytes(bytes.baseAddress!, length: bytes.count, index: 1)
        }
        lighting.setFragmentBuffer(scene.environmentMap?.irradiance ?? sky.zeroIrradiance, offset: 0, index: 3)
        fullscreen(
            lighting,
            [
                t.albedo, t.normal, t.depth, shadow, cloudRadiance ?? noise.map, noise.map, skyTexture, probes,
                t.effects, waterFlux,
            ])
        if let turn, !turn.sample.isLast {
            shadowHistory = signature
            return command
        }
        var radiance = hdr
        func blur(through lens: inout DefocusUniforms) throws -> MTLTexture {
            try lensDefocus.blur(
                hdr, depth: t.depth, through: &lens, pipelines: pipelines,
                inHalfPrecision: shortcuts.contains(.halfPrecisionDefocus), in: command
            ) { try pass($0, $1, colors: [$2]) }
        }
        if let upscaler {
            if let focus = scene.focus {
                var lens = DefocusUniforms(
                    focus, camera: camera, height: h, quality: quality, isSized: shortcuts.contains(.sizedDefocus))
                let blurred = try blur(through: &lens)
                let focused = try upscaler.focused ?? device.texture("Focused HDR", .rgba16Float, w, h)
                upscaler.focused = focused
                let encoder = try pass(
                    "Focus", pipelines.specialized.pipeline(
                        "fullscreen", "focusedFragment", .defocus, colors: [.rgba16Float]), colors: [focused])
                encoder.setFragmentBytes(&lens, length: MemoryLayout<DefocusUniforms>.stride, index: 1)
                fullscreen(encoder, [hdr, blurred, t.depth])
                radiance = focused
            }
            radiance = try upscaler.upscale(
                radiance, depth: t.depth, of: scene.models, camera: camera, frame: frame, in: command)
            frame.right.w = 0
            frame.up.w = 0
        }
        var halo =
            mode == .shaded
            ? try diffusionTexture(for: radiance, isGathered: turn != nil, command: command) : radiance
        if features.contains(.gatheredHalo) { halo = try gatheredHalo(from: halo, in: command) }
        var film = FilmUniforms(filmResponse, time: time)
        let fringed = mode == .shaded && upscaler == nil && turn == nil && features.contains(.fur)
        var finish = features.intersection(
            fringed ? [.fur, .parallelProjection, .gatheredHalo] : [.gatheredHalo, .gathered])
        if finish.contains(.gatheredHalo), turn == nil, shortcuts.contains(.halfPrecisionPrint) {
            finish.insert(.halfPrint)
        }
        let edges = fringed ? [t.albedo, t.normal, t.effects] : []
        if mode == .shaded, upscaler == nil, let focus = scene.focus {
            var lens = DefocusUniforms(
                focus, camera: camera, height: h, quality: quality, isSized: shortcuts.contains(.sizedDefocus))
            let blurred = try blur(through: &lens)
            let display = try pass(
                "Display through a lens", pipelines.display(finish.union(.defocus), onto: output), colors: [output])
            if fringed { furs.bind(to: display, index: 3) }
            display.setFragmentBytes(&film, length: MemoryLayout<FilmUniforms>.stride, index: 1)
            display.setFragmentBytes(&lens, length: MemoryLayout<DefocusUniforms>.stride, index: 2)
            fullscreen(display, [hdr, halo, blurred, t.depth] + edges)
        } else {
            let display = try pass("Display", pipelines.display(finish, onto: output), colors: [output])
            if fringed { furs.bind(to: display, index: 3) }
            display.setFragmentBytes(&film, length: MemoryLayout<FilmUniforms>.stride, index: 1)
            fullscreen(display, [radiance, halo] + (fringed ? [hdr, t.depth] + edges : []))
        }
        shadowHistory = signature
        return command
    }

    func drawStillShadow(
        _ shadow: StillShadow, of models: [Model], sun: Sun, into command: MTLCommandBuffer
    ) throws {
        let target = MTLRenderPassDescriptor(), length = MemoryLayout<DrawUniforms>.stride
        target.depthAttachment.texture = shadow.depth
        target.depthAttachment.loadAction = .clear
        target.depthAttachment.storeAction = .store
        target.depthAttachment.clearDepth = 1
        guard let encoder = command.makeRenderCommandEncoder(descriptor: target) else {
            throw RenderError.allocation("Still shadow")
        }
        defer { encoder.endEncoding() }
        encoder.label = "Still shadow"
        encoder.setFrontFacing(.counterClockwise)
        encoder.setDepthStencilState(pipelines.shadowDepth)
        encoder.setDepthBias(1.5, slopeScale: 1.7, clamp: 0.005)
        encoder.setDepthClipMode(.clamp)
        var scene = Scene()
        scene.sun = sun
        var frame = FrameUniforms(
            scene: scene, camera: Camera(position: [0, 0, 1], target: .zero), time: 0, width: shadow.depth.width,
            height: shadow.depth.height, mode: .shaded, quality: quality)
        frame.shadowMatrix = shadow.matrix
        encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        for model in models where model.castsShadow {
            var draw = DrawUniforms(model)
            encoder.setRenderPipelineState(try pipelines.pipeline(for: model, shadows: true, features: []))
            encoder.setCullMode(model.isDoubleSided ? .none : .back)
            encoder.setVertexBytes(&draw, length: length, index: 1)
            encoder.setVertexBuffer(model.vertices, offset: 0, index: 2)
            encoder.setVertexBuffer(model.instances, offset: 0, index: 3)
            if var cutoff = model.material.alphaCutoff {
                encoder.setFragmentBytes(&cutoff, length: MemoryLayout<Float>.stride, index: 2)
                encoder.setFragmentTexture(model.material.texture, index: 1)
            }
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: model.indexCount, indexType: .uint32, indexBuffer: model.indices,
                indexBufferOffset: 0, instanceCount: model.instanceCount)
        }
    }
}

/// A stateless mesh uploader that shares a renderer's device.
public struct MeshLoader: Sendable {
    let device: MTLDevice

    /// Uploads an indexed mesh once and batches its instances into one draw call per geometry pass.
    public func makeModel(
        mesh: Mesh, material: Material = Material(),
        instances: [Instance] = [Instance()]
    ) throws -> Model {
        var mesh = mesh
        try mesh.validateIndices()
        if (material.normalMap != nil || material.surface == .skin)
            && mesh.vertices.contains(where: { $0.tangent.w == 0 })
        {
            try mesh.recalculateTangents()
        }
        guard mesh.vertices.allSatisfy({ $0.isValid }) else { throw RenderError.invalidMesh }
        guard !instances.isEmpty, instances.allSatisfy({ $0.isValid }) else { throw RenderError.invalidInstance }
        return try Model(
            vertices: device.buffer(of: mesh.vertices, label: "Vertices"),
            indices: device.buffer(of: mesh.indices, label: "Triangles"),
            instances: device.buffer(of: instances, label: "Instances"),
            indexCount: mesh.indices.count, vertexCount: mesh.vertices.count, isDeformable: false,
            instanceCount: instances.count, material: material,
            neighbors: material.fur == nil ? nil : neighbors(mesh.indices, vertexCount: mesh.vertices.count))
    }

    public func makeVertexColors(_ colors: [SIMD4<UInt8>]) throws -> VertexColors {
        try makeVertexColors(colors, alpha: .ignored)
    }

    public func makeVertexColors(_ colors: [SIMD4<UInt8>], alpha: VertexColors.Alpha) throws -> VertexColors {
        guard !colors.isEmpty else { throw RenderError.invalidMesh }
        return try VertexColors(
            buffer: device.buffer(of: colors, label: "Vertex colors"), count: colors.count, alpha: alpha)
    }

    public func makeVertexColors(
        in buffer: MTLBuffer, count: Int, alpha: VertexColors.Alpha = .ignored
    ) throws -> VertexColors {
        guard count > 0, buffer.device === device, buffer.hazardTrackingMode != .untracked,
            buffer.length >= count * MemoryLayout<SIMD4<UInt8>>.stride
        else { throw RenderError.invalidResource }
        return VertexColors(buffer: buffer, count: count, alpha: alpha)
    }

    public func makeTriangles(_ indices: [UInt32]) throws -> Triangles {
        guard let last = indices.max(), indices.count.isMultiple(of: 3) else { throw RenderError.invalidMesh }
        return try Triangles(
            buffer: device.buffer(of: indices, label: "Triangles"), indexCount: indices.count,
            vertexCount: Int(last) + 1)
    }

    public func makeLinkedTriangles(_ indices: [UInt32]) throws -> Triangles {
        var triangles = try makeTriangles(indices)
        triangles.neighbors = try neighbors(indices, vertexCount: triangles.vertexCount)
        return triangles
    }

    private func neighbors(_ indices: [UInt32], vertexCount: Int) throws -> MTLBuffer {
        var fan = [UInt32](repeating: 0, count: vertexCount + 1 + 2 * indices.count)
        guard UInt32(exactly: fan.count) != nil else { throw RenderError.invalidMesh }
        for index in indices { fan[Int(index)] += 2 }
        var end = UInt32(vertexCount + 1)
        for id in 0..<vertexCount {
            end += fan[id]
            fan[id] = end
        }
        fan[vertexCount] = end
        for corner in indices.indices {
            let first = corner - corner % 3, id = Int(indices[corner])
            fan[id] -= 2
            let place = Int(fan[id])
            fan[place] = indices[first + (corner + 1) % 3]
            fan[place + 1] = indices[first + (corner + 2) % 3]
        }
        return try device.buffer(of: fan, label: "Neighbors")
    }

    public func makeDeformableModel(
        vertices: MTLBuffer, triangles: Triangles, material: Material = Material()
    ) throws -> Model {
        guard vertices.device === device, triangles.buffer.device === device,
            vertices.hazardTrackingMode != .untracked,
            vertices.length >= triangles.vertexCount * MemoryLayout<Vertex>.stride
        else { throw RenderError.invalidResource }
        return try Model(
            vertices: vertices, indices: triangles.buffer,
            instances: device.buffer(of: [Instance()], label: "Instances"),
            indexCount: triangles.indexCount, vertexCount: triangles.vertexCount, isDeformable: true,
            instanceCount: 1, material: material, neighbors: triangles.neighbors)
    }

    public func makeSilhouette(
        points: MTLBuffer, triangles: Triangles, material: Material = Material()
    ) throws -> Model {
        guard points.device === device, triangles.buffer.device === device,
            points.hazardTrackingMode != .untracked,
            points.length >= triangles.vertexCount * MemoryLayout<SilhouettePoint>.stride
        else { throw RenderError.invalidResource }
        var model = try Model(
            vertices: points, indices: triangles.buffer,
            instances: device.buffer(of: [Instance()], label: "Instances"),
            indexCount: triangles.indexCount, vertexCount: triangles.vertexCount, isDeformable: true,
            instanceCount: 1, material: material)
        model.isSilhouette = true
        model.isVisible = false
        return model
    }
}

public struct Triangles {
    let buffer: MTLBuffer
    let indexCount: Int
    let vertexCount: Int
    var neighbors: MTLBuffer?

    public func first(_ count: Int) -> Triangles {
        precondition((1...(indexCount / 3)).contains(count))
        return Triangles(
            buffer: buffer, indexCount: 3 * count, vertexCount: vertexCount, neighbors: neighbors)
    }
}

extension Vertex {
    fileprivate var isValid: Bool {
        simd_length_squared(position).isFinite && simd_length_squared(uv).isFinite
            && simd_length_squared(normal).isFinite && simd_length_squared(normal) > 1e-12
    }
}

extension Instance {
    fileprivate var isValid: Bool {
        simd_length_squared(position).isFinite && simd_length_squared(tint).isFinite
            && simd_length_squared(scale).isFinite && scale.min() > 0 && abs(rotation.length - 1) < 0.001
    }
}

extension MTLTexture {
    func sRGBImage() throws -> CGImage {
        let rowBytes = width * 4
        var data = Data(count: height * rowBytes)
        data.withUnsafeMutableBytes { ptr in
            if let address = ptr.baseAddress {
                getBytes(address, bytesPerRow: rowBytes, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
            }
        }
        let alpha = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: rowBytes, space: space, bitmapInfo: [.byteOrder32Little, alpha],
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw RenderError.allocation("CGImage") }
        return image
    }
}

// Keep identity, not a strong reference to a previous scene's GPU buffers. A
// change of camera or exposure cannot alter a world-space shadow map.
private struct ShadowSignature: Equatable {
    struct Caster: Equatable {
        let identity: UUID
        let position, scale: V3
        let orientation: V4
        let doubleSided: Bool
        let time: Float?
        let revision: Int
        let cutout: Cutout?
    }
    struct Cutout: Equatable {
        let cutoff: Float
        let uvScale: SIMD2<Float>
        let texture: ObjectIdentifier?
    }
    let matrix: simd_float4x4
    let reachesTheSun: Bool
    let casters: [Caster]

    init(scene: Scene, time: Float) {
        matrix = scene.sun.shadowMatrix
        reachesTheSun = !scene.sun.stillShadows.isEmpty
        casters = scene.models.compactMap { model in
            guard model.castsShadow else { return nil }
            return Caster(
                identity: model.geometryID, position: model.transform.position, scale: model.transform.scale,
                orientation: model.transform.rotation.vector, doubleSided: model.isDoubleSided,
                time: model.material.surface == .grass ? time : nil, revision: model.revision,
                cutout: model.material.alphaCutoff.map {
                    Cutout(
                        cutoff: $0, uvScale: model.material.uvScale,
                        texture: model.material.texture.map(ObjectIdentifier.init))
                })
        }
    }
}

extension MTLPixelFormat {
    var isSampleableColor: Bool {
        switch self {
        case .invalid, .depth16Unorm, .depth32Float, .depth32Float_stencil8, .stencil8, .x32_stencil8,
            .r8Uint, .r8Sint, .r16Uint, .r16Sint, .r32Uint, .r32Sint, .rg8Uint, .rg8Sint, .rg16Uint, .rg16Sint,
            .rg32Uint, .rg32Sint, .rgba8Uint, .rgba8Sint, .rgba16Uint, .rgba16Sint, .rgba32Uint, .rgba32Sint,
            .rgb10a2Uint:
            return false
        default:
            return true
        }
    }
}
