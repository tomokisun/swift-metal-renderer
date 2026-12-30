import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

/// Parameters held constant for one progressive image.
public struct TraceSettings: Sendable {
    /// Maximum number of scattering vertices along the camera path.
    public var maxDepth: Int
    /// The radius of the thin lens. Zero is a pinhole.
    public var aperture: Float
    /// Distance from the camera to its focal plane. Nil focuses on the target.
    public var focusDistance: Float?
    /// Per-path radiance ceiling. Zero leaves the estimate unclamped.
    public var radianceLimit: Float
    /// Relative standard error for adaptive stopping after 32 samples. Zero disables it.
    public var noiseThreshold: Float
    /// Per-pixel sampling sequence seed.
    public var seed: UInt32

    /// Creates a deterministic sampling configuration.
    public init(
        maxDepth: Int = 6, aperture: Float = 0, focusDistance: Float? = nil,
        radianceLimit: Float = 0, noiseThreshold: Float = 0, seed: UInt32 = 47
    ) {
        self.maxDepth = maxDepth
        self.aperture = aperture
        self.focusDistance = focusDistance
        self.radianceLimit = radianceLimit
        self.noiseThreshold = noiseThreshold
        self.seed = seed
    }
}

final class TracePipelines {
    let prepare, filter, update, temporalInputs: MTLComputePipelineState
    let display: MTLRenderPipelineState

    private let library: MTLLibrary
    private var kernels = [UInt32: MTLComputePipelineState]()
    private static let transmission: UInt32 = 1 << 21

    static func progressiveFeatures(_ scene: Scene) -> UInt32 {
        scene.models.contains { $0.material.usesTransmission } ? .max : ~transmission
    }

    // Narrow the large live kernel to only the scattering and geometry paths
    // in the current scene. Re-evaluate the mask on material or weather changes.
    static func features(_ scene: Scene) -> UInt32 {
        var mask: UInt32 = 0
        for model in scene.models {
            mask |= 1 << model.material.surface.rawValue
            if model.material.refractionIndex != nil { mask |= 1 << 16 }
            if model.material.usesTransmission { mask |= transmission }
        }
        if scene.clouds != nil { mask |= 1 << 17 }
        if scene.ocean != nil { mask |= 1 << 18 }
        if !scene.lights.isEmpty || !scene.areaLights.isEmpty { mask |= 1 << 19 }
        if scene.environmentMap != nil { mask |= 1 << 20 }
        return mask
    }

    func integrator(features: UInt32) throws -> MTLComputePipelineState {
        if let kernel = kernels[features] { return kernel }
        let parameters = MTLFunctionConstantValues()
        var mask = features
        parameters.setConstantValue(&mask, type: .uint, index: 0)
        let function = try library.makeFunction(name: "tracePaths", constantValues: parameters)
        let kernel = try library.device.makeComputePipelineState(function: function)
        if kernels.count >= 16 { kernels.removeAll(keepingCapacity: true) }
        kernels[features] = kernel
        return kernel
    }

    init(_ library: MTLLibrary) throws {
        self.library = library
        func function(_ name: String) throws -> MTLFunction {
            guard let f = library.makeFunction(name: name) else { throw RenderError.shader(name) }
            return f
        }
        let device = library.device
        prepare = try device.makeComputePipelineState(function: function("prepareFilter"))
        filter = try device.makeComputePipelineState(function: function("filterRadiance"))
        update = try device.makeComputePipelineState(function: function("animateInstances"))
        temporalInputs = try device.makeComputePipelineState(function: function("writeTemporalInputs"))
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = try function("fullscreen")
        desc.fragmentFunction = try function("presentTrace")
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        display = try device.makeRenderPipelineState(descriptor: desc)
    }
}

extension Renderer {
    /// Whether this device can use the ray-tracing path and Tier 2 argument buffers.
    public var supportsPathTracing: Bool {
        #if targetEnvironment(simulator)
            false
        #else
            device.supportsRaytracing && device.argumentBuffersSupport == .tier2
        #endif
    }

