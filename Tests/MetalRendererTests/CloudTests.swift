import Testing
import Foundation
import simd
import MetalRenderer
import LandscapeScenes

struct CloudTests {
    @Test func trainedNetworkImprovesOnZeroIndirectLight() throws {
        let renderer = try Renderer(quality: .balanced)
        let layer = CloudLayer(base: 930, thickness: 1300, coverage: 0.47, density: 1.1, seed: 94949)
        let records = try renderer.sampleScattering(
            layer: layer, sun: Sun(azimuth: 198, elevation: 31),
            points: 384, paths: 256, seed: 159381)
        #expect(records.contains { $0.input[8] < 0.1 })
        #expect(records.contains { $0.input[8] > 0.5 })
        #expect(records.allSatisfy { $0.input[6] > 0.2 })
        let values = try renderer.evaluateScattering(records.map(\.input))
        var baseline = SIMD2<Float>.zero, error = SIMD2<Float>.zero
        for (r, v) in zip(records, values) {
            let target = SIMD2<Float>(r.target.x, r.target.y)
            baseline += target * target
            error += (v - target) * (v - target)
        }
        #expect(all(error .< baseline * 0.48))
    }

    @Test func changingLightingAndCoverageInvalidatesTheRightData() throws {
        let r = try Renderer(quality: .fast)
        let world = try Landscape.cumulus.makeWorld(using: r.loader, quality: .fast)
        var scene = world.scene
        func render(_ s: Scene) throws -> Data {
            let image = try r.snapshot(s, camera: world.camera, width: 256, height: 144)
            return try #require(image.dataProvider?.data) as Data
        }
        let neural = try render(scene)
        scene.clouds?.lighting = .single
        let single = try render(scene)
        #expect(single.elementsEqual(neural) == false)
        scene.clouds?.lighting = .neural
        let repeatImage = try render(scene)
        #expect(neural.elementsEqual(repeatImage))
        scene.clouds?.coverage = 0
        let clear = try render(scene)
        scene.clouds = nil
        let disabled = try render(scene)
        #expect(disabled.elementsEqual(clear))
        let afterSwitch = try render(world.scene)
        #expect(neural.elementsEqual(afterSwitch))
    }
}
