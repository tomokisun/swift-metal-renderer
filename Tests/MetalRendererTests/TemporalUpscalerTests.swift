import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer

@Suite(.enabled(if: MTLCreateSystemDefaultDevice().map(TemporalUpscaler.isSupported) ?? false))
struct TemporalUpscalerTests {
    let renderer: Renderer
    let output = SIMD2(360, 240)
    let input = SIMD2(240, 160)
    let sun = Sun(azimuth: 60, elevation: 34, shadowRadius: 9)

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func railings() throws -> [Model] {
        let post = try renderer.makeModel(
            mesh: .box(size: [0.03, 1, 0.03]), material: Material(color: [0.8, 0.8, 0.75]),
            instances: (0..<40).map {
                Instance(position: [Float($0) * 0.21 - 4, 0.5, 0], rotation: simd_quatf(angle: 0.12, axis: [0, 0, 1]))
            })
        let floor = try renderer.makeModel(
            mesh: .heightField(size: [16, 16], columns: 2, rows: 2) { _, _ in 0 },
            material: Material(color: [0.1, 0.2, 0.06]))
        return [floor, post]
    }

    private func camera(_ x: Float = 0) -> Camera {
        Camera(position: [x, 2, 6], target: [x, 0.4, 0], fieldOfView: 40)
    }

    private func canvas(_ size: SIMD2<Int>) throws -> MTLTexture {
        try renderer.device.texture(
            "Canvas", .bgra8Unorm_srgb, size.x, size.y, usage: .renderTarget, storage: .shared)
    }

    private func greens(_ texture: MTLTexture) -> [Float] {
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(
            &bytes, bytesPerRow: texture.width * 4,
            from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return stride(from: 1, to: bytes.count, by: 4).map { Float(bytes[$0]) }
    }

    private func reference(_ scene: Scene, _ camera: Camera) throws -> [Float] {
        let fine = try canvas(output &* 4)
        try renderer.render(scene, camera: camera, time: 0, to: fine).waitUntilCompleted()
        let pixels = greens(fine)
        return (0..<output.x * output.y).map { index in
            let x = index % output.x * 4, y = index / output.x * 4
            var sum: Float = 0
            for row in y..<y + 4 { for column in x..<x + 4 { sum += pixels[row * output.x * 4 + column] } }
            return sum / 16
        }
    }

    private func error(_ a: [Float], _ b: [Float]) -> Float {
        (zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Float(a.count)).squareRoot()
    }

    @Test func aStillSceneSettlesCloserToTheSupersampledPictureThanAFullFrame() throws {
        let scene = Scene(models: try railings(), sun: sun), fine = try reference(scene, camera())
        let whole = try canvas(output), upscaled = try canvas(output)
        try renderer.render(scene, camera: camera(), time: 0, to: whole).waitUntilCompleted()
        let upscaler = try renderer.makeTemporalUpscaler(from: input, to: output)
        for _ in 0..<32 {
            try renderer.render(scene, camera: camera(), time: 0, to: upscaled, through: upscaler)
                .waitUntilCompleted()
        }
        let settled = error(greens(upscaled), fine), single = error(greens(whole), fine)
        #expect(settled < single)
    }

    private func enlarged(_ pixels: [Float]) -> [Float] {
        (0..<output.x * output.y).map { index in
            let place = (SIMD2(Float(index % output.x), Float(index / output.x)) + 0.5)
                * SIMD2<Float>(input) / SIMD2<Float>(output) - 0.5
            let inside = simd_clamp(place, .zero, SIMD2<Float>(input) - 1)
            let corner = SIMD2<Int>(inside.rounded(.down)), next = simd_min(corner &+ 1, input &- 1)
            let share = inside - SIMD2<Float>(corner)
            let rows = [corner.y, next.y].map { y in
                simd_mix(pixels[y * input.x + corner.x], pixels[y * input.x + next.x], share.x)
            }
            return simd_mix(rows[0], rows[1], share.y)
        }
    }

    @Test(arguments: [0, 0.01, 0.1, 0.37]) func aPanStaysCloserToTheSupersampledPictureThanAnEnlargedFrame(
        step: Float
    ) throws {
        let scene = Scene(models: try railings(), sun: sun)
        let small = try canvas(input), upscaled = try canvas(output)
        let upscaler = try renderer.makeTemporalUpscaler(from: input, to: output)
        for frame in 0..<24 {
            try renderer.render(
                scene, camera: camera(step * Float(frame - 23)), time: 0, to: upscaled, through: upscaler
            ).waitUntilCompleted()
        }
        try renderer.render(scene, camera: camera(), time: 0, to: small).waitUntilCompleted()
        let fine = try reference(scene, camera())
        let settled = error(greens(upscaled), fine), stretched = error(enlarged(greens(small)), fine)
        #expect(settled < stretched)
    }

    private func motions(_ upscaler: TemporalUpscaler) throws -> [SIMD2<Float>] {
        let bytes = input.x * input.y * 4
        let buffer = try #require(renderer.device.makeBuffer(length: bytes))
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(
            from: upscaler.motion, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: input.x, height: input.y, depth: 1), to: buffer, destinationOffset: 0,
            destinationBytesPerRow: input.x * 4, destinationBytesPerImage: bytes)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        let halves = UnsafeBufferPointer(
            start: buffer.contents().assumingMemoryBound(to: SIMD2<Float16>.self), count: input.x * input.y)
        return halves.map { SIMD2<Float>($0) }
    }

