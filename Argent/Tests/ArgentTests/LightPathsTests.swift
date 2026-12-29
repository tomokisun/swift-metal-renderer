import Foundation
import simd
import Testing
@testable import Argent

@Suite(.serialized)
struct LightPathsTests {
    // Looking straight at a diffuse wall from the air gap between the wall
    // and a plane parallel window. The source is on the far side of the glass.
    func plate(
        tint: Color = .one, number: Float? = nil, offset: Float = 0,
        relief: Float = 0, specular: Float = 0
    ) throws -> Stage {
        var scene = Stage()
        let wall = scene.register(Substance(.plain, [0.5, 0.5, 0.5], relief: relief, specular: specular))
        let glass = scene.register(Substance(.glass, tint, refractiveIndex: 1.5, abbeNumber: number))
        scene.square(z: 0, r: 180, material: wall)
        try scene.place(.box(size: [176, 148, 20]), surface: glass, at: [offset, 0, 155])
        scene.panels = [Fixture.lamp(distance: 300, width: 81, height: 72, power: [5, 5, 5])]
        scene.caustics = CausticPlane(
            surface: wall, center: .zero, horizontal: [31, 0, 0], vertical: [0, 26, 0],
            size: RenderSize(33, 28), photons: 1 << 22)
        return scene
    }

    @Test func rejectInvalidLightTransport() throws {
        #expect(MemoryLayout<LightUniforms>.stride == 96)
        try plate().validate()
        #expect(throws: ArgentError.self) { try plate(relief: 1).validate() }
        #expect(throws: ArgentError.self) { try plate(specular: 0.02).validate() }
        #expect(throws: ArgentError.self) { try plate(number: .nan).validate() }
        #expect(throws: ArgentError.self) { try plate(number: 1).validate() }
        var scene = try plate()
        let original = scene.caustics
        scene.caustics?.photons = -1
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.caustics = original
        scene.caustics?.panel = 1
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.caustics = original
        scene.caustics?.vertical = [0, -31, 0]
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.caustics = original
        scene.caustics?.center.z += 7
        #expect(throws: ArgentError.self) { try scene.validate() }
    }

    @Test(.enabled(if: Fixture.available))
    func diffusePanelAddsReflectedLight() throws {
        var stage = Fixture.field(sky: [0.28, 0.77, 0.94])
        let bounce: Color = [0.46, 0.76, 0.12]
        let light: Color = [0.37, 0.01, 0.28]
        stage.panels = [
            Panel(
                center: [0, 0, 20], horizontal: [25, 0, 0], vertical: [0, 22, 0], radiance: light,
                reflectance: bounce)
        ]
        let frame = try Fixture.record(stage, depth: 2)
        let actual = try frame.average(24)
        #expect(maxDeviation(actual, light + stage.ambient * bounce) < 0.00002)
        stage.panels[0].reflectance.y = 1.01
        #expect(throws: ArgentError.self) { try stage.validate() }
    }

    @Test(.enabled(if: Fixture.available))
    func wavelengthControlPreservesWhite() throws {
        var scene = Fixture.field(color: [0.5, 0.3, 0.8])
        scene.sampleWavelengths = true
        let sensor = try Fixture.record(scene)
        let result = try sensor.average(256)
        #expect(maxDeviation(result, [0.5, 0.3, 0.8]) < 0.001)
    }

    @Test func checkAdjacentMedia() throws {
        var scene = Fixture.field()
        let water = scene.register(Substance(.glass, .one, refractiveIndex: 1.333))
        let wall = scene.register(Substance(.glass, .one, exterior: water))
        try scene.validate()
        scene.register(Substance(.plain, .one, exterior: wall))
        #expect(throws: ArgentError.self) { try scene.validate() }
        var opaque = Fixture.field()
        let metal = opaque.register(Substance(.turned, .one, metal: 1))
        opaque.register(Substance(.glass, .one, exterior: metal))
        #expect(throws: ArgentError.self) { try opaque.validate() }
    }

    @Test(.enabled(if: Fixture.available), arguments: [true, false])
    func glassToLiquid(reversed: Bool) throws {
        // 10 mm of glass in direct contact with 30 mm of liquid. The depth
        // budget admits just the direct transmission path, in either direction.
        var scene = Stage()
        let g: Color = [0.83, 0.90, 0.99], w: Color = [0.76, 0.85, 0.92]
        let liquid = scene.register(Substance(.glass, w, refractiveIndex: 1.333))
        let window = scene.register(Substance(.glass, g, refractiveIndex: 1.52))
        let contact = scene.register(Substance(.glass, g, refractiveIndex: 1.52, exterior: liquid))
        scene.square(z: 80, material: window)
        scene.square(z: 70, material: contact, back: true)
        scene.square(z: 40, material: liquid, back: true)
        var lens = Fixture.camera()
        if reversed { lens.eye.z = -100 }
        scene.panels = [
            Panel(
                center: [0, 0, reversed ? 100 : 0], horizontal: [55, 0, 0],
                vertical: [0, reversed ? -55 : 55, 0], radiance: .one)
        ]
        func pass(_ x: Float, _ y: Float) -> Float { 4 * x * y / ((x + y) * (x + y)) }
        let fresnel = pass(1, 1.52) * pass(1.52, 1.333) * pass(1.333, 1)
        let expected = (g * w * w * w) * fresnel
        let film = try Fixture.record(scene, lens, width: 24, height: 19, depth: 3)
        let value = try film.average(256)
        #expect((simd_abs(value - expected) / expected).max() < 0.008)
    }

