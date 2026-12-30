import Foundation
import Testing
import simd
import MetalRenderer

struct ShadowBlurTests {
    private static let size = 256
    let renderer: Renderer
    let blur = ShadowBlur(metersPerMeterOfDrop: 0.05, widestMeters: 0.4)

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func scene(_ boxes: [(size: SIMD3<Float>, at: SIMD3<Float>)], blur: ShadowBlur?) throws -> Scene {
        let gray = Material(color: [0.5, 0.5, 0.5], roughness: 1)
        var models = try boxes.map {
            try renderer.makeModel(
                mesh: .box(size: $0.size), material: gray, instances: [Instance(position: $0.at)])
        }
        models.append(
            try renderer.makeModel(
                mesh: .box(size: [40, 1, 40]), material: gray, instances: [Instance(position: [0, -0.5, 0])]))
        var scene = Scene(models: models, haze: 0)
        scene.environment = [0.1, 0.1, 0.1]
        scene.sun = Sun(azimuth: 90, elevation: 45, shadowRadius: 8)
        scene.sun.shadowBlur = blur
        return scene
    }

    private func shadows(_ boxes: [(size: SIMD3<Float>, at: SIMD3<Float>)], blur: ShadowBlur?) throws -> [Int] {
        renderer.mode = .shadows
        let above = Camera(position: [-1, 12, 0.01], target: [-1, 0, 0], fieldOfView: 40)
        let image = try renderer.snapshot(
            scene(boxes, blur: blur), camera: above, width: Self.size, height: Self.size)
        let pixels = Array(try #require(image.dataProvider?.data) as Data)
        return stride(from: 1, to: pixels.count, by: 4).map { Int(pixels[$0]) }
    }

    private func edgeWidth(_ levels: [Int]) -> Int {
        levels[Self.size * Self.size / 2..<Self.size * (Self.size / 2 + 1)].count { (25..<230).contains($0) }
    }

    @Test func edgeSoftensWithTheHeightItFallsFrom() throws {
        let low = [(size: SIMD3<Float>(1, 0.1, 6), at: SIMD3<Float>(1, 0.1, 0))]
        let high = [(size: SIMD3<Float>(1, 0.1, 6), at: SIMD3<Float>(4, 4, 0))]
        #expect(try edgeWidth(shadows(low, blur: blur)) <= edgeWidth(shadows(low, blur: nil)) + 4)
        #expect(try edgeWidth(shadows(high, blur: blur)) > 2 * edgeWidth(shadows(high, blur: nil)))
    }

    @Test func groundBesideAStandingPostStaysDark() throws {
        let post = [(size: SIMD3<Float>(0.4, 2, 0.4), at: SIMD3<Float>(0, 1, 0))]
        let base = Self.size / 2 * Self.size + Self.size / 2
        let shaded = try shadows(post, blur: blur)
        #expect(shaded[(base - 10)..<(base + 4)].min() == 0)
        #expect(try shadows(post, blur: nil)[(base - 10)..<(base + 4)].min() == 0)
    }

    @Test func openGroundAndSlopesShadeNothing() throws {
        #expect(try shadows([], blur: blur).allSatisfy { $0 == 255 })
        let ball = try renderer.makeModel(mesh: .sphere(radius: 2), material: Material(color: .one, roughness: 1))
        var scene = try scene([], blur: blur)
        scene.models = [ball]
        renderer.mode = .shadows
        let fromTheSun = Camera(position: [10, 10, 0], target: .zero, fieldOfView: 12)
        let image = try renderer.snapshot(scene, camera: fromTheSun, width: 128, height: 128)
        let pixels = Array(try #require(image.dataProvider?.data) as Data)
        #expect(stride(from: 1, to: pixels.count, by: 4).allSatisfy { pixels[$0] > 235 })
    }

    @Test func rejectsImpossibleBlurAndRayTracing() throws {
        #expect(throws: RenderError.invalidLights) {
            try shadows([], blur: ShadowBlur(metersPerMeterOfDrop: 0.1, widestMeters: 0))
        }
        guard renderer.supportsPathTracing else { return }
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(
                scene([], blur: blur), camera: Camera(position: [0, 2, 5], target: .zero), time: 0, width: 32,
                height: 32)
        }
    }
}
