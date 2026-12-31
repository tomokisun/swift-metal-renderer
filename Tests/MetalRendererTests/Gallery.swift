import Foundation
import Metal
import Testing
import simd

@testable import MetalRenderer

struct Gallery {
    enum Light: String, CaseIterable {
        case noon, lowSun, night, glare, dimExposure
    }

    enum View: String, CaseIterable {
        case wide, mirrors, shadowEdge, leaves, horizon
    }

    struct Difference {
        let mean: Double
        let largest: Int
        private let levels: [Int]

        init(_ first: [Int], _ second: [Int]) {
            levels = zip(first, second).map { abs($0 - $1) }
            mean = Double(levels.reduce(0, +)) / Double(levels.count)
            largest = levels.max() ?? 0
        }

        func share(beyond level: Int) -> Double { Double(levels.count { $0 > level }) / Double(levels.count) }
    }

    static let width = 256, height = 192

    let renderer: Renderer
    private let surroundings: EnvironmentMap
    private let models: [Model]

    init(_ renderer: Renderer) throws {
        self.renderer = renderer
        surroundings = try Self.sky(for: renderer)
        models = try Self.exhibits(for: renderer)
    }

    private static func sky(for renderer: Renderer) throws -> EnvironmentMap {
        let width = 512, height = 256
        let pixels = (0..<width * height).map { index -> SIMD3<Float> in
            let column = index % width, row = index / width
            if row > height / 2 { return [0.13, 0.16, 0.08] }
            if (300..<306).contains(column), (60..<66).contains(row) { return [30000, 27000, 21000] }
            let height = Float(row) / Float(height / 2)
            return simd_mix([0.25, 0.5, 1.1], [1.1, 1.05, 0.95], SIMD3(repeating: height * height))
        }
        return try renderer.loader.makeEnvironment(pixels: pixels, width: width, height: height)
    }

    private static func dot(_ value: SIMD4<Float16>, on device: MTLDevice) throws -> MTLTexture {
        let texture = try device.texture("Dot", .rgba16Float, 1, 1, usage: .shaderRead, storage: .shared)
        withUnsafeBytes(of: value) {
            texture.replace(
                region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8)
        }
        return texture
    }