    @Test(.enabled(if: Fixture.available), arguments: [true, false])
    func reciprocalWindow(split: Bool) throws {
        var scene = try plate(tint: [0.7, 0.96, 0.82])
        let pose = Fixture.camera(gate: 48)
        let size = RenderSize(72, 60)
        let engine = try Engine(splitGlass: split)
        let mapped = try engine.prepare(scene)
        let a = try mapped.camera(pose, size: size, maxBounces: 12)
        a.radianceLimit = 0
        let forward = try a.average(256)
        scene.caustics = nil
        let b = try engine.prepare(scene).camera(pose, size: size, maxBounces: 12)
        b.radianceLimit = 0
        let backward = try b.average(768)
        #expect(mapped.causticBytes == ((33 + 4) * (28 + 4) + (17 + 4) * (14 + 4)) * 16)
        #expect(forward.y > 0.14)
        #expect(forward.x < forward.z && forward.z < forward.y)
        #expect((simd_abs(forward - backward) / backward).max() < 0.04)
    }

    @Test(.enabled(if: Fixture.available))
    func outsideBeamKeepsDirectPanel() throws {
        var scene = try plate(offset: 700)
        scene.caustics?.photons = 8192
        let lens = Fixture.camera(gate: 12)
        let mapped = try Fixture.record(scene, lens, width: 32, height: 24)
        scene.caustics = nil
        let traced = try Fixture.record(scene, lens, width: 32, height: 24)
        let a = try mapped.average(64)
        let b = try traced.average(64)
        #expect(a.min() > 0.16)
        #expect(maxDeviation(a, b) < 0.0001)
    }

    @Test(.enabled(if: Fixture.available))
    func shadowingFromAnotherEmitter() throws {
        var scene = try plate()
        scene.panels.append(Fixture.lamp(distance: 250, width: 310, height: 310, power: .zero))
        scene.caustics?.photons = 1 << 18
        let film = try Fixture.record(scene, Fixture.camera(gate: 42), width: 54, height: 43, depth: 8)
        let value = try film.average(16)
        #expect(value.max() < 0.00001)
    }

    @Test(.enabled(if: Fixture.available))
    func dispersiveWindowAndLens() throws {
        var scene = try plate(number: 56)
        scene.caustics?.photons = 1 << 23
        var pose = Camera(eye: [0, 0, 100], aim: .zero, focalMM: 35, fStop: 8)
        pose.objective = .wide
        pose.filmWidth = 20
        let a = try Fixture.record(scene, pose, width: 52, height: 43, depth: 8)
        let mapped = try a.average(384)
        scene.caustics = nil
        let b = try Fixture.record(scene, pose, width: 52, height: 43, depth: 8)
        let traced = try b.average(1024)
        #expect(traceIsNeutral(mapped))
        #expect((simd_abs(mapped - traced) / traced).max() < 0.075)
    }

    @Test(.enabled(if: Fixture.available))
    func offscreenReturnDoesNotProduceSpike() throws {
        var scene = Stage()
        let wall = scene.register(Substance(.plain, [0.56, 0.55, 0.52], relief: 0, specular: 0))
        let lens = scene.register(Substance(.glass, [0.954, 0.972, 0.995], refractiveIndex: 1.52))
        try scene.place(.plane(width: 420, depth: 420), surface: wall)
        try scene.place(.sphere(radius: 15, segments: 256), surface: lens, at: [0, 28, 0])
        scene.panels = [
            Panel(center: [0, 308, 0], horizontal: [25, 0, 0], vertical: [0, 0, 20], radiance: [95, 95, 95])
        ]
        var pose = Camera(eye: [0, 8, 0], aim: .zero, focalMM: 4, fStop: 0)
        pose.up = [0, 0, -1]
        pose.distortion = 0
        pose.aberration = 0
        let seed: UInt32 = 2197
        scene.caustics = CausticPlane(
            surface: wall, center: .zero, horizontal: [21, 0, 0], vertical: [0, 0, -15.75],
            size: RenderSize(384, 288), photons: 480 * 128 * 96, seed: seed ^ 0x8ad30001)
        let a = try Fixture.record(scene, pose, width: 128, height: 96, depth: 10, seed: seed)
        try a.expose(samples: 32)
        let low = try a.linearRGB()
        scene.caustics?.horizontal = [84, 0, 0]
        scene.caustics?.vertical = [0, 0, -63]
        scene.caustics?.size = RenderSize(1536, 1152)
        scene.caustics?.extendIndirect = false
        let b = try Fixture.record(scene, pose, width: 128, height: 96, depth: 10, seed: seed)
        try b.expose(samples: 32)
        let high = try b.linearRGB()
        let error = zip(low, high).map { length_squared($0 - $1) }.reduce(0, +)
        #expect(sqrt(error / Float(3 * low.count)) < 0.002)
        #expect(low[69 * 128 + 5].max() < 0.35)
    }

    private func traceIsNeutral(_ value: Color) -> Bool {
        value.min() > 0.138 && value.max() / value.min() < 1.08
    }
}