    /// Freezes transforms, lighting and animation time for a progressive path-traced image.
    public func makePathTracer(
        _ scene: Scene, camera: Camera, time: Float = 0, width: Int, height: Int,
        settings: TraceSettings = TraceSettings()
    ) throws -> PathTracer {
        try buildTracer(
            scene, camera: camera, time: time, width: width, height: height,
            settings: settings, refittable: false)
    }

    func buildTracer(
        _ scene: Scene, camera: Camera, time: Float, width: Int, height: Int,
        settings: TraceSettings, refittable: Bool
    ) throws -> PathTracer {
        guard supportsPathTracing else { throw RenderError.rayTracingUnavailable }
        try validate(scene)
        guard camera.isTraceable, (1...16384).contains(width), (1...16384).contains(height),
            width * height <= 16_777_216,
            (1...32).contains(settings.maxDepth), settings.aperture.isFinite, settings.aperture >= 0,
            (settings.focusDistance ?? 1) > 0, (settings.focusDistance ?? 1).isFinite,
            settings.radianceLimit >= 0, settings.radianceLimit.isFinite,
            settings.noiseThreshold >= 0, settings.noiseThreshold.isFinite, time.isFinite
        else { throw RenderError.invalidTrace }
        let states = try tracePipelines ?? TracePipelines(pipelines.library)
        tracePipelines = states
        return try PathTracer(
            renderer: self, scene: scene, camera: camera, time: time, width: width,
            height: height, settings: settings, pipelines: states, refittable: refittable)
    }
}

struct TraceUniforms {
    var frame, counts: SIMD4<UInt32>
    var lens: V4
    var jitter = V4.zero
    var previousViewProjection = matrix_identity_float4x4
}

private struct Estimate {
    var radiance: V4
    var count: UInt32
}

/// Accumulates an immutable scene with Metal ray queries. Use on one serial drawing context.
public final class PathTracer {
    /// The width of the captured film in pixels.
    public let width: Int
    /// The height of the captured film in pixels.
    public let height: Int
    /// The number of submitted sampling passes since the last reset.
    public private(set) var samples = 0
    /// Whether to run the edge-aware filter on display and snapshot output.
    public var denoise = true
    /// The tone-mapping exposure in stops. Changing it retains accumulated radiance.
    public var exposure: Float
    /// The elapsed GPU time of the last synchronous refinement in seconds.
    public private(set) var lastGPUTime: Double = 0
    private let settings: TraceSettings
    private let progressiveFeatures: UInt32
    let renderer: Renderer
    let geometry: TraceGeometry
    let pipelines: TracePipelines
    let estimates, guides: MTLBuffer
    var lights: MTLBuffer
    private let ping, pong: MTLTexture
    let scene: Scene
    private let time: Float
    var frame: FrameUniforms
    var uniforms: TraceUniforms
    private var lastCommand: MTLCommandBuffer?

