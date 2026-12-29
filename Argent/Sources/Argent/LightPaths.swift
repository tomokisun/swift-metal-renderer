import Foundation
import Metal
import simd

/// A patch of a diffuse plane on which to estimate illumination from one panel
/// after at least one glass interface. The two half-axes cross towards the light.
/// Use the same material on a larger plane to leave room for the filter's border.
public struct CausticPlane: Sendable {
    public var surface: SurfaceID
    public var center: Point
    public var horizontal: Point
    public var vertical: Point
    public var size: RenderSize
    public var panel: Int
    public var photons: Int
    public var seed: UInt32
    /// Also record a lower-resolution apron for indirect paths that leave
    /// the patch. Visible first hits keep the specified map footprint.
    public var extendIndirect: Bool

    public init(
        surface: SurfaceID, center: Point, horizontal: Point, vertical: Point,
        size: RenderSize = RenderSize(1024, 1024), panel: Int = 0,
        photons: Int = 1 << 25, seed: UInt32 = 151, extendIndirect: Bool = true
    ) {
        self.surface = surface
        self.center = center
        self.horizontal = horizontal
        self.vertical = vertical
        self.size = size
        self.panel = panel
        self.photons = photons
        self.seed = seed
        self.extendIndirect = extendIndirect
    }

    func validate(in scene: Stage) throws {
        try size.validate()
        let area = length(cross(horizontal, vertical))
        guard size.width >= 4, size.height >= 4, size.width <= 8192, size.height <= 8192,
            scene.substances.indices.contains(Int(surface.value)), scene.panels.indices.contains(panel),
            (1...Int(UInt32.max)).contains(photons), area > 0.0001, area.isFinite,
            length_squared(center).isFinite, length_squared(horizontal).isFinite,
            length_squared(vertical).isFinite, abs(dot(normalize(horizontal), normalize(vertical))) < 0.0001
        else { throw ArgentError.invalid("集光面の位置、寸法、光源または追跡本数") }
        // Only Lambert's BRDF can be recovered from direction-integrated irradiance.
        let m = scene.substances[Int(surface.value)]
        let matte: Set<Finish> = [.plain, .paper, .terrazzo, .slate, .walnut, .board, .fabric]
        guard matte.contains(m.finish), m.specular == 0, m.metal == 0, m.transmission == 0,
            m.subsurface == 0, m.relief == 0
        else { throw ArgentError.invalid("集光面には凹凸のない完全拡散材を使ってください。") }
        let normal = normalize(cross(horizontal, vertical))
        var hasReceiver = false, hasGlass = false
        for vertex in scene.vertices {
            if vertex.surface == surface.value {
                guard abs(dot(vertex.position - center, normal)) < 0.001,
                    dot(normalize(vertex.normal), normal) > 0.99999
                else { throw ArgentError.invalid("集光面の平面と頂点法線") }
                hasReceiver = true
            } else if scene.substances[Int(vertex.surface)].finish == .glass {
                hasGlass = true
            }
        }
        guard hasGlass, hasReceiver else { throw ArgentError.invalid("集光に必要なガラスまたは拡散面") }
    }
}

struct LightUniforms {
    var center = Quad.zero
    var u = Quad.zero
    var v = Quad.zero
    var ball = Quad.zero
    var view = SIMD4<UInt32>.zero
    var sample = SIMD4<UInt32>.zero

    init(stage: Stage) throws {
        guard let a = stage.caustics else { return }
        // One bounding sphere covers every possible first specular hit. The cone
        // is recomputed for each sampled source position on the GPU.
        var lo = Point(repeating: Float.infinity), hi = -lo
        for vertex in stage.vertices where stage.substances[Int(vertex.surface)].finish == .glass {
            lo = min(lo, vertex.position)
            hi = max(hi, vertex.position)
        }
        let c = 0.5 * (lo + hi)
        var r: Float = 0
        for vertex in stage.vertices where stage.substances[Int(vertex.surface)].finish == .glass {
            r = max(r, length_squared(vertex.position - c))
        }
        guard r > 0, r.isFinite else { throw ArgentError.invalid("集光用の境界球") }
        let area = 4 * length(cross(a.horizontal, a.vertical))
        let invPixel = Float(a.size.width * a.size.height) / area
        center = Quad(a.center, invPixel / Float(a.photons))
        u = Quad(a.horizontal / length_squared(a.horizontal), Float(a.size.width) * 0.5)
        v = Quad(a.vertical / length_squared(a.vertical), Float(a.size.height) * 0.5)
        ball = Quad(c, 1.0001 * r)
        view = [UInt32(a.size.width + 4), UInt32(a.size.height + 4), a.surface.value, UInt32(a.panel)]
        sample = [0, a.seed, UInt32(stage.panels.count), a.extendIndirect ? view.x * view.y : 0]
    }
}

