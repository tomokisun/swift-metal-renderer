import Foundation
import Metal
import Testing
import MetalRenderer
import LandscapeScenes

struct StateTests {
    @Test func cachedShadowsFollowGeometryAndLighting() throws {
        let renderer = try Renderer(quality: .fast)
        renderer.mode = .shadows
        var scene = Scene(sun: Sun(azimuth: 60, elevation: 34, shadowRadius: 6))
        let ground = Mesh.heightField(size: [12, 12], columns: 2, rows: 2) { _, _ in 0 }
        let floor = try renderer.makeModel(mesh: ground)
        var block = try renderer.makeModel(mesh: .box())
        block.transform.position = [0, 0.5, 0]
        scene.models = [floor, block]
        let camera = Camera(position: [0, 6, 4], target: .zero)
        func frame(_ scene: Scene) throws -> Data {
            let image = try renderer.snapshot(scene, camera: camera, width: 200, height: 100)
            return try #require(image.dataProvider?.data) as Data
        }
        let initial = try frame(scene)
        scene.models[1].transform.position.x += 2
        let moved = try frame(scene)
        #expect(initial.elementsEqual(moved) == false)
        scene.models[1] = block
        scene.sun.azimuth = 301
        let rotated = try frame(scene)
        #expect(initial.elementsEqual(rotated) == false)
        scene.sun.azimuth = 60
        let restored = try frame(scene)
        #expect(initial.elementsEqual(restored))
        scene.models[1].castsShadow = false
        let off = try frame(scene)
        #expect(initial.elementsEqual(off) == false)
    }

    @Test func aHiddenModelLeavesOnlyItsShadow() throws {
        let renderer = try Renderer(quality: .fast), camera = Camera(position: [0, 6, 4], target: .zero)
        let floor = try renderer.makeModel(
            mesh: .heightField(size: [12, 12], columns: 2, rows: 2) { _, _ in 0 })
        var block = try renderer.makeModel(mesh: .box())
        block.transform.position = [0, 0.5, 0]
        func frame(_ models: [Model], as mode: RenderMode) throws -> Data {
            renderer.mode = mode
            let scene = Scene(models: models, sun: Sun(azimuth: 60, elevation: 34, shadowRadius: 6))
            let image = try renderer.snapshot(scene, camera: camera, width: 200, height: 100)
            return try #require(image.dataProvider?.data) as Data
        }
        var hidden = block
        hidden.isVisible = false
        #expect(try frame([floor, hidden], as: .normals) == frame([floor], as: .normals))
        #expect(try frame([floor, block], as: .normals) != frame([floor], as: .normals))
        #expect(try frame([floor, hidden], as: .shadows) != frame([floor], as: .shadows))
        hidden.castsShadow = false
        #expect(try frame([floor, hidden], as: .shaded) == frame([floor], as: .shaded))
    }

    @Test func replayRestoresExactRigidBodyPose() throws {
        let r = try Renderer(quality: .fast)
        var world = try Landscape.impact.makeWorld(using: r.loader, quality: .fast)
        func positions(_ scene: Scene) -> [SIMD3<Float>] { scene.models.map(\.transform.position) }
        let initial = positions(world.scene(at: 0))
        let crash = positions(world.scene(at: 1.6))
        let later = positions(world.scene(at: 3.2))
        #expect(initial != crash)
        #expect(crash != later)
        let replay = positions(world.scene(at: 1.6))
        #expect(crash == replay)
        let reset = positions(world.scene(at: 0))
        #expect(reset == initial)
    }

    @Test func avoidsInvalidResourceBindings() throws {
        let renderer = try Renderer(quality: .fast)
        let camera = Camera(position: [0, 0, 4], target: .zero)
        var s = Scene(lights: [PointLight(position: .zero, intensity: .one, range: -1)])
        #expect(throws: RenderError.invalidLights) {
            try renderer.snapshot(s, camera: camera, width: 20, height: 12)
        }
        s.lights.removeAll()
        s.areaLights = [AreaLight(center: .zero, halfU: [2, 0, 0], halfV: [-1, 0, 0], radiance: .one)]
        #expect(throws: RenderError.invalidLights) {
            try renderer.snapshot(s, camera: camera, width: 20, height: 12)
        }
        s.areaLights.removeAll()
        var invalid = camera
        invalid.far = invalid.near
        #expect(throws: RenderError.invalidResource) {
            try renderer.snapshot(s, camera: invalid, width: 20, height: 12)
        }
        let integer = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Uint, width: 1, height: 1, mipmapped: false)
        let tex = try #require(renderer.device.makeTexture(descriptor: integer))
        s.models = [try renderer.makeModel(mesh: .box(), material: Material(texture: tex))]
        #expect(throws: RenderError.invalidResource) {
            try renderer.snapshot(s, camera: camera, width: 20, height: 12)
        }
    }
}
