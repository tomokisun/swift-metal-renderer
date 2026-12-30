import Foundation
import Testing
import simd
import MetalRenderer

struct ParallelProjectionTests {
    private static let size = 256
    private static let height: Float = 8
    let renderer: Renderer

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func scene() throws -> Scene {
        let gray = Material(color: [0.5, 0.5, 0.5], roughness: 0.6)
        let boxes = [Instance(position: [-2, 1, 0]), Instance(position: [2, 1, -12])]
        var scene = Scene(
            models: [
                try renderer.makeModel(mesh: .box(size: [1, 2, 1]), material: gray, instances: boxes),
                try renderer.makeModel(
                    mesh: .box(size: [200, 1, 200]), material: gray, instances: [Instance(position: [0, -0.5, 0])]),
            ], haze: 0)
        scene.environment = [0.2, 0.2, 0.2]
        scene.sun = Sun(azimuth: 120, elevation: 40, shadowRadius: 20)
        return scene
    }

    private func camera(from direction: SIMD3<Float>, away distance: Float) -> Camera {
        let target = SIMD3<Float>(0, 1, -6)
        var camera = Camera(position: target + normalize(direction) * distance, target: target)
        camera.near = 1
        camera.far = distance + 200
        return camera
    }

    private func parallel(from direction: SIMD3<Float>) -> Camera {
        var camera = camera(from: direction, away: 100)
        camera.orthographicHeight = Self.height
        return camera
    }

    private func pixels(_ scene: Scene, _ camera: Camera) throws -> [UInt8] {
        let image = try renderer.snapshot(scene, camera: camera, width: Self.size, height: Self.size)
        return Array(try #require(image.dataProvider?.data) as Data)
    }

    @Test(arguments: [RenderMode.shaded, .shadows, .normals])
    func matchesALensFarAway(mode: RenderMode) throws {
        renderer.mode = mode
        let distance: Float = 2000, direction = SIMD3<Float>(0.1, 0.4, 1)
        var far = camera(from: direction, away: distance)
        far.near = distance - 60
        far.fieldOfView = 1
        let shown = 2 * distance * tan(far.fieldOfView * .pi / 360)
        var parallel = parallel(from: direction)
        parallel.orthographicHeight = shown
        let scene = try scene()
        let flat = try pixels(scene, parallel), seen = try pixels(scene, far)
        let differing = zip(flat, seen).count { abs(Int($0) - Int($1)) > 12 }
        #expect(Set(flat).count > 1)
        #expect(Double(differing) / Double(flat.count) < 0.01)
    }

    @Test func distanceChangesNeitherSizeNorPlace() throws {
        renderer.mode = .normals
        let image = try pixels(scene(), parallel(from: [0, 0, 1]))
        let row = (0..<Self.size).map { image[(Self.size / 2 * Self.size + $0) * 4] }
        let sky = row[Self.size / 2]
        let covered = row.indices.filter { row[$0] != sky }
        let left = covered.filter { $0 < Self.size / 2 }, right = covered.filter { $0 >= Self.size / 2 }
        #expect(left.count == right.count)
        #expect(left.count == Self.size / Int(Self.height))
        #expect(right.first! - left.first! == Self.size / 2)
    }

    @Test func refusesWhatOnlyPerspectiveDraws() throws {
        let parallel = parallel(from: [0, 0.4, 1])
        let changes: [(inout Scene) -> Void] = [
            { $0.clouds = CloudLayer(base: 2000, thickness: 400) }, { $0.ocean = Ocean() },
            { $0.focus = Focus(distance: 10, apertureRadius: 0.02) },
        ]
        for change in changes {
            var scene = try scene()
            change(&scene)
            #expect(throws: RenderError.invalidResource) { try pixels(scene, parallel) }
        }
    }

    @Test func refusesAnEmptyHeight() throws {
        var camera = parallel(from: [0, 0.4, 1])
        camera.orthographicHeight = 0
        #expect(throws: RenderError.invalidResource) { try pixels(scene(), camera) }
    }
}