    private static func coat(for renderer: Renderer) throws -> Model {
        let corners: [SIMD2<Float>] = [[0, 0], [1, 0], [1, 1], [0, 1]]
        let vertices = corners.map {
            Vertex(
                SIMD3($0 * 2 - 1, 0) + [0, 1, 0], normal: [0, 0, 1], uv: [$0.x, 1 - $0.y], tangent: [1, 0, 0, 1])
        }
        let points = try #require(
            renderer.device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Vertex>.stride))
        var material = try Material(
            color: [0.11, 0.04, 0.016], roughness: 1, surfaceMap: dot([1, 0.68, 0, 1], on: renderer.device))
        material.fur = try Fur(
            flow: dot([1, 0.5, 1, 1], on: renderer.device),
            sheen: Fur.Sheen(
                rootRoughness: 0.76, tipRoughness: 0.56, rootShift: 8, tipShift: 9, lift: 4, pigment: 0.8,
                whiteShare: 0.26))
        var model = try renderer.loader.makeDeformableModel(
            vertices: points, triangles: renderer.loader.makeLinkedTriangles([0, 1, 2, 0, 2, 3]), material: material
        )
        model.isDoubleSided = true
        model.transform.position = [-3.4, 0, 0.6]
        model.transform.rotation = simd_quatf(angle: 0.5, axis: [0, 1, 0])
        return model
    }

    private static func exhibits(for renderer: Renderer) throws -> [Model] {
        var lamp = Material(color: .zero, roughness: 1)
        lamp.emission = [90, 70, 40]
        var matte = Material(color: [0.8, 0.8, 0.8], roughness: 1)
        matte.specular = 0
        let balls: [Material] = [
            Material(color: [0.95, 0.93, 0.88], roughness: 0.04, metallic: 1),
            Material(color: [0.9, 0.6, 0.3], roughness: 0.35, metallic: 1),
            Material(color: [0.7, 0.05, 0.04], roughness: 0.25), matte,
            Material(.skin, color: [0.6, 0.35, 0.25], roughness: 0.5), lamp,
        ]
        let floor = try renderer.makeModel(
            mesh: .heightField(size: [12000, 12000], columns: 2, rows: 2) { _, _ in 0 },
            material: Material(.meadow, roughness: 0.9))
        let ridge = try renderer.makeModel(
            mesh: .box(), material: Material(.stone, color: [0.4, 0.38, 0.35], roughness: 0.8),
            instances: (0..<9).map {
                Instance(
                    position: [Float($0 - 4) * 620, 90, -1400 - 900 * Float($0 % 4)], scale: [400, 180, 200])
            })
        var leaves = try renderer.makeModel(
            mesh: .box(size: [1.1, 1.6, 0.01]), material: Material(.leaves, color: [0.1, 0.3, 0.05]),
            instances: [Instance(position: [3.1, 0.9, 1], rotation: simd_quatf(angle: -0.7, axis: [0, 1, 0]))])
        leaves.isDoubleSided = true
        var cloth = try renderer.makeModel(
            mesh: .box(size: [1.1, 1.6, 0.01]),
            material: Material(color: [0.8, 0.75, 0.6], translucency: 0.6, transmittedTint: [1, 0.8, 0.6]),
            instances: [Instance(position: [4.2, 0.9, 0.2], rotation: simd_quatf(angle: 0.3, axis: [0, 1, 0]))])
        cloth.isDoubleSided = true
        return try [floor, ridge, leaves, cloth, coat(for: renderer)]
            + balls.enumerated().map { index, material in
                try renderer.makeModel(
                    mesh: .sphere(radius: 0.42), material: material,
                    instances: [Instance(position: [Float(index) - 2, 0.44, index % 2 == 0 ? 0 : -0.9])])
            }
    }

    func scene(in light: Light = .noon) -> Scene {
        var scene = Scene(models: models, sun: Sun(azimuth: 215, elevation: 48, shadowRadius: 9), haze: 0.0002)
        scene.environmentMap = surroundings
        scene.filtersReflections = true
        scene.occluders = (0..<3).map {
            let place = SIMD3<Float>(Float($0) - 2, 0.44, $0 % 2 == 0 ? 0 : -0.9)
            return Occluder(capsules: [Capsule(from: place, to: place, startRadius: 0.42, endRadius: 0.42)])
        }
        switch light {
        case .noon: break
        case .lowSun: scene.sun = Sun(azimuth: 215, elevation: 2, shadowRadius: 9)
        case .night:
            scene.sun = Sun(azimuth: 215, elevation: -9, shadowRadius: 9)
            scene.environmentMap?.intensity = 0.01
            scene.exposure = 6
        case .glare: scene.sun.intensity = 60
        case .dimExposure:
            scene.sun.intensity = 60
            scene.exposure = -5
        }
        return scene
    }

    func camera(for view: View) -> Camera {
        switch view {
        case .wide: Camera(position: [0.4, 2.2, 7], target: [0.2, 0.7, 0], fieldOfView: 50)
        case .mirrors: Camera(position: [-1.5, 0.8, 2], target: [-1.5, 0.42, -0.3], fieldOfView: 45)
        case .shadowEdge: Camera(position: [0.2, 1.1, 0.6], target: [0.3, 0, -0.6], fieldOfView: 30)
        case .leaves: Camera(position: [3.6, 1.2, 3.6], target: [3.6, 0.9, 0.6], fieldOfView: 45)
        case .horizon: Camera(position: [0, 60, 600], target: [0, 40, -3000], fieldOfView: 24)
        }
    }

    func levels(_ scene: Scene, from view: View, taking shortcuts: RenderShortcuts) throws -> [Int] {
        renderer.shortcuts = shortcuts
        let image = try renderer.snapshot(scene, camera: camera(for: view), width: Self.width, height: Self.height)
        return Array(try #require(image.dataProvider?.data) as Data).map(Int.init)
    }

    func difference(
        made shortcut: RenderShortcuts, in scene: Scene, from view: View, besides: RenderShortcuts = []
    ) throws -> Difference {
        try Difference(
            levels(scene, from: view, taking: besides),
            levels(scene, from: view, taking: besides.union(shortcut)))
    }
}
