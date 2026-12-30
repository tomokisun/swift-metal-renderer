import Foundation
import Metal
import Testing
import simd
import MetalRenderer

struct DeformableModelTests {
    let renderer: Renderer
    let camera = Camera(position: [0, 5, 6], target: [0, 0.4, 0])
    let floor: Model

    init() throws {
        renderer = try Renderer(quality: .fast)
        floor = try renderer.makeModel(
            mesh: .heightField(size: [14, 14], columns: 2, rows: 2) { _, _ in 0 },
            material: Material(color: [0.3, 0.32, 0.35]))
    }

    private func pixels(_ models: [Model]) throws -> Data {
        let sun = Sun(azimuth: 60, elevation: 34, shadowRadius: 7)
        let image = try renderer.snapshot(Scene(models: models, sun: sun), camera: camera, width: 200, height: 120)
        return try #require(image.dataProvider?.data) as Data
    }

    private func raisedBox(by height: Float) -> Mesh {
        var mesh = Mesh.box()
        for i in mesh.vertices.indices { mesh.vertices[i].position.y += height }
        return mesh
    }

    private func buffer(_ vertices: [Vertex]) throws -> MTLBuffer {
        let length = vertices.count * MemoryLayout<Vertex>.stride
        return try #require(renderer.device.makeBuffer(bytes: vertices, length: length))
    }

    @Test func drawsTheSamePixelsAsAnUploadedMesh() throws {
        let mesh = raisedBox(by: 0.5)
        let material = Material(color: [0.8, 0.2, 0.1])
        let uploaded = try renderer.makeModel(mesh: mesh, material: material)
        let deformable = try renderer.loader.makeDeformableModel(
            vertices: buffer(mesh.vertices), triangles: renderer.loader.makeTriangles(mesh.indices),
            material: material)
        #expect(try pixels([floor, uploaded]) == pixels([floor, deformable]))
        #expect(deformable.triangleCount == uploaded.triangleCount)
    }

    @Test func vertexUpdatesCommittedToTheCommandQueueReachTheNextFrameAndItsShadow() throws {
        let start = raisedBox(by: 0.5), end = raisedBox(by: 1.5)
        let vertices = try buffer(start.vertices), update = try buffer(end.vertices)
        var model = try renderer.loader.makeDeformableModel(
            vertices: vertices, triangles: renderer.loader.makeTriangles(start.indices))
        let before = try pixels([floor, model])

        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(from: update, sourceOffset: 0, to: vertices, destinationOffset: 0, size: vertices.length)
        blit.endEncoding()
        command.commit()
        model.revision += 1

        let after = try pixels([floor, model])
        #expect(after != before)
        #expect(try after == pixels([floor, renderer.makeModel(mesh: end)]))
    }

    @Test func leadingTrianglesDrawPartOfABatch() throws {
        let renderer = try Renderer(quality: .fast), camera = Camera(position: [0, 0, 4], target: .zero)
        let mesh = Mesh.box(), vertices = try buffer(mesh.vertices)
        func frame(_ triangles: Triangles) throws -> Data {
            let model = try renderer.loader.makeDeformableModel(vertices: vertices, triangles: triangles)
            let image = try renderer.snapshot(Scene(models: [model]), camera: camera, width: 120, height: 80)
            return try #require(image.dataProvider?.data) as Data
        }
        let whole = try renderer.loader.makeTriangles(mesh.indices)
        let part = try renderer.loader.makeTriangles(Array(mesh.indices.prefix(18)))
        #expect(try frame(whole.first(6)) == frame(part))
        #expect(try frame(whole.first(mesh.indices.count / 3)) == frame(whole))
    }

    @Test func rejectsVerticesThatDoNotCoverTheTriangles() throws {
        let mesh = Mesh.box()
        let triangles = try renderer.loader.makeTriangles(mesh.indices)
        #expect(throws: RenderError.invalidResource) {
            try renderer.loader.makeDeformableModel(
                vertices: buffer(Array(mesh.vertices.dropLast())), triangles: triangles)
        }
        #expect(throws: RenderError.invalidMesh) { try renderer.loader.makeTriangles([]) }
        #expect(throws: RenderError.invalidMesh) { try renderer.loader.makeTriangles([0, 1]) }
    }

    @Test func rayTracersRejectDeformableModels() throws {
        guard renderer.supportsPathTracing else { return }
        let mesh = Mesh.box()
        let model = try renderer.loader.makeDeformableModel(
            vertices: buffer(mesh.vertices), triangles: renderer.loader.makeTriangles(mesh.indices))
        let scene = Scene(models: [model])
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(scene, camera: camera, width: 64, height: 64)
        }
        guard renderer.supportsLiveTracing else { return }
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makeLiveTracer(scene, camera: camera, width: 128, height: 128)
        }
    }
}
