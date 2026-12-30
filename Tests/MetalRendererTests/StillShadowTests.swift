import Foundation
import Metal
import MetalRenderer
import Testing
import simd

struct StillShadowTests {
    private static let size = 256
    let renderer: Renderer

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func box(_ size: SIMD3<Float>, at place: SIMD3<Float>, castsShadow: Bool = true) throws -> Model {
        var model = try renderer.makeModel(
            mesh: .box(size: size), material: Material(color: [0.5, 0.5, 0.5], roughness: 1),
            instances: [Instance(position: place)])
        model.castsShadow = castsShadow
        return model
    }

    private func still(_ models: [Model], halfSize: Float, sun: Sun, reusing old: StillShadow? = nil) throws
        -> StillShadow
    {
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        defer { command.commit() }
        return try renderer.stillShadow(
            of: models, over: SunlitArea(center: .zero, halfSize: [halfSize, halfSize]), from: sun, reusing: old,
            into: command)
    }

    private func levels(
        _ posts: [Model], elevation: Float = 45, nearRadius: Float = 4,
        with stills: ([Model], Sun) throws -> [StillShadow]
    ) throws -> [Int] {
        var scene = Scene(models: posts + [try box([60, 1, 60], at: [0, -0.5, 0], castsShadow: false)], haze: 0)
        scene.environment = [0.1, 0.1, 0.1]
        scene.sun = Sun(azimuth: 90, elevation: elevation, shadowRadius: nearRadius)
        scene.sun.stillShadows = try stills(posts, scene.sun)
        renderer.mode = .shadows
        let above = Camera(position: [0, 40, 0.01], target: .zero, fieldOfView: 40)
        let image = try renderer.snapshot(scene, camera: above, width: Self.size, height: Self.size)
        let pixels = Array(try #require(image.dataProvider?.data) as Data)
        return stride(from: 1, to: pixels.count, by: 4).map { Int(pixels[$0]) }
    }

    private func level(_ levels: [Int], at place: SIMD2<Float>) -> Int {
        let pixelsPerMeter = Float(Self.size) / 2 / (40 * tan(.pi / 9))
        let column = Self.size / 2 + Int(place.x * pixelsPerMeter),
            row = Self.size / 2 + Int(place.y * pixelsPerMeter)
        return levels[row * Self.size + column]
    }

    @Test func aRailBeyondTheSunMapStillShadesTheGround() throws {
        let rail = [try box([0.5, 0.5, 26], at: [1, 1, 0])]
        let cut = try levels(rail) { _, _ in [] }
        let whole = try levels(rail) { [try still($0, halfSize: 16, sun: $1)] }
        for z: Float in [0, 2] {
            #expect(level(cut, at: [0, z]) < 40)
            #expect(level(whole, at: [0, z]) < 40)
        }
        for z: Float in [3.8, 4, 6, 7] {
            #expect(level(whole, at: [0, z]) < 40)
            #expect(level(whole, at: [4, z]) > 235)
        }
        #expect(level(cut, at: [0, 7]) > 235)
    }

    @Test func aTowerHighAboveTheSunMapReachesIt() throws {
        let tower = [try box([2, 1, 2], at: [20, 20, 0])]
        #expect(try level(levels(tower) { _, _ in [] }, at: .zero) > 235)
        #expect(try level(levels(tower) { [try still($0, halfSize: 8, sun: $1)] }, at: .zero) < 40)
    }

    @Test func theShadowFadesTowardTheEdgeOfItsWindow() throws {
        let rail = [try box([1, 0.5, 40], at: [1, 1, 0])]
        let seen = try levels(rail) { models, sun in
            var shadow = try still(models, halfSize: 20, sun: sun)
            shadow.window = SunlitArea(center: .zero, halfSize: [11, 11])
            shadow.fadeMeters = 4
            return [shadow]
        }
        let along = [6, 8, 9, 10, 12].map { level(seen, at: [0, Float($0)]) }
        #expect(along == along.sorted())
        #expect(along[0] < 40 && along[4] > 235)
        #expect((60..<235).contains(along[2]))
    }

    @Test func theSecondShadowTakesOverWhereTheFirstEnds() throws {
        let rail = [try box([1, 0.5, 40], at: [1, 1, 0])]
        let seen = try levels(rail) { models, sun in
            var narrow = try still(models, halfSize: 7, sun: sun)
            narrow.fadeMeters = 2
            return [narrow, try still(models, halfSize: 20, sun: sun)]
        }
        for z in stride(from: Float(0), through: 11, by: 0.5) { #expect(level(seen, at: [0, z]) < 40) }
    }

    @Test func aRedrawnShadowKeepsItsTexture() throws {
        let sun = Sun(azimuth: 90, elevation: 45)
        let old = try still([], halfSize: 8, sun: sun)
        let bytes = renderer.device.currentAllocatedSize
        let fresh = try still([], halfSize: 9, sun: sun, reusing: old)
        #expect(fresh.area.halfSize == [9, 9])
        #expect(renderer.device.currentAllocatedSize - bytes < 2048 * 2048 * 4)
    }

    @Test func rejectsImpossibleShadowsAndRayTracing() throws {
        let sun = Sun(azimuth: 90, elevation: 45)
        #expect(throws: RenderError.invalidLights) { try still([], halfSize: 0, sun: sun) }
        #expect(throws: RenderError.invalidLights) { try still([], halfSize: 8, sun: Sun(elevation: -5)) }
        #expect(throws: RenderError.invalidLights) {
            try levels([]) { models, sun in Array(repeating: try still(models, halfSize: 8, sun: sun), count: 3) }
        }
        guard renderer.supportsPathTracing else { return }
        var scene = Scene(models: [try box(.one, at: .zero)], haze: 0)
        scene.sun.stillShadows = [try still([], halfSize: 8, sun: sun)]
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(
                scene, camera: Camera(position: [0, 2, 5], target: .zero), time: 0, width: 32, height: 32)
        }
    }
}
