import CoreGraphics
import Foundation
import Metal
import QuartzCore
import simd

/// One command queue, immutable native Metal ray tracing pipelines and a single display transform.
public final class Engine: Sendable {
    public let device: MTLDevice
    public let splitGlass: Bool
    let queue: MTLCommandQueue
    let pour: MTLComputePipelineState
    let compound: MTLComputePipelineState
    let transport, mechanical, resolve, smooth, stabilize, capture, decode, chroma: MTLComputePipelineState
    let combine: MTLComputePipelineState?
    let finish: MTLRenderPipelineState

    /// An optional app library may contain both traceCamera and traceCameraPreview.
    /// SwiftPM clients can omit it to compile a single kernel on demand.
    public init(
        device external: MTLDevice? = MTLCreateSystemDefaultDevice(), splitGlass: Bool = true,
        library precompiled: MTLLibrary? = nil
    ) throws {
        self.splitGlass = splitGlass
        guard let gpu = external, gpu.supportsRaytracing else { throw ArgentError.rayTracingUnavailable }
        device = gpu
        guard let queue = gpu.makeCommandQueue() else { throw ArgentError.resource("Command queue") }
        self.queue = queue
        let library: MTLLibrary
        if let precompiled {
            guard precompiled.device === gpu else { throw ArgentError.invalid("Metalライブラリのデバイス") }
            library = precompiled
        } else {
            library = try Self.runtimeLibrary(on: gpu, splitGlass: splitGlass)
        }
        func function(_ name: String) throws -> MTLFunction {
            guard let fn = library.makeFunction(name: name) else { throw ArgentError.resource(name) }
            return fn
        }
        pour = try gpu.makeComputePipelineState(function: function("pourCoffee"))
        let tracer = !splitGlass && precompiled != nil ? "traceCameraPreview" : "traceCamera"
        transport = try Self.tracer(library, name: tracer)
        mechanical = try Self.tracer(library, name: tracer, mechanical: true)
        compound = try Self.tracer(library, name: tracer, objective: true)
        decode = try gpu.makeComputePipelineState(function: function("decodeMosaic"))
        chroma = try gpu.makeComputePipelineState(function: function("cleanMosaic"))
        capture = try gpu.makeComputePipelineState(function: function("sampleMosaic"))
        stabilize = try gpu.makeComputePipelineState(function: function("stabilizeView"))
        resolve = try gpu.makeComputePipelineState(function: function("resolveImage"))
        combine = try library.makeFunction(name: "combineExposures").map {
            try gpu.makeComputePipelineState(function: $0)
        }
        smooth = try gpu.makeComputePipelineState(function: function("reconstruct"))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.label = "Photographic print"
        descriptor.vertexFunction = try function("coverFrame")
        descriptor.fragmentFunction = try function("printImage")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm_srgb
        finish = try gpu.makeRenderPipelineState(descriptor: descriptor)
    }

    static func runtimeLibrary(
        on gpu: MTLDevice, splitGlass: Bool, lightPaths: Bool = false, spectral: Bool = false
    ) throws -> MTLLibrary {
        let directory = Bundle.module.resourceURL!.appending(path: "Shaders")
        var parts = [
            "Interface", "Stochastic", "Pour", "Organic", "Surfaces", "Illumination", "Diffusion", "Optics",
        ]
        var source = splitGlass ? "#define FULL_GLASS 1\n" : "#define FULL_GLASS 0\n"
        if lightPaths {
            source += "#define LIGHT_PATHS 1\n"
            parts.append("Photons")
        }
        if spectral { source += "#define SPECTRAL_GLASS 1\n" }
        parts += ["Objective", "Vapor", "Integrate", "Track", "Capture", "Develop"]
        for part in parts {
            let file = directory.appending(path: part + ".metal")
            source += "\n#line 1 \"\(part).metal\"\n"
            source += try String(contentsOf: file, encoding: .utf8)
        }
        let options = MTLCompileOptions()
        options.languageVersion = .version4_0
        return try gpu.makeLibrary(source: source, options: options)
    }

