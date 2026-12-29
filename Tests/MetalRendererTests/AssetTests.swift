import Foundation
import Testing
import simd
import Metal
@testable import MetalRenderer

struct AssetTests {
    @Test func importsOBJAndFramesIt() throws {
        let renderer = try Renderer(quality: .fast)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".obj")
        defer { try? FileManager.default.removeItem(at: url) }
        let wavefront = """
            o wedge
            v 0 1 0
            v 1 0 1
            v 1 0 -1
            v -1 0 -1
            v -1 0 1
            f 1 2 3
            f 1 3 4
            f 1 4 5
            f 1 5 2
            f 5 4 3 2
            """
        try wavefront.write(to: url, atomically: true, encoding: .utf8)
        let model = try renderer.loader.loadAsset(at: url)
        #expect(model.models.reduce(0) { $0 + $1.triangleCount } == 6)
        #expect(model.minimum == SIMD3<Float>(-1, 0, -1))
        #expect(model.maximum == SIMD3<Float>(1, 1, 1))
        let scene = Scene(models: model.models)
        for aspect: Float in [0.43, 1.78] {
            let camera = model.camera(aspectRatio: aspect)
            let vp = camera.viewProjection(aspectRatio: aspect)
            for x: Float in [-1, 1] {
                for y: Float in [0, 1] {
                    for z: Float in [-1, 1] {
                        let c = vp * SIMD4<Float>(x, y, z, 1)
                        #expect(max(abs(c.x), abs(c.y)) < c.w)
                    }
                }
            }
            let frame = try renderer.snapshot(scene, camera: camera, width: Int(100 * aspect), height: 100)
            #expect(frame.height == 100)
        }
    }

    @Test func tangentsFollowUAndVAndFlipOnMirrors() throws {
        for sign: Float in [1, -1] {
            var mesh = Mesh(
                vertices: [
                    Vertex([0, 0, 0], normal: [0, 0, 1], uv: [0, 0]),
                    Vertex([1, 0, 0], normal: [0, 0, 1], uv: [sign, 0]),
                    Vertex([0, 1, 0], normal: [0, 0, 1], uv: [0, 1]),
                ], indices: [0, 1, 2])
            try mesh.recalculateTangents()
            let expected = SIMD4<Float>(sign, 0, 0, sign)
            #expect(mesh.vertices.allSatisfy { SIMD4<Float>($0.tangent) == expected })
        }
    }

    @Test func colorAndNormalTexturesAffectBothPipelines() throws {
        let renderer = try Renderer(quality: .fast)
        func texture(_ rgba: SIMD4<UInt8>) throws -> MTLTexture {
            let tex = try renderer.device.texture(
                "Constant", .rgba8Unorm, 1, 1, usage: .shaderRead, storage: .shared)
            var color = rgba
            tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &color, bytesPerRow: 4)
            return tex
        }
        let paint = try texture([246, 5, 7, 255])
        let tangent = try texture([210, 128, 225, 255])
        let surface = try texture([255, 245, 0, 255])
        let m = Material(texture: paint, normalMap: tangent, surfaceMap: surface)
        let block = try renderer.makeModel(mesh: .box(size: [4, 4, 0.2]), material: m)
        var scene = Scene(models: [block], sun: Sun(intensity: 0))
        scene.environment = [0.6, 0.6, 0.6]
        let camera = Camera(position: [0, 0, 2], target: .zero)
        renderer.mode = .normals
        let frame = try renderer.snapshot(scene, camera: camera, width: 32, height: 16)
        let buffer = try #require(frame.dataProvider?.data)
        let bytes = buffer as Data
        let redIndex: Int = 4 * (8 * 32 + 16) + 2
        let x: UInt8 = bytes[redIndex]
        #expect(x > 210)
        if renderer.supportsPathTracing {
            let pt = try renderer.makePathTracer(scene, camera: camera, width: 32, height: 16)
            try pt.refine(samples: 16)
            let pixel = try pt.linearPixels()[8 * 32 + 16]
            #expect(pixel.x > 0.15 && pixel.x > 3 * pixel.y)
        }
    }

    @Test func noiseFreePlaneSurvivesErosionAndPrimitivesHaveValidBounds() throws {
        let flat = Mesh.heightField(size: [12, 8], columns: 12, rows: 8, erosion: TerrainErosion()) { _, _ in 2 }
        #expect(flat.vertices.allSatisfy { $0.position.y == 2 && $0.normal == [0, 1, 0] })
        for mesh in [Mesh.torus(radius: 1, tubeRadius: 0.2), Mesh.roundedBox(size: [1, 2, 3], radius: 0.08)] {
            try mesh.validateIndices()
            #expect(mesh.vertices.allSatisfy { abs(length_squared($0.normal) - 1) < 0.0001 })
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])]
                let b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                #expect(dot(cross(b.position - a.position, c.position - a.position), a.normal) > 0)
            }
        }
    }
}