    init(
        renderer: Renderer, scene: Scene, camera: Camera, time: Float, width: Int, height: Int,
        settings: TraceSettings, pipelines: TracePipelines, live: Bool = false, refittable: Bool = false
    ) throws {
        self.renderer = renderer
        self.scene = scene
        self.settings = settings
        progressiveFeatures = TracePipelines.progressiveFeatures(scene)
        self.time = time
        self.width = width
        self.height = height
        self.pipelines = pipelines
        exposure = scene.exposure
        frame = FrameUniforms(
            scene: scene, camera: camera, time: time, width: width, height: height,
            mode: .shaded, quality: renderer.quality)
        uniforms = TraceUniforms(
            frame: [UInt32(width), UInt32(height), 0, UInt32(settings.maxDepth)],
            counts: [UInt32(scene.lights.count), UInt32(scene.areaLights.count), settings.seed, 0],
            lens: [
                settings.focusDistance ?? max(0.001, distance(camera.position, camera.target)),
                settings.aperture, settings.radianceLimit, settings.noiseThreshold,
            ])
        let device = renderer.device
        geometry = try TraceGeometry(renderer: renderer, scene: scene, time: time, dynamic: live || refittable)
        lights = try Self.lightBuffer(scene, device: device)
        let pixelCount = width * height
        guard
            let estimates = device.makeBuffer(
                length: pixelCount * MemoryLayout<Estimate>.stride, options: .storageModeShared),
            let guides = device.makeBuffer(length: pixelCount * 24, options: .storageModePrivate)
        else {
            throw RenderError.allocation("Accumulation")
        }
        self.estimates = estimates
        self.guides = guides
        estimates.label = "Radiance and variance"
        guides.label = "Normals, depth and albedo"
        ping = try device.texture(
            "Filter A", .rgba16Float, live ? 1 : width, live ? 1 : height, usage: [.shaderRead, .shaderWrite])
        pong = try device.texture(
            "Filter B", .rgba16Float, live ? 1 : width, live ? 1 : height, usage: [.shaderRead, .shaderWrite])
    }

    static func lightBuffer(_ scene: Scene, device: MTLDevice) throws -> MTLBuffer {
        var parameters = [V4]()
        for light in scene.lights {
            parameters += [V4(light.position, light.range), V4(light.intensity, 0), .zero, .zero]
        }
        for area in scene.areaLights {
            parameters += [
                V4(area.center, area.isVisibleToCamera ? 1 : 0), V4(area.radiance, area.isTwoSided ? 1 : 0),
                V4(area.halfU, 0), V4(area.halfV, 0),
            ]
        }
        if parameters.isEmpty { parameters = [.zero, .zero, .zero, .zero] }
        return try device.buffer(of: parameters, label: "Trace lights")
    }

    /// Changes the camera, discarding accumulated samples but retaining the geometry hierarchy.
    public func reset(camera: Camera) {
        frame = FrameUniforms(
            scene: scene, camera: camera, time: time, width: width, height: height,
            mode: .shaded, quality: renderer.quality)
        uniforms.lens.x = settings.focusDistance ?? max(0.001, distance(camera.position, camera.target))
        samples = 0
        lastGPUTime = 0
    }

