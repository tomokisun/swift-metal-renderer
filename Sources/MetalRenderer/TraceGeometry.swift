import Metal
import Foundation
import simd

// Tier 2 argument records are laid out like TraceObject in PathTracing.h. The
// argument buffer does not retain pointed-to resources. Keep them resident for
// the full life of the top-level acceleration structure.
struct TraceObject {
    let vertices, indices: UInt64
    let texture, normalMap, surfaceMap: MTLResourceID
    let translucency: Float
    let normal: simd_float3x3
    let color, params, emission, optics, maps: V4
}

struct TraceDraw: Equatable {
    let draw: DrawUniforms
    let transmission: V4

    init(_ model: Model) {
        draw = DrawUniforms(model)
        transmission = model.material.transmission
    }
}

struct TraceGeometry {
    let topLevel: MTLAccelerationStructure
    let objects: MTLBuffer
    let resources: [MTLResource]
    let instances: MTLInstanceAccelerationStructureDescriptor
    let transforms: MTLBuffer
    let scratch: MTLBuffer?
    let previous: MTLBuffer?

    init(renderer: Renderer, scene: Scene, time: Float, dynamic: Bool = false) throws {
        guard scene.isTraceable else { throw RenderError.invalidTrace }
        let device = renderer.device
        guard let command = renderer.queue.makeCommandBuffer(),
            let encoder = command.makeAccelerationStructureCommandEncoder()
        else {
            throw RenderError.allocation("Acceleration structures")
        }
        command.label = "Build ray-tracing scene"
        encoder.label = "Indexed triangle meshes"
        var resources: [MTLResource] = []
        var structures: [MTLAccelerationStructure] = []
        var lookup = [ObjectIdentifier: UInt32]()
        var descriptors = [MTLAccelerationStructureInstanceDescriptor]()
        var records = [TraceObject]()
        let count = scene.models.reduce(0) { $0 + $1.instanceCount }
        descriptors.reserveCapacity(count)
        records.reserveCapacity(count)
        func build(
            _ descriptor: MTLAccelerationStructureDescriptor,
            encoder: MTLAccelerationStructureCommandEncoder
        ) throws -> MTLAccelerationStructure {
            let sizes = device.accelerationStructureSizes(descriptor: descriptor)
            guard let structure = device.makeAccelerationStructure(size: sizes.accelerationStructureSize),
                let scratch = device.makeBuffer(
                    length: max(256, sizes.buildScratchBufferSize), options: .storageModePrivate)
            else { throw RenderError.allocation("Ray-tracing hierarchy") }
            encoder.build(
                accelerationStructure: structure, descriptor: descriptor,
                scratchBuffer: scratch, scratchBufferOffset: 0)
            return structure
        }

        for model in scene.models {
            guard !model.isSilhouette else { throw RenderError.invalidTrace }
            let key = ObjectIdentifier(model.vertices)
            let meshIndex: UInt32
            if let existing = lookup[key] {
                meshIndex = existing
            } else {
                let triangles = MTLAccelerationStructureTriangleGeometryDescriptor()
                triangles.vertexBuffer = model.vertices
                triangles.vertexStride = MemoryLayout<Vertex>.stride
                triangles.vertexFormat = .float3
                triangles.indexBuffer = model.indices
                triangles.indexType = .uint32
                triangles.triangleCount = model.indexCount / 3
                triangles.opaque = true
                let primitive = MTLPrimitiveAccelerationStructureDescriptor()
                primitive.geometryDescriptors = [triangles]
                let structure = try build(primitive, encoder: encoder)
                structure.label = "Mesh \(structures.count)"
                meshIndex = UInt32(structures.count)
                lookup[key] = meshIndex
                structures.append(structure)
                resources += [model.vertices, model.indices, structure]
            }

            let paint = model.material.texture ?? renderer.noise.map
            let normalMap = model.material.normalMap ?? renderer.noise.map
            let surfaceMap = model.material.surfaceMap ?? renderer.noise.map
            resources += [paint, normalMap, surfaceMap]
            let material = DrawUniforms(model)
            let parent = model.transform.linear
            let instances = model.instances.contents().assumingMemoryBound(to: Instance.self)
            for i in 0..<model.instanceCount {
                let child = instances[i]
                let p = model.transform.position + parent * child.position
                var linear = parent * child.linear
                if model.material.surface == .grass {
                    let phase = p.x * 0.58 + p.z * 0.37 - time * 2.1
                    let gust = sin(phase) + 0.4 * sin(-1.7 * p.x + 2.6 * p.z + time * 3.5)
                    linear[1] += V3(1, 0, 0.46) * ((0.045 + 0.037 * gust) * child.scale.y)
                }
                var descriptor = MTLAccelerationStructureInstanceDescriptor()
                descriptor.transformationMatrix = MTLPackedFloat4x3(
                    columns: (packed(linear[0]), packed(linear[1]), packed(linear[2]), packed(p)))
                descriptor.options = [.disableTriangleCulling, .opaque]
                descriptor.mask = (model.isVisible ? 1 : 0) | (model.castsShadow ? 2 : 0)
                descriptor.accelerationStructureIndex = meshIndex
                descriptors.append(descriptor)
                let tint = child.tint * model.transform.tint
                records.append(
                    TraceObject(
                        vertices: model.vertices.gpuAddress, indices: model.indices.gpuAddress,
                        texture: paint.gpuResourceID, normalMap: normalMap.gpuResourceID,
                        surfaceMap: surfaceMap.gpuResourceID,
                        translucency: model.material.translucency,
                        normal: linear.inverse.transpose,
                        color: material.color * V4(tint, 1), params: material.params,
                        emission: V4(model.material.emission, model.material.refractionIndex ?? 0),
                        optics: V4(model.material.transmittedTint, model.material.specular), maps: material.maps))
            }
        }
        encoder.endEncoding()
        let instances = MTLInstanceAccelerationStructureDescriptor()
        instances.instancedAccelerationStructures = structures
        instances.instanceCount = descriptors.count
        // Metal supports empty hierarchies. Keep a nonempty backing allocation for
        // the descriptor and shader argument bindings, with zero visible instances.
        if descriptors.isEmpty { descriptors.append(MTLAccelerationStructureInstanceDescriptor()) }
        transforms = try device.buffer(of: descriptors, label: "Instance transforms")
        instances.instanceDescriptorBuffer = transforms
        self.instances = instances
        if dynamic {
            instances.usage = [.refit]
            let size = device.accelerationStructureSizes(descriptor: instances).refitScratchBufferSize
            guard let temporary = device.makeBuffer(length: max(256, size), options: .storageModePrivate),
                let prior = device.makeBuffer(length: transforms.length, options: .storageModePrivate)
            else {
                throw RenderError.allocation("Refit buffers")
            }
            scratch = temporary
            previous = prior
        } else {
            scratch = nil
            previous = nil
        }
        guard let top = command.makeAccelerationStructureCommandEncoder() else {
            throw RenderError.allocation("Instance encoder")
        }
        top.label = "World instances"
        topLevel = try build(instances, encoder: top)
        topLevel.label = "Scene"
        top.endEncoding()
        if records.isEmpty {
            guard
                let empty = device.makeBuffer(length: MemoryLayout<TraceObject>.stride, options: .storageModeShared)
            else { throw RenderError.allocation("Empty ray table") }
            objects = empty
        } else {
            objects = try device.buffer(of: records, label: "Ray material records")
        }
        self.resources = resources
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
    }
}

