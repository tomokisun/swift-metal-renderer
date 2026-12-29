import Foundation
import Metal
import simd

// Package access lets the offline Swift executable train on the exact same
// density and optical probes as the renderer without exposing training API.
package struct CloudRecord {
    package var input: SIMD16<Float>
    package var position, direction, target: SIMD4<Float>
}

extension Renderer {
    private func cloudPipeline(_ name: String) throws -> MTLComputePipelineState {
        guard let function = pipelines.library.makeFunction(name: name) else { throw RenderError.shader(name) }
        return try device.makeComputePipelineState(function: function)
    }

    package func sampleScattering(layer: CloudLayer, sun: Sun, points: Int, paths: Int, seed: UInt32) throws
        -> [CloudRecord]
    {
        precondition(points > 0 && paths > 1 && MemoryLayout<CloudRecord>.stride == 112)
        let scene = Scene(sun: sun, clouds: layer)
        let camera = Camera(position: .zero, target: [0, 0, -1])
        var frame = FrameUniforms(
            scene: scene, camera: camera, time: 0, width: 1, height: 1, mode: .shaded, quality: quality)
        let positions = try cloudPipeline("sampleCloudPoints")
        let transport = try cloudPipeline("traceCloudTransport")
        guard
            let buffer = device.makeBuffer(
                length: points * MemoryLayout<CloudRecord>.stride, options: .storageModeShared),
            let command = queue.makeCommandBuffer()
        else { throw RenderError.allocation("Training set") }
        let (shape, probes) = try cloudField.textures(for: layer, frame: frame, renderer: self, in: command)
        var params = SIMD2<UInt32>(seed, UInt32(paths))
        for (i, state) in [positions, transport].enumerated() {
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw RenderError.allocation("Transport")
            }
            encoder.label = i == 0 ? "Sample cloud surfaces" : "Multiple scattering walks"
            encoder.setComputePipelineState(state)
            encoder.setBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            encoder.setBytes(&params, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            encoder.setBuffer(buffer, offset: 0, index: 2)
            encoder.setTexture(shape, index: 0)
            encoder.setTexture(noise.volume, index: 1)
            encoder.setTexture(probes, index: 2)
            let threads = MTLSize(width: state.threadExecutionWidth, height: 1, depth: 1)
            let grid = MTLSize(width: points, height: 1, depth: 1)
            if i == 0 {
                encoder.dispatchThreads(grid, threadsPerThreadgroup: threads)
            } else {
                encoder.dispatchThreadgroups(grid, threadsPerThreadgroup: threads)
            }
            encoder.endEncoding()
        }
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
        let ptr = buffer.contents().assumingMemoryBound(to: CloudRecord.self)
        return Array(UnsafeBufferPointer(start: ptr, count: points))
    }

    package func evaluateScattering(_ inputs: [SIMD16<Float>], weights: [Float16]? = nil) throws -> [SIMD2<Float>] {
        let state = try cloudPipeline("evaluateCloudModel")
        let data = try device.buffer(of: inputs, label: "Cloud features")
        let model = try weights.map { try device.buffer(of: $0, label: "Trained network") } ?? cloudField.network
        guard model.length == 580 * 2, let command = queue.makeCommandBuffer(),
            let output = device.makeBuffer(length: inputs.count * 8, options: .storageModeShared),
            let encoder = command.makeComputeCommandEncoder()
        else { throw RenderError.allocation("Cloud evaluation") }
        encoder.setComputePipelineState(state)
        encoder.setBuffer(data, offset: 0, index: 0)
        encoder.setBuffer(model, offset: 0, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(
            MTLSize(width: inputs.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: state.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw RenderError.execution(error.localizedDescription) }
        let pointer = output.contents().assumingMemoryBound(to: SIMD2<Float>.self)
        return Array(UnsafeBufferPointer(start: pointer, count: inputs.count))
    }
}
