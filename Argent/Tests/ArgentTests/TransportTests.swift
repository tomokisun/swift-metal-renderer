import Foundation
import Testing
import simd
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct TransportTests {
    @Test(arguments: [Float(2), 10, 100, 500, 1000, 2400, 7800, 16384]) func diffuseFurnace(scale: Float) throws {
        let reflectance: Color = [0.42, 0.07, 0.5]
        let constant: Color = [2, 0.25, 0.13]
        var stage = Stage()
        stage.ambient = constant
        let paint = stage.register(Substance(.plain, reflectance, roughness: 0.65, specular: 0))
        stage.square(z: 0, r: scale, material: paint)
        let camera = try Fixture.record(stage)
        let mean = try camera.average(12)
        #expect(maxDeviation(mean, reflectance * constant) < 0.00001)
    }

    @Test(arguments: [1, 2, 6]) func rectangularSource(depth: Int) throws {
        // Independent area quadrature of the cosine-weighted solid angle.
        var scene = Fixture.field(color: .one, sky: .zero)
        scene.panels = [Fixture.lamp()]
        var irradiance = 0.0
        let steps = 128
        for x in 0..<steps {
            let u = 46 * ((Double(x) + 0.5) / Double(steps) - 0.5)
            for y in 0..<steps {
                let v = 34 * ((Double(y) + 0.5) / Double(steps) - 0.5)
                let r2 = 50 * 50 + u * u + v * v
                irradiance += 2500 / (r2 * r2)
            }
        }
        let analytic = Float(irradiance * 46 * 34 / (Double.pi * Double(steps * steps)))
        let sensor = try Fixture.record(scene, depth: depth)
        let mean = try sensor.average(128)
        #expect(maxDeviation(mean, Color(repeating: analytic)) < 0.00035)
    }

    @Test func visibleMeshEmissionUsesRadianceAndWinding() throws {
        var stage = Stage()
        let power: Color = [2.9, 1.43, 0.39]
        let light = stage.register(Substance(.emitter, power))
        stage.square(z: 0, material: light)
        let pose = Fixture.camera()
        let film = try Fixture.record(stage, pose)
        let front = try film.average(8)
        #expect(maxDeviation(front, power) < 0.00001)
        var reverse = pose
        reverse.eye.z = -100
        try film.reset(reverse)
        let back = try film.average(8)
        #expect(back == .zero)
    }

    @Test func emissionSurvivesTheLastBounce() throws {
        var stage = Fixture.field(color: .one, sky: .zero)
        let light = stage.register(Substance(.emitter, [0.67, 0.55, 0.23], visibleToCamera: false))
        stage.square(z: 4, r: 10000, material: light, back: true)
        let film = try Fixture.record(stage, depth: 1)
        let received = try film.average(32)
        #expect(maxDeviation(received, [0.67, 0.55, 0.23]) < 0.0005)
    }

    @Test func geometricOccluder() throws {
        var scene = Fixture.field(color: .one, sky: .zero)
        scene.panels = [Fixture.lamp(distance: 60, offset: 40, width: 8, height: 7)]
        let unblocked = try Fixture.record(scene, depth: 1).average(12)
        #expect(unblocked.min() > 0.005)
        let black = scene.register(Substance(.plain, .zero, specular: 0))
        scene.square(z: 30, x: 20, r: 9, material: black)
        let blocked = try Fixture.record(scene, depth: 1).average(12)
        #expect(blocked == .zero)
    }

    @Test func invisibleFlagsCastShadows() throws {
        var scene = Fixture.field(color: .one, sky: .zero)
        scene.panels = [Fixture.lamp(width: 5, height: 5)]
        let flag = scene.register(Substance(.plain, [1, 0, 0], specular: 0, visibleToCamera: false))
        scene.square(z: 25, r: 8, material: flag)
        let sensor = try Fixture.record(scene, depth: 1)
        let shade = try sensor.average(4)
        let distance = try #require(try sensor.focusDistance(at: [0.5, 0.5]))
        #expect(shade == .zero)
        #expect(abs(distance - 100) < 0.01)
    }

    @Test func lightBehindAnotherPanel() throws {
        var scene = Fixture.field(color: .one, sky: .zero)
        scene.panels = [Fixture.lamp(distance: 28)]
        let near = try Fixture.record(scene).average(64)
        scene.panels.append(Fixture.lamp(distance: 64, power: [4, 1, 2]))
        let both = try Fixture.record(scene).average(64)
        #expect(maxDeviation(near, both) < 0.001)
    }

    @Test func cameraVisibilityOfFrontFacingEmitter() throws {
        var scene = Fixture.field(color: .one, sky: .zero)
        scene.panels = [Fixture.lamp()]
        scene.panels[0].vertical = [0, 17, 0]
        let hidden = try Fixture.record(scene).average(12)
        #expect(hidden == .zero)
        scene.panels[0].visibleToCamera = true
        let visible = try Fixture.record(scene).average(12)
        #expect(maxDeviation(visible, .one) < 0.00001)
    }

    @Test(arguments: [Float(1.33), 1.5, 1.76]) func fresnelAtNormalIncidence(ior: Float) throws {
        var scene = Stage()
        scene.panels = [Fixture.lamp()]
        let glass = scene.register(Substance(.glass, .one, refractiveIndex: ior))
        scene.square(z: 0, material: glass)
        let image = try Fixture.record(scene, depth: 1).average(4)
        let r = (ior - 1) / (ior + 1)
        #expect(maxDeviation(image, Color(repeating: r * r)) < 0.00001)
    }

    @Test func glassThicknessAndAbsorption() throws {
        var scene = Stage()
        var emitter = Fixture.lamp(distance: -60)
        emitter.vertical = -emitter.vertical
        scene.panels = [emitter]
        let tint: Color = [0.2, 0.6, 0.94]
        let glass = scene.register(Substance(.glass, tint, refractiveIndex: 1.5))
        scene.square(z: 0, material: glass)
        scene.square(z: -10, material: glass, back: true)
        // Only the two surface transmissions fit in two bounces.
        let value = try Fixture.record(scene, depth: 2).average(4)
        #expect(maxDeviation(value, tint * (0.96 * 0.96)) < 0.00003)
    }

    @Test func antiReflectionCoating() throws {
        var scene = Stage()
        scene.panels = [Fixture.lamp()]
        let glass = scene.register(Substance(.glass, .one, refractiveIndex: 1.52, coatingNM: 545 / (4 * 1.38)))
        scene.square(z: 0, material: glass)
        let value = try Fixture.record(scene, depth: 1).average(4)
        #expect(value.y < value.x)
        #expect(value.y < value.z)
        #expect(value.max() < 0.04)
        #expect(value.min() > 0.005)
    }

    @Test func specularFurnace() throws {
        var scene = Stage()
        scene.ambient = .one
        let metal = scene.register(Substance(.plain, .one, roughness: 0.17, metal: 1, anisotropy: 0.76))
        scene.square(z: 0, material: metal)
        let value = try Fixture.record(scene).average(128)
        #expect(value.min() > 0.99)
        #expect(value.max() < 1.001)
    }
}