    static func tracer(
        _ library: MTLLibrary, name: String = "traceCamera", mechanical: Bool = false, objective: Bool = false
    ) throws -> MTLComputePipelineState {
        var simple = mechanical
        var realLens = objective
        let constants = MTLFunctionConstantValues()
        constants.setConstantValue(&realLens, type: .bool, index: 1)
        constants.setConstantValue(&simple, type: .bool, index: 0)
        let fn = try library.makeFunction(name: name, constantValues: constants)
        return try library.device.makeComputePipelineState(function: fn)
    }

    func upload<Element>(_ array: [Element], _ label: String) throws -> MTLBuffer {
        try array.withUnsafeBytes { data in
            guard !data.isEmpty, data.count <= device.maxBufferLength, let ptr = data.baseAddress,
                let memory = device.makeBuffer(bytes: ptr, length: data.count, options: .storageModeShared)
            else { throw ArgentError.resource(label) }
            memory.label = label
            return memory
        }
    }

    /// Builds a triangle acceleration structure on the GPU and waits for completion.
    public func prepare(_ stage: Stage) throws -> Model {
        try stage.validate()
        let vertices = try upload(stage.vertices, "Metric vertices")
        let indices = try upload(stage.indices, "Topology")
        let materials = try upload(stage.substances.map(GPUSubstance.init), "Optical materials")
        let mesh = MTLAccelerationStructureTriangleGeometryDescriptor()
        mesh.vertexBuffer = vertices
        mesh.vertexFormat = .float3
        mesh.vertexStride = MemoryLayout<GPUVertex>.stride
        mesh.indexBuffer = indices
        mesh.indexType = .uint32
        mesh.triangleCount = stage.triangleCount
        mesh.opaque = true
        let layout = MTLPrimitiveAccelerationStructureDescriptor()
        layout.geometryDescriptors = [mesh]
        let bytes = device.accelerationStructureSizes(descriptor: layout)
        guard let bvh = device.makeAccelerationStructure(size: bytes.accelerationStructureSize),
            let work = device.makeBuffer(
                length: max(1, bytes.buildScratchBufferSize), options: .storageModePrivate),
            let task = queue.makeCommandBuffer(), let build = task.makeAccelerationStructureCommandEncoder()
        else { throw ArgentError.resource("Triangle BVH") }
        bvh.label = "Workshop triangles"
        build.build(accelerationStructure: bvh, descriptor: layout, scratchBuffer: work, scratchBufferOffset: 0)
        build.endEncoding()
        task.commit()
        task.waitUntilCompleted()
        if let failure = task.error { throw ArgentError.gpu(failure.localizedDescription) }
        let foam = try mixFoam(needed: stage.substances.contains { $0.finish == .microfoam }, pattern: stage.pour)
        let compact =
            stage.vapor == nil
            && stage.substances.allSatisfy {
                ($0.finish.rawValue <= Finish.velvet.rawValue || $0.finish == .emitter) && $0.subsurface == 0
            }
        var model = Model(
            engine: self, mechanicalOnly: compact, foam: foam, vertices: vertices, indices: indices,
            materials: materials, bvh: bvh,
            panels: stage.panels, vapor: stage.vapor, ambient: stage.ambient,
            hasFlags: stage.substances.contains { !$0.visibleToCamera },
            hasEmitters: stage.substances.contains { $0.finish == .emitter }, triangleCount: stage.triangleCount)
        let spectral = stage.sampleWavelengths || stage.substances.contains { $0.abbeNumber != nil }
        let interfaces = stage.substances.contains { $0.exterior != nil }
        let diffusers = stage.panels.contains { $0.reflectance.max() > 0 }
        if spectral || interfaces || diffusers || stage.caustics != nil {
            model.lightPaths = try LightPaths(model: model, stage: stage, spectral: spectral)
        }
        return model
    }
}

