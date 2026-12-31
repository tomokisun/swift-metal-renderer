import Foundation
import Metal
import Testing
import simd

@testable import MetalRenderer

struct SilhouetteTests {
    private let renderer: Renderer
    private let floor: Model
    private let mesh: Mesh
    private let overhead = Camera(position: [0, 8, 0.01], target: .zero, fieldOfView: 60)

    init() throws {
        renderer = try Renderer(quality: .fast)
        floor = try renderer.makeModel(mesh: .heightField(size: [14, 14], columns: 2, rows: 2) { _, _ in 0 })
        var raised = Mesh.box()
        for i in raised.vertices.indices { raised.vertices[i].position.y += 1.5 }
        mesh = raised
    }

    private func pixels(_ models: [Model]) throws -> Data {
        let sun = Sun(azimuth: 60, elevation: 34, shadowRadius: 7)
        let image = try renderer.snapshot(
            Scene(models: models, sun: sun), camera: overhead, width: 160, height: 160)
        return try #require(image.dataProvider?.data) as Data
    }

    private func buffer<Point>(_ points: [Point]) throws -> MTLBuffer {
        try renderer.device.buffer(of: points, label: "Points")
    }

    private func silhouette(_ material: Material = Material()) throws -> Model {
        let points = mesh.vertices.map {
            SilhouettePoint(
                $0.position, uv: SIMD2(UInt16(($0.uv.x * 65535).rounded()), UInt16(($0.uv.y * 65535).rounded())))
        }
        return try renderer.loader.makeSilhouette(
            points: buffer(points), triangles: renderer.loader.makeTriangles(mesh.indices), material: material)
    }

    private func unseen(_ material: Material = Material()) throws -> Model {
        var model = try renderer.loader.makeDeformableModel(
            vertices: buffer(mesh.vertices), triangles: renderer.loader.makeTriangles(mesh.indices),
            material: material)
        model.isVisible = false
        return model
    }

    private func halfClearPaint() throws -> Material {
        let layout = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: 64, height: 64, mipmapped: false)
        let texture = try #require(renderer.device.makeTexture(descriptor: layout))
        let texels = (0..<64 * 64).map { SIMD4<UInt8>(200, 200, 200, $0 % 64 < 32 ? 255 : 0) }
        texture.replace(
            region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: texels, bytesPerRow: 256)
        var material = Material(texture: texture)
        material.alphaCutoff = 0.5
        return material
    }

    @Test func aPointTakesSixteenBytes() {
        #expect(MemoryLayout<SilhouettePoint>.stride == 16)
    }

    @Test func castsTheShadowOfTheWholeMesh() throws {
        #expect(try pixels([floor, silhouette()]) == pixels([floor, unseen()]))
        #expect(try pixels([floor, silhouette()]) != pixels([floor]))
    }

    @Test func castsTheShadowOfWhatItsPaintLeavesOpaque() throws {
        let paint = try halfClearPaint()
        #expect(try pixels([floor, silhouette(paint)]) == pixels([floor, unseen(paint)]))
        #expect(try pixels([floor, silhouette(paint)]) != pixels([floor, silhouette()]))
    }

    @Test func cannotBeSeen() throws {
        var model = try silhouette()
        #expect(!model.isVisible)
        model.isVisible = true
        #expect(throws: RenderError.invalidResource) { try pixels([floor, model]) }
    }

    @Test func rejectsPointsThatDoNotCoverTheTriangles() throws {
        let points = mesh.vertices.dropLast().map { SilhouettePoint($0.position) }
        #expect(throws: RenderError.invalidResource) {
            try renderer.loader.makeSilhouette(
                points: buffer(points), triangles: renderer.loader.makeTriangles(mesh.indices))
        }
    }

    @Test func rayTracersRejectSilhouettes() throws {
        guard renderer.supportsPathTracing else { return }
        let scene = try Scene(models: [silhouette()])
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(scene, camera: overhead, width: 64, height: 64)
        }
    }
}