/// Compile only on request. Existing programs and viewfinder kernels do not
/// allocate or access the map. The final immutable field is shared by all views.
struct LightPaths {
    let thin, compound: MTLComputePipelineState
    private let uniforms: LightUniforms
    private let field: MTLBuffer
    let seconds: Double
    var byteCount: Int { uniforms.view.x == 0 ? 0 : field.length }

    init(model: Model, stage: Stage, spectral: Bool) throws {
        let engine = model.engine
        let device = engine.device
        try Task.checkCancellation()
        let library = try Engine.runtimeLibrary(
            on: device, splitGlass: engine.splitGlass, lightPaths: true, spectral: spectral)
        thin = try Engine.tracer(library)
        compound = try Engine.tracer(library, objective: true)
        var params = try LightUniforms(stage: stage)
        uniforms = params
        let cols = Int(params.view.x), rows = Int(params.view.y)
        let extra = params.sample.w == 0 ? 0 : ((cols - 3) / 2 + 4) * ((rows - 3) / 2 + 4)
        let bytes = max(16, (cols * rows + extra) * MemoryLayout<Quad>.stride)
        guard bytes <= device.maxBufferLength,
            let buffer = device.makeBuffer(length: bytes, options: .storageModePrivate)
        else { throw ArgentError.resource("Caustic irradiance") }
        field = buffer
        buffer.label = "Caustic irradiance"
        guard let plane = stage.caustics else {
            seconds = 0
            return
        }
        guard let fn = library.makeFunction(name: "emitPhotons") else {
            throw ArgentError.resource("emitPhotons")
        }
        let pipeline = try device.makeComputePipelineState(function: fn)
        let lamps = try engine.upload(stage.panels.map { GPUEmitter($0) }, "Emitters for light tracing")
        var total: Double = 0
        // Short batches bound individual submissions, including heavily faceted
        // glass with many internal reflections. Every photon has a global index.
        let batch = 1 << 21
        for first in stride(from: 0, to: plane.photons, by: batch) {
            try Task.checkCancellation()
            guard let cmd = engine.queue.makeCommandBuffer() else {
                throw ArgentError.resource("Light transport")
            }
            if first == 0 {
                guard let clear = cmd.makeBlitCommandEncoder() else { throw ArgentError.resource("Caustic reset") }
                clear.fill(buffer: buffer, range: 0..<bytes, value: 0)
                clear.endEncoding()
            }
            guard let e = cmd.makeComputeCommandEncoder() else { throw ArgentError.resource("Photons") }
            params.sample.x = UInt32(first)
            e.setComputePipelineState(pipeline)
            e.setBytes(&params, length: MemoryLayout<LightUniforms>.stride, index: 0)
            e.setBuffer(buffer, offset: 0, index: 1)
            e.setAccelerationStructure(model.bvh, bufferIndex: 2)
            e.setBuffer(model.vertices, offset: 0, index: 3)
            e.setBuffer(model.indices, offset: 0, index: 4)
            e.setBuffer(model.materials, offset: 0, index: 5)
            e.setBuffer(lamps, offset: 0, index: 6)
            let threads = min(pipeline.maxTotalThreadsPerThreadgroup, pipeline.threadExecutionWidth * 4)
            e.dispatchThreads(
                MTLSize(width: min(plane.photons - first, batch), height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
            e.endEncoding()
            cmd.commit()
            cmd.waitUntilCompleted()
            if let failure = cmd.error { throw ArgentError.gpu(failure.localizedDescription) }
            total += max(0, cmd.gpuEndTime - cmd.gpuStartTime)
        }
        seconds = total
    }

    func bind(_ encoder: MTLComputeCommandEncoder) {
        var data = uniforms
        encoder.setBytes(&data, length: MemoryLayout<LightUniforms>.stride, index: 9)
        encoder.setBuffer(field, offset: 0, index: 10)
    }
}