/// A compiled, immutable scene that can be photographed many times.
public struct Model {
    let engine: Engine
    let mechanicalOnly: Bool
    let foam: MTLTexture
    let vertices, indices, materials: MTLBuffer
    let bvh: MTLAccelerationStructure
    let panels: [Panel]
    let vapor: Vapor?
    let ambient: Color
    let hasFlags: Bool
    let hasEmitters: Bool
    var lightPaths: LightPaths?
    /// Time spent transporting light to the receiver. Does not include shader compilation.
    public var causticGPUSeconds: Double { lightPaths?.seconds ?? 0 }
    public var causticBytes: Int { lightPaths?.byteCount ?? 0 }
    public let triangleCount: Int

    public func camera(
        _ pose: Camera, size: RenderSize,
        maxBounces: Int = 10, seed: UInt32 = 211
    ) throws -> Sensor {
        try Sensor(model: self, pose: pose, size: size, depth: maxBounces, seed: seed)
    }
}

private struct Estimate {
    var mean: Quad
    var albedo: SIMD4<Float16>
    var normal: SIMD4<Float16>
}

/// A progressive HDR film back. Access from one serial drawing context.
public final class Sensor {
    public let size: RenderSize
    public private(set) var sampleCount = 0
    public private(set) var gpuSeconds: Double = 0
    public var printSettings = Exposure()
    public var denoise = true
    /// Let the local radiance uncertainty determine how much smoothing to
    /// retain at high sample counts. Useful for small, defocused emitters.
    public var adaptiveDenoising = false
    public var radianceLimit: Float = 60
    public var grainFrame: UInt32 = 0
    private let scene: Model
    private let rays: MTLBuffer
    private let lamps: MTLBuffer
    private let bufferA, bufferB: MTLTexture
    private var constants: ViewUniforms
    private var tileCounts: MTLBuffer?
    private var last: MTLCommandBuffer?
    private var history: History?
    private var optics: Objective?
    private var referenceWavelength = false
    private var engine: Engine { scene.engine }

