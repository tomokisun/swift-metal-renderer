import Foundation
import Testing
import simd
import MetalRenderer

struct FilteredReflectionTests {
    let renderer: Renderer
    let camera = Camera(position: [0, 0, 4], target: .zero, fieldOfView: 40)

    init() throws { renderer = try Renderer(quality: .fast) }

    private func levels(
        _ models: [Model], isFiltered: Bool, from view: Camera? = nil,
        change: (inout Scene) throws -> Void = { _ in }
    ) throws -> [Int] {
        var scene = Scene(models: models, haze: 0)
        scene.sun.intensity = 0
        scene.filtersReflections = isFiltered
        try change(&scene)
        let image = try renderer.snapshot(scene, camera: view ?? camera, width: 128, height: 128)
        let pixels = Array(try #require(image.dataProvider?.data) as Data)
        return stride(from: 1, to: pixels.count, by: 4).map { Int(pixels[$0]) }
    }

    private func ball(roughness: Float) throws -> Model {
        try renderer.makeModel(
            mesh: .sphere(radius: 1), material: Material(color: .one, roughness: roughness, metallic: 1))
    }

    private func windowedRoom() throws -> EnvironmentMap {
        let width = 1024, height = 512
        return try renderer.loader.makeEnvironment(
            pixels: (0..<width * height).map { index in
                let isWindow = (768..<800).contains(index % width) && (160..<256).contains(index / width)
                return isWindow ? [6, 6, 6] : [0.2, 0.2, 0.2]
            }, width: width, height: height)
    }

    private func penumbra(_ levels: [Int]) -> Int {
        levels[56 * 128 + 64..<56 * 128 + 106].count { (120..<242).contains($0) }
    }

    @Test func roughMetalBlursTheWindowItReflects() throws {
        let room = try windowedRoom(), ball = try ball(roughness: 0.6)
        let sharp = try levels([ball], isFiltered: false) { $0.environmentMap = room }
        let soft = try levels([ball], isFiltered: true) { $0.environmentMap = room }
        #expect(penumbra(soft) > 3 * penumbra(sharp))
    }

    @Test func polishedMetalKeepsItsReflectionSharp() throws {
        let room = try windowedRoom(), ball = try ball(roughness: 0.05)
        let sharp = try levels([ball], isFiltered: false) { $0.environmentMap = room }
        let soft = try levels([ball], isFiltered: true) { $0.environmentMap = room }
        #expect(penumbra(soft) == penumbra(sharp))
    }

    @Test func roughBlackBallLosesItsPaleRim() throws {
        let sky = try renderer.loader.makeEnvironment(
            pixels: Array(repeating: [1, 1, 1], count: 64 * 32), width: 64, height: 32)
        let ball = try renderer.makeModel(
            mesh: .sphere(radius: 1), material: Material(color: [0.01, 0.01, 0.01], roughness: 0.75))
        let rim = Camera(position: camera.position, target: [0.96, 0, 0], fieldOfView: 2)
        let pale = try levels([ball], isFiltered: false, from: rim) { $0.environmentMap = sky }
        let dark = try levels([ball], isFiltered: true, from: rim) { $0.environmentMap = sky }
        let outline = 64 * 128 + 126
        #expect(dark[outline] * 2 < pale[outline])
    }

    @Test func flatFloorUnderAPlainSkyKeepsItsPixels() throws {
        let floor = try renderer.makeModel(
            mesh: .box(size: [20, 1, 20]), material: Material(color: [0.5, 0.5, 0.5], roughness: 0.7),
            instances: [Instance(position: [0, -1.5, 0])])
        let plain = try levels([floor], isFiltered: false) { $0.environment = [0.5, 0.5, 0.5] }
        let filtered = try levels([floor], isFiltered: true) { $0.environment = [0.5, 0.5, 0.5] }
        #expect(zip(plain, filtered).allSatisfy { abs($0 - $1) <= 1 })
    }

    @Test func distantCreasesStopSparkling() throws {
        let columns = 400
        var mesh = Mesh()
        for column in 0...columns {
            let x = (Float(column) / Float(columns) - 0.5) * 3, lean: Float = column.isMultiple(of: 2) ? 0.6 : -0.6
            mesh.vertices += [Float(-1.4), 1.4].map { Vertex([x, $0, 0], normal: normalize([lean, 0, 1])) }
        }
        for column in 0..<UInt32(columns) {
            let corner = column * 2
            mesh.indices += [corner, corner + 2, corner + 1, corner + 1, corner + 2, corner + 3]
        }
        let pleats = try renderer.makeModel(mesh: mesh, material: Material(color: [0.2, 0.2, 0.2], roughness: 0.2))
        func spread(isFiltered: Bool) throws -> Int {
            let shown = try levels([pleats], isFiltered: isFiltered) {
                $0.environment = .zero
                $0.sun = Sun(azimuth: 0, elevation: 8, intensity: 2)
            }
            let middle = shown[60 * 128 + 30..<60 * 128 + 98]
            return (middle.max() ?? 0) - (middle.min() ?? 0)
        }
        #expect(try spread(isFiltered: true) * 2 < spread(isFiltered: false))
    }
}
