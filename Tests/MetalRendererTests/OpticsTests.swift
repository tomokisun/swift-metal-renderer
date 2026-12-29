import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer
import LandscapeScenes

struct OpticsTests {
    @Test func fibersUseTriangleAreaAndSurfaceNormals() throws {
        let source = Mesh.heightField(size: [2, 2], columns: 4, rows: 4) { _, _ in 0 }
        let fibers = try source.fibers(count: 37, length: 0.003, rootWidth: 0.00002)
        try fibers.validateIndices()
        #expect(fibers.indices.count == 37 * 9)
        for i in stride(from: 0, to: fibers.vertices.count, by: 5) {
            #expect(abs(fibers.vertices[i].position.y) < 1e-8)
            #expect(fibers.vertices[i + 4].position.y > 0)
        }
        #expect(try fibers.vertices == source.fibers(count: 37, length: 0.003, rootWidth: 0.00002).vertices)
        #expect(throws: RenderError.invalidMesh) {
            try source.fibers(count: 1, length: 0, rootWidth: 0.003)
        }
    }

    @Test func coloredDiffusionAndVellusGeometryRender() throws {
        let r = try Renderer(quality: .fast)
        let study = try World.skinStudy(using: r.loader)
        r.filmResponse = .cinema
        _ = try r.snapshot(study.scene, camera: study.camera, width: 85, height: 67)
        guard r.supportsPathTracing else { return }
        let pt = try r.makePathTracer(study.scene, camera: study.camera, width: 48, height: 32)
        try pt.refine(samples: 12)
        let pixels = try pt.linearPixels()
        #expect(pixels.allSatisfy { length_squared($0).isFinite && $0.min() >= 0 })
        #expect(pixels.contains { $0.x > 0.2 && $0.x > 1.5 * $0.z })
    }

    @Test func depositedEnergyAndWorldAnchoring() throws {
        let r = try Renderer(quality: .fast)
        let scene = Scene(sun: Sun(azimuth: 90, elevation: 50), ocean: Ocean())
        func flux(x: Float, time: Float) throws -> [SIMD4<Float16>] {
            let pose = Camera(position: [x, 2, 0], target: [x, 0, -4])
            let frame = FrameUniforms(
                scene: scene, camera: pose, time: time, width: 96, height: 64,
                mode: .shaded, quality: .fast)
            let command = try #require(r.queue.makeCommandBuffer())
            let texture = try r.waterLight.texture(frame: frame, renderer: r, command: command)
            #expect(texture.width == 256 && texture.height == 256)
            let buffer = try #require(r.device.makeBuffer(length: 256 * 256 * 8, options: .storageModeShared))
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(
                from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                sourceSize: MTLSize(width: 256, height: 256, depth: 1),
                to: buffer, destinationOffset: 0, destinationBytesPerRow: 2048, destinationBytesPerImage: 256 * 2048
            )
            blit.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            return Array(
                UnsafeBufferPointer(
                    start: buffer.contents().assumingMemoryBound(to: SIMD4<Float16>.self),
                    count: 256 * 256))
        }
        let a = try flux(x: 0, time: 0)
        let b = try flux(x: 0.001, time: 0)
        #expect(a == b)
        let shifted = try flux(x: 0.06, time: 0)
        let later = try flux(x: 0, time: 1)
        var average = SIMD3<Double>.zero
        var movement = 0.0, drift = 0.0
        for i in 0..<a.count {
            average += [Double(a[i].x), Double(a[i].y), Double(a[i].z)]
            movement += abs(Double(a[i].y) - Double(later[i].y))
            if i % 256 >= 24 && i % 256 < 232 {
                drift += abs(Double(a[i].y) - Double(shifted[i - 1].y))
            }
        }
        average /= Double(a.count)
        #expect(average.min() > 0.965 && average.max() < 1.002)
        #expect(movement > 0.01 * Double(a.count))
        #expect(drift < 0.004 * Double(a.count))
    }
}