    fileprivate init(model: Model, pose: Camera, size: RenderSize, depth: Int, seed: UInt32) throws {
        try size.validate()
        try pose.validate()
        guard (1...40).contains(depth) else { throw ArgentError.invalid("反射回数") }
        scene = model
        self.size = size
        let engine = model.engine, gpu = engine.device
        let bytes = size.width * size.height * MemoryLayout<Estimate>.stride
        guard bytes <= gpu.maxBufferLength, let storage = gpu.makeBuffer(length: bytes, options: .storageModeShared)
        else { throw ArgentError.resource("Path estimates") }
        rays = storage
        var lights = model.panels.enumerated().map { index, lamp in
            GPUEmitter(lamp, occluders: lamp.possibleBlockers(in: model.panels, index: index))
        }
        if lights.isEmpty {
            lights = [
                GPUEmitter(Panel(center: .zero, horizontal: [1, 0, 0], vertical: [0, 1, 0], radiance: .zero))
            ]
        }
        lamps = try engine.upload(lights, "Luminous panels")
        let lens = LensState(pose, size: size)
        constants = ViewUniforms(
            start: lens, end: lens, field: Quad(model.ambient, 60), lens: [Float(pose.blades), 0, 0, 1],
            film: .zero, size: [UInt32(size.width), UInt32(size.height), 0, 0],
            path: [UInt32(depth), UInt32(model.panels.count), seed, 0])
        try constants.configureOptics(pose, pose, size: size)
        optics = pose.objective
        constants.configureSensor(for: pose, size: size)
        constants.gate = [0, 0, UInt32(size.width), UInt32(size.height)]
        if let v = model.vapor {
            constants.mist = Quad(v.center, v.radius)
            constants.flow = [v.height, v.extinction, 0, 0]
        }
        func scratch(_ label: String) throws -> MTLTexture {
            let config = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: size.width, height: size.height, mipmapped: true)
            config.mipmapLevelCount = min(config.mipmapLevelCount, 7)
            config.storageMode = .private
            config.usage = [.shaderRead, .shaderWrite]
            guard let t = gpu.makeTexture(descriptor: config) else { throw ArgentError.resource(label) }
            t.label = label
            return t
        }
        bufferA = try scratch("Film radiance")
        bufferB = try scratch("Reconstruction")
    }

    /// Opens a new exposure. Motion is integrated by sampling the lens trajectory along the shutter interval.
    public func reset(
        _ camera: Camera, shutterEnd: Camera? = nil, seed: UInt32? = nil,
        time: Float = 0, duration: Float = 0
    ) throws {
        guard time.isFinite, duration.isFinite, duration >= 0 else { throw ArgentError.invalid("露光時刻") }
        try camera.validate()
        let end = shutterEnd ?? camera
        try end.validate()
        guard dot(camera.forward, end.forward) > 0, dot(camera.right, end.right) > 0 else {
            throw ArgentError.invalid("シャッター区間のカメラ回転")
        }
        try constants.configureOptics(camera, end, size: size)
        optics = camera.objective
        referenceWavelength = false
        constants.flow.z = time
        constants.flow.w = duration
        constants.start = LensState(camera, size: size)
        constants.end = LensState(end, size: size)
        if let seed { constants.path.z = seed }
        constants.lens.x = Float(camera.blades)
        constants.configureSensor(for: camera, size: size)
        sampleCount = 0
        gpuSeconds = 0
        constants.schedule = .zero
        tileCounts = nil
        history = nil
    }

    /// Starts one single-sample viewfinder exposure. With denoising enabled,
    /// the display reuses matches from the last developed view of this model.
    /// Linear RGB and EXR always contain only the current exposure.
    /// A single-wavelength preview uses the d-line index for surface
    /// refraction and keeps the full-color precomputed irradiance.
    public func track(_ pose: Camera, seed: UInt32, time: Float = 0, referenceWavelength: Bool = false) throws {
        let saved = history
        try reset(pose, seed: seed, time: time)
        guard pose.objective == nil else { return }
        self.referenceWavelength = referenceWavelength
        history = try saved ?? History(size: size, device: engine.device)
        history?.pending = true
    }

    /// Discards temporal matches but retains the buffers for the next gesture.
    public func clearTracking() { history?.invalidate() }

    private func command() throws -> MTLCommandBuffer {
        guard let cmd = engine.queue.makeCommandBuffer() else { throw ArgentError.resource("Exposure") }
        cmd.label = "Exposure from sample \(sampleCount)"
        return cmd
    }

    private func encode(
        _ pipeline: MTLComputePipelineState, into cmd: MTLCommandBuffer, tiles: Int = 0,
        _ bind: (MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let encoder = cmd.makeComputeCommandEncoder() else { throw ArgentError.resource("Ray dispatch") }
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&constants, length: MemoryLayout<ViewUniforms>.stride, index: 0)
        encoder.setBuffer(rays, offset: 0, index: 1)
        bind(encoder)
        let width = pipeline.threadExecutionWidth
        let height = max(1, min(4, pipeline.maxTotalThreadsPerThreadgroup / width))
        if tiles > 0 {
            encoder.dispatchThreadgroups(
                MTLSize(width: tiles, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        } else {
            encoder.dispatchThreads(
                MTLSize(width: size.width, height: size.height, depth: 1),
                threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        }
        encoder.endEncoding()
    }

    private func sample(_ cmd: MTLCommandBuffer, count: Int, jobs: MTLBuffer? = nil, tiles: Int = 0) throws {
        guard tileCounts == nil || jobs != nil, count >= 1, count <= 64, sampleCount <= 4_000_000 - count,
            radianceLimit.isFinite, radianceLimit >= 0
        else { throw ArgentError.invalid("サンプル数または光量上限") }
        constants.size.z = UInt32(sampleCount)
        constants.size.w = UInt32(count)
        constants.field.w = radianceLimit
        constants.schedule.x = UInt32(tiles)
        constants.schedule.w =
            (scene.hasFlags ? 1 : 0) | (scene.hasEmitters ? 2 : 0) | (referenceWavelength ? 4 : 0)
        let pipeline: MTLComputePipelineState
        if let field = scene.lightPaths {
            pipeline = optics == nil ? field.thin : field.compound
        } else {
            pipeline =
                optics == nil ? (scene.mechanicalOnly ? engine.mechanical : engine.transport) : engine.compound
        }
        try encode(pipeline, into: cmd, tiles: tiles) { e in
            if let optics {
                optics.data.withUnsafeBytes { bytes in
                    e.setBytes(bytes.baseAddress!, length: bytes.count, index: 8)
                }
            }
            scene.lightPaths?.bind(e)
            e.setBuffer(jobs ?? scene.indices, offset: 0, index: 7)
            e.setAccelerationStructure(scene.bvh, bufferIndex: 2)
            e.setBuffer(scene.vertices, offset: 0, index: 3)
            e.setBuffer(scene.indices, offset: 0, index: 4)
            e.setBuffer(scene.materials, offset: 0, index: 5)
            e.setBuffer(lamps, offset: 0, index: 6)
            e.setTexture(scene.foam, index: 0)
        }
    }

    private func complete(_ cmd: MTLCommandBuffer, count: Int) throws {
        cmd.commit()
        last = cmd
        cmd.waitUntilCompleted()
        if let err = cmd.error { throw ArgentError.gpu(err.localizedDescription) }
        sampleCount += count
        gpuSeconds += max(0, cmd.gpuEndTime - cmd.gpuStartTime)
    }

    /// Adds an exact number of samples per pixel. Display settings do not affect the estimator.
    public func expose(samples: Int) throws {
        guard samples > 0, samples <= 4_000_000 - sampleCount else { throw ArgentError.invalid("サンプル数") }
        var left = samples
        while left > 0 {
            let quota = size.width * size.height > 4_000_000 ? 2 : 8
            let n = min(left, quota)
            let cmd = try command()
            try sample(cmd, count: n)
            try complete(cmd, count: n)
            left -= n
        }
    }

    /// Adds every sample of another uniform exposure, in scene-linear space.
    /// This retains the receiver's first-hit guides, camera, seed and print settings.
    /// Use distinct random seeds for the shutter slices. No display image is read.
    /// The other exposure remains available. GPU time includes both sample sets.
    public func integrate(_ other: Sensor) throws {
        guard self !== other, engine.device === other.engine.device, size == other.size,
            constants.gate == other.constants.gate, tileCounts == nil, other.tileCounts == nil,
            history == nil, other.history == nil, sampleCount > 0, other.sampleCount > 0,
            sampleCount <= 4_000_000 - other.sampleCount
        else {
            throw ArgentError.invalid("同じ画素配置の均一露光を2つ指定してください。")
        }
        guard let combine = engine.combine else { throw ArgentError.resource("combineExposures") }
        for film in [self, other] {
            film.last?.waitUntilCompleted()
            if let failure = film.last?.error { throw ArgentError.gpu(failure.localizedDescription) }
        }
        let cmd = try command()
        cmd.label = "Integrate shutter slices"
        constants.size.z = UInt32(sampleCount)
        constants.size.w = UInt32(other.sampleCount)
        try encode(combine, into: cmd) { encoder in
            encoder.setBuffer(other.rays, offset: 0, index: 2)
        }
        try complete(cmd, count: other.sampleCount)
        gpuSeconds += other.gpuSeconds
    }

    private func reconstruct(_ cmd: MTLCommandBuffer, including extra: Int = 0) throws -> (
        MTLTexture, MTLTexture, History?
    ) {
        let p = printSettings
        try p.validate()
        if adaptiveDenoising { constants.schedule.w |= 8 } else { constants.schedule.w &= ~UInt32(8) }
        guard sampleCount + extra > 0 else { throw ArgentError.invalid("未露光") }
        constants.film = [exp2(p.ev), p.iso, p.halo, Float(grainFrame)]
        constants.lens.y = p.temperature
        constants.lens.z = optics == nil ? p.naturalFalloff : 0
        constants.lens.w = p.saturation
        constants.path.w = p.channel.rawValue
        let mosaic = p.channel == .photo && p.development == .bayer && min(size.width, size.height) >= 3
        constants.detector.x = mosaic ? 1 : 0
        constants.size.z = UInt32(sampleCount + extra)
        let tracking =
            denoise && p.channel == .photo && sampleCount + extra == 1 && tileCounts == nil ? history : nil
        if let tracking {
            var old = tracking.previous ?? constants.start
            if tracking.previous == nil { old.eye.w = 0 }
            constants.schedule.z = tracking.pending ? 1 : 2
            try encode(engine.stabilize, into: cmd) { encoder in
                encoder.setBuffer(tracking.input, offset: 0, index: 2)
                encoder.setBuffer(tracking.output, offset: 0, index: 3)
                encoder.setBytes(&old, length: MemoryLayout<LensState>.stride, index: 4)
                encoder.setTexture(bufferA, index: 0)
            }
        } else {
            constants.schedule.z = 0
            try encode(engine.resolve, into: cmd) { e in
                e.setBuffer(tileCounts ?? scene.indices, offset: 0, index: 2)
                e.setTexture(bufferA, index: 0)
            }
        }
        var source = bufferA, destination = bufferB
        if denoise && p.channel == .photo {
            for pass in [1, 2, 4] {
                var step = UInt32(pass)
                try encode(engine.smooth, into: cmd) { encoder in
                    encoder.setBytes(&step, length: 4, index: 2)
                    encoder.setTexture(source, index: 0)
                    encoder.setTexture(destination, index: 1)
                }
                swap(&source, &destination)
            }
        }
        return (source, destination, tracking)
    }

    private func develop(
        _ cmd: MTLCommandBuffer, to target: MTLTexture, including extra: Int = 0, scaled: Bool = false
    ) throws {
        let sameSize = target.width == size.width && target.height == size.height
        guard target.device === engine.device, sameSize || scaled,
            target.pixelFormat == .bgra8Unorm_srgb, target.sampleCount == 1,
            target.usage == .unknown || target.usage.contains(.renderTarget)
        else { throw ArgentError.invalid("出力バッファ") }
        let (source, destination, tracking) = try reconstruct(cmd, including: extra)
        try engine.encodePrint(on: cmd, to: target, radiance: source, secondary: destination, settings: constants)
        tracking?.advance(to: constants.start)
    }

    func frameTile(origin: SIMD2<Int>, gate: RenderSize, pose: Camera, end: Camera) throws {
        try constants.configureOptics(pose, end, size: gate)
        constants.gate = [UInt32(origin.x), UInt32(origin.y), UInt32(gate.width), UInt32(gate.height)]
        constants.start = LensState(pose, size: gate)
        constants.end = LensState(end, size: gate)
        constants.configureSensor(for: pose, size: gate)
    }

    func stitch(into plate: MTLTexture, region: MTLRegion, destination: MTLOrigin) throws -> ViewUniforms {
        let cmd = try command()
        let (source, _, _) = try reconstruct(cmd)
        guard let encoder = cmd.makeBlitCommandEncoder() else { throw ArgentError.resource("Tile") }
        encoder.copy(
            from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: region.origin, sourceSize: region.size,
            to: plate, destinationSlice: 0, destinationLevel: 0, destinationOrigin: destination)
        encoder.endEncoding()
        try complete(cmd, count: 0)
        var result = constants
        result.size.x = UInt32(plate.width)
        result.size.y = UInt32(plate.height)
        result.gate.x = 0
        result.gate.y = 0
        result.detector.x =
            printSettings.channel == .photo && printSettings.development == .bayer
                && min(plate.width, plate.height) >= 3 ? 1 : 0
        return result
    }

    /// Integrates a batch and presents it. Pass zero to display the same exposure.
    /// Use scaled for a fast viewfinder image rendered at a smaller resolution.
    @discardableResult
    public func draw(
        samples: Int, to drawable: CAMetalDrawable, scaled: Bool = false, completion: MTLCommandBufferHandler? = nil
    ) throws -> MTLCommandBuffer {
        guard (0...64).contains(samples) else { throw ArgentError.invalid("表示サンプル数") }
        let cmd = try command()
        if samples > 0 { try sample(cmd, count: samples) }
        try develop(cmd, to: drawable.texture, including: samples, scaled: scaled)
        if let completion { cmd.addCompletedHandler(completion) }
        cmd.present(drawable)
        cmd.commit()
        sampleCount += samples
        last = cmd
        return cmd
    }

    /// Develops an existing exposure to an sRGB render target and waits for completion.
    public func printFrame(to target: MTLTexture, scaled: Bool = false) throws {
        let cmd = try command()
        try develop(cmd, to: target, scaled: scaled)
        try complete(cmd, count: 0)
    }

    /// Returns scene-linear RGB in row-major order, starting from the top.
    public func linearRGB() throws -> [Color] {
        guard sampleCount > 0 else { throw ArgentError.invalid("未露光") }
        last?.waitUntilCompleted()
        if let error = last?.error { throw ArgentError.gpu(error.localizedDescription) }
        let data = rays.contents().assumingMemoryBound(to: Estimate.self)
        return (0..<size.width * size.height).map { i in
            let mean = data[i].mean
            return Color(mean.x, mean.y, mean.z)
        }
    }

    public func snapshot() throws -> CGImage {
        let target = try engine.printBuffer(size: size)
        try printFrame(to: target)
        return try engine.readImage(target)
    }

    public func savePNG(_ url: URL) throws {
        try saveSRGB(snapshot(), to: url)
    }
}

public struct SamplingReport: Sendable {
    public let pilot: Int
    public let minimum: Int
    public let maximum: Int
    public let mean: Double
    public let bins: [Int]
}

extension Sensor {
    /// Uses an independent pilot exposure to allocate a fixed average ray budget.
    /// Parallel 8x8 tiles have known final sample counts before integration starts.
    /// The final mean excludes all pilot paths. Call reset before another exposure.
    @discardableResult
    public func exposeAdaptively(budget: Int, pilot: Int = 32) throws -> SamplingReport {
        guard sampleCount == 0, (4...512).contains(pilot), budget >= pilot + 16, budget <= 250_000 else {
            throw ArgentError.invalid("予備露光と合計サンプル数")
        }
        let seed = constants.path.z
        constants.path.z = seed ^ 0x3ac565a3
        defer { constants.path.z = seed }
        try expose(samples: pilot)
        constants.path.z = seed
        let cols = (size.width + 7) / 8, rows = (size.height + 7) / 8, count = cols * rows
        let samples = rays.contents().assumingMemoryBound(to: Estimate.self)
        var error = Array(repeating: Float.zero, count: count)
        var pixels = Array(repeating: 0, count: count)
        for y in 0..<size.height {
            for x in 0..<size.width {
                let e = samples[y * size.width + x].mean
                let luminance = e.x * 0.212639 + e.y * 0.715169 + e.z * 0.072192
                let term = max(0, e.w) / Float(pilot - 1)
                let tile = (y >> 3) * cols + (x >> 3)
                // A compressed luminance metric avoids assigning the whole budget
                // to the brightest reflections or amplifying deep black outliers.
                let scale = 0.047 + max(0, luminance)
                error[tile] += min(24, term / (scale * scale))
                pixels[tile] += 1
            }
        }
        for i in error.indices { error[i] = sqrt(error[i] / Float(pixels[i])) + 0.041 }
        let available = budget - pilot
        let floor = max(4, available / 5), cap = available * 5
        var lo: Double = 0, hi = Double(cap) * 26
        let target = available * size.width * size.height
        func quota(_ index: Int, _ multiplier: Double) -> Int {
            min(cap, max(floor, Int((Double(error[index]) * multiplier).rounded())))
        }
        for _ in 0..<32 {
            let mid = (lo + hi) / 2
            var total = 0
            for i in error.indices { total += pixels[i] * quota(i, mid) }
            if total > target { hi = mid } else { lo = mid }
        }
        let counts = error.indices.map { UInt32(quota($0, lo)) }
        var bins = Array(repeating: 0, count: 5)
        var total = 0
        var ordered = [SIMD2<UInt32>]()
        for i in counts.indices {
            let n = Int(counts[i])
            bins[min(4, n * 2 / available)] += pixels[i]
            total += pixels[i] * n
            ordered.append([UInt32(i), counts[i]])
        }
        ordered.sort { $0.y > $1.y }
        let list = try engine.upload(ordered, "Active exposure tiles")
        let totals = try engine.upload(counts, "Sample count by tile")
        let maximum = Int(ordered[0].y)
        sampleCount = 0
        constants.schedule.y = UInt32(cols)
        var active = ordered.count
        do {
            while sampleCount < maximum {
                while active > 0 && Int(ordered[active - 1].y) <= sampleCount { active -= 1 }
                let cmd = try command()
                let capPerBatch = active > 70000 ? 2 : (active > 18000 ? 8 : 24)
                let paths = min(maximum - sampleCount, capPerBatch)
                try sample(cmd, count: paths, jobs: list, tiles: active)
                try complete(cmd, count: paths)
            }
        } catch {
            sampleCount = 0
            constants.schedule = .zero
            throw error
        }
        let mean = Double(total) / Double(size.width * size.height)
        tileCounts = totals
        sampleCount = Int(mean.rounded())
        constants.schedule.x = 0
        return SamplingReport(pilot: pilot, minimum: Int(ordered.last!.y), maximum: maximum, mean: mean, bins: bins)
    }
}

extension Sensor {
    /// Median depth from a 5 × 5 first-hit neighborhood in normalized top-left gate coordinates.
    public func focusDistance(at uv: Pair) throws -> Float? {
        guard sampleCount > 0, uv.x.isFinite, uv.y.isFinite, uv.min() >= 0, uv.max() <= 1 else {
            throw ArgentError.invalid("フォーカス位置")
        }
        last?.waitUntilCompleted()
        if let failure = last?.error { throw ArgentError.gpu(failure.localizedDescription) }
        let x = min(size.width - 1, Int(uv.x * Float(size.width)))
        let y = min(size.height - 1, Int(uv.y * Float(size.height)))
        let input = rays.contents().assumingMemoryBound(to: Estimate.self)
        var hits = [Float]()
        for j in max(0, y - 2)...min(size.height - 1, y + 2) {
            for i in max(0, x - 2)...min(size.width - 1, x + 2) {
                let d = Float(input[j * size.width + i].normal.w)
                if d.isFinite && d > 0 && d < 65504 { hits.append(d) }
            }
        }
        guard !hits.isEmpty else { return nil }
        hits.sort()
        if optics != nil { return hits[hits.count / 2] }
        let ax = constants.start
        let p = (uv - 0.5) * 2
        let radial = 1 + ax.u.w * length_squared(p)
        let horizontal = Point(ax.u.x, ax.u.y, ax.u.z)
        let vertical = Point(ax.v.x, ax.v.y, ax.v.z)
        let cosine = 1 / sqrt(1 + length_squared((horizontal * p.x - vertical * p.y) * radial))
        return hits[hits.count / 2] * cosine
    }
}