extension Model {
    fileprivate var isTraceable: Bool {
        !isDeformable && vertexColors == nil && material.alphaCutoff == nil && visibleBeyond == nil
    }
}

extension Scene {
    fileprivate var isTraceable: Bool {
        plate == nil && skylightField == nil && sun.shadowBlur == nil && sun.stillShadows.isEmpty
            && models.allSatisfy(\.isTraceable)
    }
}

private func packed(_ p: V3) -> MTLPackedFloat3 {
    MTLPackedFloat3Make(p.x, p.y, p.z)
}

extension Instance {
    fileprivate var linear: simd_float3x3 {
        simd_float3x3(rotation) * simd_float3x3(diagonal: scale)
    }
}

extension PathTracer {
    func validateAnimation(_ scene: Scene) throws {
        try renderer.validate(scene)
        guard scene.environmentMap?.image === self.scene.environmentMap?.image,
            scene.models.count == self.scene.models.count,
            scene.lights.count == self.scene.lights.count,
            scene.areaLights.count == self.scene.areaLights.count,
            scene.isTraceable
        else { throw RenderError.invalidTrace }
        for (a, b) in zip(scene.models, self.scene.models) {
            guard a.vertices === b.vertices, a.instances === b.instances, a.castsShadow == b.castsShadow,
                a.isVisible == b.isVisible,
                a.material.refractionIndex == b.material.refractionIndex,
                a.material.texture === b.material.texture,
                a.material.normalMap === b.material.normalMap,
                a.material.surfaceMap === b.material.surfaceMap
            else { throw RenderError.invalidTrace }
        }
    }

    func updateTransforms(_ command: MTLCommandBuffer, scene: Scene) throws {
        guard !scene.models.isEmpty else { return }
        guard let scratch = geometry.scratch, let previous = geometry.previous,
            let update = command.makeComputeCommandEncoder()
        else { throw RenderError.allocation("Refit input") }
        update.label = "World and motion transforms"
        let state = pipelines.update
        update.setComputePipelineState(state)
        update.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
        update.setBuffer(geometry.transforms, offset: 0, index: 3)
        update.setBuffer(previous, offset: 0, index: 4)
        update.setBuffer(geometry.objects, offset: 0, index: 5)
        var offset = 0
        for model in scene.models {
            var params = TraceDraw(model)
            var range = SIMD2<UInt32>(UInt32(offset), UInt32(model.instanceCount))
            update.setBytes(&params, length: MemoryLayout<TraceDraw>.stride, index: 1)
            update.setBuffer(model.instances, offset: 0, index: 2)
            update.setBytes(&range, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 6)
            update.dispatchThreads(
                MTLSize(width: model.instanceCount, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: state.threadExecutionWidth, height: 1, depth: 1))
            offset += model.instanceCount
        }
        update.endEncoding()
        guard let refit = command.makeAccelerationStructureCommandEncoder() else {
            throw RenderError.allocation("Refit")
        }
        refit.label = "Update world hierarchy"
        refit.refit(
            sourceAccelerationStructure: geometry.topLevel, descriptor: geometry.instances,
            destinationAccelerationStructure: nil, scratchBuffer: scratch, scratchBufferOffset: 0)
        refit.endEncoding()
    }
}