    private func wall(at place: SIMD3<Float>) throws -> (Model, MTLBuffer) {
        let mesh = Mesh.box(size: [2, 2, 0.1])
        let vertices = try #require(
            renderer.device.makeBuffer(
                bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<Vertex>.stride))
        var model = try renderer.loader.makeDeformableModel(
            vertices: vertices, triangles: renderer.loader.makeTriangles(mesh.indices))
        model.transform.position = place
        return (model, vertices)
    }

    private func place(_ point: SIMD3<Float>, from camera: Camera) -> SIMD2<Float> {
        let clip = camera.viewProjection(aspectRatio: 1.5) * SIMD4(point, 1)
        return (SIMD2(0.5, -0.5) * SIMD2(clip.x, clip.y) / clip.w + 0.5) * SIMD2<Float>(input)
    }

    @Test func aMovingModelPointsBackToWhereItWas() throws {
        let before = SIMD3<Float>(-0.4, 1.1, 0), after = SIMD3<Float>(0.1, 1.3, 0)
        var (model, vertices) = try wall(at: before)
        let upscaler = try renderer.makeTemporalUpscaler(from: input, to: output), canvas = try canvas(output)
        try renderer.render(
            Scene(models: [model], sun: sun), camera: camera(), time: 0, to: canvas, through: upscaler)
        let was = model.transform
        model.transform.position = after
        model.past = .pose(Past.Pose(vertices: vertices, transform: was))
        try renderer.render(
            Scene(models: [model], sun: sun), camera: camera(0.3), time: 0, to: canvas, through: upscaler)
        let face = SIMD3<Float>(0, 0, 0.05), now = place(after + face, from: camera(0.3))
        let motion = try motions(upscaler)[Int(now.y) * input.x + Int(now.x)]
        let expected = place(before + face, from: camera()) - now
        #expect(distance(motion, expected) < 0.05, "\(motion) \(expected)")
        #expect(length(expected) > 5)
    }

    @Test func theGroundAndTheSkyFollowTheCamera() throws {
        let scene = Scene(models: try railings(), sun: sun)
        let upscaler = try renderer.makeTemporalUpscaler(from: input, to: output), canvas = try canvas(output)
        try renderer.render(scene, camera: camera(), time: 0, to: canvas, through: upscaler)
        var turned = camera(0.3)
        turned.target.x += 0.2
        try renderer.render(scene, camera: turned, time: 0, to: canvas, through: upscaler)
        let motion = try motions(upscaler), ground = SIMD3<Float>(0.6, 0, 2.2), now = place(ground, from: turned)
        let expected = place(ground, from: camera()) - now
        #expect(distance(motion[Int(now.y) * input.x + Int(now.x)], expected) < 0.4)
        let far = turned.position + 1e6 * SIMD3<Float>(0, 0.02, -1), sky = place(far, from: turned)
        #expect(distance(motion[Int(sky.y) * input.x + Int(sky.x)], place(far, from: camera()) - sky) < 0.4)
    }

    @Test func theSizesMustMatch() throws {
        #expect(throws: RenderError.invalidResource) {
            try renderer.makeTemporalUpscaler(from: output, to: input)
        }
        let upscaler = try renderer.makeTemporalUpscaler(from: input, to: output), small = try canvas(input)
        #expect(throws: RenderError.invalidResource) {
            try renderer.render(Scene(), camera: camera(), time: 0, to: small, through: upscaler)
        }
    }
}