    func commandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = renderer.queue.makeCommandBuffer() else { throw RenderError.allocation("Trace command") }
        buffer.label = "Trace \(samples + 1)"
        return buffer
    }

    func compute(
        _ state: MTLComputePipelineState, command: MTLCommandBuffer, name: String,
        setup: (MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let encoder = command.makeComputeCommandEncoder() else { throw RenderError.allocation(name) }
        encoder.label = name
        encoder.setComputePipelineState(state)
        setup(encoder)
        let w = state.threadExecutionWidth
        let h = min(4, state.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreadgroups(
            MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }

    func trace(
        _ command: MTLCommandBuffer, index: Int, layer: CloudLayer?,
        features: UInt32? = nil
    ) throws {
        let integrator = try pipelines.integrator(features: features ?? progressiveFeatures)
        try renderer.sky.update(frame, pipeline: renderer.pipelines.sky, in: command)
        let (shape, probes) = try renderer.cloudField.textures(
            for: layer, frame: frame, renderer: renderer, in: command)
        let waterFlux = try renderer.waterLight.texture(frame: frame, renderer: renderer, command: command)
        uniforms.frame.z = UInt32(truncatingIfNeeded: index)
        try compute(integrator, command: command, name: "Path integration") { encoder in
            encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<TraceUniforms>.stride, index: 1)
            encoder.setAccelerationStructure(geometry.topLevel, bufferIndex: 2)
            encoder.setBuffer(geometry.objects, offset: 0, index: 3)
            encoder.setBuffer(lights, offset: 0, index: 4)
            encoder.setBuffer(estimates, offset: 0, index: 5)
            encoder.setBuffer(guides, offset: 0, index: 6)
            encoder.setBuffer(geometry.previous ?? geometry.transforms, offset: 0, index: 7)
            encoder.setTexture(renderer.noise.map, index: 0)
            encoder.setTexture(renderer.noise.slopes, index: 1)
            encoder.setTexture(renderer.noise.volume, index: 2)
            encoder.setBuffer(
                scene.environmentMap?.distribution ?? renderer.sky.zeroIrradiance, offset: 0, index: 8)
            encoder.setTexture(scene.environmentMap?.image ?? renderer.sky.texture, index: 3)
            encoder.setTexture(shape, index: 4)
            encoder.setTexture(probes, index: 5)
            encoder.setTexture(waterFlux, index: 6)
            encoder.setBuffer(renderer.cloudField.network, offset: 0, index: 9)
            for resource in geometry.resources { encoder.useResource(resource, usage: .read) }
        }
    }

    private func resolve(_ command: MTLCommandBuffer, to target: MTLTexture) throws {
        guard target.device === renderer.device, target.pixelFormat == .bgra8Unorm_srgb,
            target.textureType == .type2D,
            target.sampleCount == 1, target.usage == .unknown || target.usage.contains(.renderTarget)
        else {
            throw RenderError.invalidResource
        }
        try compute(pipelines.prepare, command: command, name: "Resolve film") { encoder in
            encoder.setBuffer(estimates, offset: 0, index: 0)
            encoder.setTexture(ping, index: 0)
        }
        var input = ping, output = pong
        if denoise {
            for level in [1, 2, 4] {
                var step = UInt32(level)
                try compute(pipelines.filter, command: command, name: "À trous \(level)") { encoder in
                    encoder.setBuffer(guides, offset: 0, index: 0)
                    encoder.setBytes(&step, length: MemoryLayout<UInt32>.stride, index: 1)
                    encoder.setTexture(input, index: 0)
                    encoder.setTexture(output, index: 1)
                }
                swap(&input, &output)
            }
        }
        try present(command, input: input, to: target)
    }

    func present(_ command: MTLCommandBuffer, input: MTLTexture, to target: MTLTexture) throws {
        let halo = try renderer.diffusionTexture(for: input, command: command)
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = target
        descriptor.colorAttachments[0].loadAction = .dontCare
        descriptor.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw RenderError.allocation("Trace display")
        }
        encoder.label = "Path-traced display"
        encoder.setRenderPipelineState(pipelines.display)
        frame.atmosphere.y = exp2(exposure)
        encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        var film = FilmUniforms(renderer.filmResponse, time: frame.camera.w)
        encoder.setFragmentBytes(&film, length: MemoryLayout<FilmUniforms>.stride, index: 1)
        encoder.setFragmentTexture(input, index: 0)
        encoder.setFragmentTexture(halo, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    /// Submits a progressive frame. Disable sampling to redisplay an existing film.
    public func draw(
        to drawable: CAMetalDrawable, sampling: Bool = true,
        completion: MTLCommandBufferHandler? = nil
    ) throws {
        let command = try commandBuffer()
        let needsSample = sampling || samples == 0
        if needsSample { try trace(command, index: samples, layer: scene.clouds) }
        try resolve(command, to: drawable.texture)
        if let completion { command.addCompletedHandler(completion) }
        command.present(drawable)
        command.commit()
        lastCommand = command
        if needsSample { samples += 1 }
    }

    /// Adds the specified number of samples per active pixel and waits for the GPU.
    public func refine(samples count: Int) throws {
        guard (1...1_000_000).contains(count) else { throw RenderError.invalidTrace }
        var remaining = count
        lastGPUTime = 0
        while remaining > 0 {
            let command = try commandBuffer()
            let batch = min(remaining, width * height > 2_000_000 ? 1 : 4)
            for i in 0..<batch { try trace(command, index: samples + i, layer: scene.clouds) }
            command.commit()
            lastCommand = command
            try wait()
            samples += batch
            remaining -= batch
            lastGPUTime += command.gpuEndTime - command.gpuStartTime
        }
    }

    // A moving exposure samples successive scene states into the SAME linear
    // radiance accumulator. Refitting the instance hierarchy preserves mesh storage.
    func integrate(_ sample: ExposureSample, paths: Int) throws {
        try validateAnimation(sample.scene)
        guard sample.camera.isTraceable, sample.time.isFinite else { throw RenderError.invalidTrace }
        let camera =
            try sample.lens?.frame(sample.camera, aspectRatio: Float(width) / Float(height)) ?? sample.camera
        let lensSettings = sample.lens?.applying(to: settings) ?? settings
        frame = FrameUniforms(
            scene: sample.scene, camera: camera, time: sample.time,
            width: width, height: height, mode: .shaded, quality: renderer.quality)
        uniforms.lens.x = lensSettings.focusDistance ?? max(0.001, distance(camera.position, camera.target))
        uniforms.lens.y = lensSettings.aperture
        if !sample.scene.lights.isEmpty || !sample.scene.areaLights.isEmpty {
            lights = try Self.lightBuffer(sample.scene, device: renderer.device)
        }
        let features = TracePipelines.progressiveFeatures(sample.scene)
        var remaining = paths
        while remaining > 0 {
            let command = try commandBuffer()
            if remaining == paths { try updateTransforms(command, scene: sample.scene) }
            let count = min(remaining, width * height > 2_000_000 ? 1 : 4)
            for i in 0..<count {
                try trace(command, index: samples + i, layer: sample.scene.clouds, features: features)
            }
            command.commit()
            lastCommand = command
            try wait()
            samples += count
            remaining -= count
            lastGPUTime += command.gpuEndTime - command.gpuStartTime
        }
    }

    private func wait() throws {
        lastCommand?.waitUntilCompleted()
        if let error = lastCommand?.error { throw RenderError.execution(error.localizedDescription) }
    }

    /// Returns unfiltered, untone-mapped RGB radiance in row-major order, top row first.
    public func linearPixels() throws -> [SIMD3<Float>] {
        guard samples > 0 else { throw RenderError.invalidTrace }
        try wait()
        let storage = estimates.contents().assumingMemoryBound(to: Estimate.self)
        return (0..<width * height).map { i in
            let c = storage[i].radiance
            return V3(c.x, c.y, c.z)
        }
    }

    /// Resolves the accumulated image into an sRGB render target without a CPU readback.
    @discardableResult
    public func render(to texture: MTLTexture) throws -> MTLCommandBuffer {
        guard samples > 0 else { throw RenderError.invalidTrace }
        let command = try commandBuffer()
        try resolve(command, to: texture)
        command.commit()
        lastCommand = command
        return command
    }

    /// Returns the current film as an sRGB image, using the chosen display filter and exposure.
    public func snapshot() throws -> CGImage {
        guard samples > 0 else { throw RenderError.invalidTrace }
        let target = try renderer.device.texture(
            "Trace still", .bgra8Unorm_srgb, width, height,
            usage: .renderTarget, storage: .shared)
        try render(to: target)
        try wait()
        return try target.sRGBImage()
    }
}

extension PathTracer {
    /// Writes scene-linear radiance in the RGB Portable FloatMap format.
    public func writePFM(to url: URL) throws {
        let pixels = try linearPixels()
        var data = Data("PF\n\(width) \(height)\n-1.0\n".utf8)
        var row = [Float](repeating: 0, count: width * 3)
        for y in (0..<height).reversed() {
            for x in 0..<width {
                let c = pixels[y * width + x]
                row[x * 3] = c.x
                row[x * 3 + 1] = c.y
                row[x * 3 + 2] = c.z
            }
            row.withUnsafeBytes { data.append(contentsOf: $0) }
        }
        try data.write(to: url, options: .atomic)
    }

}
