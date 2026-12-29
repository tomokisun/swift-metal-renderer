import Testing
import simd
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct ScatteringTests {
    @Test(arguments: [Float(0), 0.29, 0.5, 0.91, 1])
    func thinSurfaceConservesDiffuseEnergy(transmission: Float) throws {
        var stage = Stage()
        stage.ambient = [1.2, 1, 0.7]
        let color: Color = [0.67, 0.21, 0.14]
        let finish = stage.register(Substance(.plain, color, specular: 0, transmission: transmission))
        stage.square(z: 0, material: finish)
        let mean = try Fixture.record(stage).average(64)
        #expect(maxDeviation(mean, color * stage.ambient) < 0.00001)
    }

    @Test func backlightingReachesTheEyeOnlyThroughTheThinSurface() throws {
        var diffuser = Stage()
        var panel = Fixture.lamp(distance: -50)
        panel.vertical = -panel.vertical
        diffuser.panels = [panel]
        let leaf = diffuser.register(Substance(.plain, .one, specular: 0, transmission: 0.4))
        diffuser.square(z: 0, material: leaf)
        var front = Fixture.field(color: .one, sky: .zero)
        front.panels = [Fixture.lamp()]
        let reference = try Fixture.record(front).average(128)
        let actual = try Fixture.record(diffuser).average(128)
        #expect(maxDeviation(actual, 0.4 * reference) < 0.0004)
    }

    @Test func diffusionPreservesAUniformField() throws {
        var stage = Stage()
        stage.ambient = .one
        let color: Color = [0.59, 0.16, 0.39]
        let solid = stage.register(Substance(.plain, color, specular: 0, subsurface: 0.61, scatterMM: 1.23))
        stage.square(z: 0, material: solid)
        let mean = try Fixture.record(stage).average(32)
        #expect(maxDeviation(mean, color) < 0.00001)
    }

    @Test func indirectExitMovesLightAcrossAShadowBoundary() throws {
        func line(amount: Float) throws -> [Color] {
            var stage = Stage()
            stage.panels = [Fixture.lamp(distance: 50, width: 0.22, height: 14, power: Color(repeating: 900))]
            let solid = stage.register(Substance(.plain, .one, specular: 0, subsurface: amount, scatterMM: 1.3))
            let blocker = stage.register(Substance(.plain, .zero, specular: 0, visibleToCamera: false))
            stage.square(z: 0, r: 200, material: solid)
            stage.square(z: 25, x: -20, r: 20, material: blocker)
            let image = try Fixture.record(stage, Fixture.camera(gate: 12), width: 32, height: 9, depth: 1)
            try image.expose(samples: 128)
            return try image.linearRGB()
        }
        let sharp = try line(amount: 0)
        let soft = try line(amount: 1)
        var dark: Float = 0, lit: Float = 0
        for row in 0..<9 {
            dark += soft[row * 32 + 12].x - sharp[row * 32 + 12].x
            lit += sharp[row * 32 + 18].x - soft[row * 32 + 18].x
        }
        #expect(dark > 0.2)
        #expect(lit > 0.2)
    }

    @Test func scatterRadiusMustBeDefinedForAnActiveProfile() {
        var stage = Fixture.field()
        stage.register(Substance(.plain, .one, subsurface: 0.5, scatterMM: 0))
        #expect(throws: ArgentError.self) { try stage.validate() }
    }
}
