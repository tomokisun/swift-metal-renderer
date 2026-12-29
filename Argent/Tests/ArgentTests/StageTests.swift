import simd
import Foundation
import Testing
import Workshop
@testable import Argent

struct StageTests {
    @Test(arguments: [
        RenderSize(0, 1), RenderSize(1, 0), RenderSize(-1, -1),
        RenderSize(8192, 8192), RenderSize(Int.max, 2),
    ])
    func imageBounds(_ size: RenderSize) {
        #expect(throws: ArgentError.self) { try size.validate() }
    }

    @Test func emptyOrCollapsedSurface() throws {
        var scene = Stage()
        #expect(throws: ArgentError.self) { try scene.validate() }
        let paint = scene.register(Substance(.plain, .one))
        scene.triangle(.zero, [1, 0, 0], [2, 0, 0], surface: paint)
        #expect(scene.triangleCount == 0)
        scene.append([Corner(.zero, [0, 0, 1])], indices: [0, 0, 0], surface: paint)
        #expect(throws: ArgentError.self) { try scene.validate() }
    }

    @Test func invalidMaterialAndCoordinates() throws {
        var scene = Fixture.field()
        scene.panels = [Fixture.lamp()]
        try scene.validate()
        scene.panels[0].vertical = [1, 0, 0]
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.panels = []
        scene.ambient.x = .nan
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.ambient = .one
        scene.vapor = Vapor(center: .zero, radius: 0, height: 1, extinction: 0.1)
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.vapor = nil
        scene.pour.width = .infinity
        #expect(throws: ArgentError.self) { try scene.validate() }
        scene.pour = Pour()
        scene.register(Substance(.leather, [0.1, 0.1, 0.1], roughness: 1.1))
        #expect(throws: ArgentError.self) { try scene.validate() }
    }

    @Test func layoutMatchesShaderInterface() {
        #expect(MemoryLayout<GPUVertex>.offset(of: \.normal) == 16)
        #expect(MemoryLayout<GPUVertex>.offset(of: \.uv) == 32)
        #expect(MemoryLayout<GPUVertex>.offset(of: \.surface) == 44)
        #expect(MemoryLayout<GPUSubstance>.stride == 80)
        #expect(MemoryLayout<GPUEmitter>.stride == 80)
        #expect(MemoryLayout<GPUEmitter>.offset(of: \.visibility) == 64)
        #expect(MemoryLayout<LensState>.stride == 64)
        #expect(MemoryLayout<ViewUniforms>.offset(of: \.schedule) == 208)
        #expect(MemoryLayout<ViewUniforms>.offset(of: \.flow) == 240)
    }

    @Test func brightnessParameters() throws {
        try Exposure(ev: -20, iso: 6400, halo: 1, temperature: -1).validate()
        #expect(throws: ArgentError.self) { try Exposure(ev: Float.nan).validate() }
        #expect(throws: ArgentError.self) { try Exposure(halo: 1.01).validate() }
        #expect(throws: ArgentError.self) { try Exposure(saturation: -1).validate() }
    }

    @Test func upperRightRayMatchesMetalPinhole() throws {
        var view = Camera(eye: [14, 31, 178], aim: [2, 7, 42], focalMM: 35, fStop: 0)
        view.rollDegrees = 23
        view.distortion = -0.04
        let size = RenderSize(900, 1320)
        let lens = LensState(view, size: size)
        let x = Point(lens.u.x, lens.u.y, lens.u.z)
        let y = Point(lens.v.x, lens.v.y, lens.v.z)
        let gate = (x + y) * (1 + 2 * view.distortion)
        let ray = view.ray(through: [1, 0], aspect: size.aspect)
        #expect(distance(ray, normalize(view.forward + gate)) < 0.000001)
    }

    @Test func impossibleLens() throws {
        var c = Fixture.camera()
        c.up = -c.forward
        #expect(throws: ArgentError.self) { try c.validate() }
        c.up = [0, 1, 0]
        c.focalMM = c.focus
        #expect(throws: ArgentError.self) { try c.validate() }
        c.focalMM = 50
        c.blades = 2
        #expect(throws: ArgentError.self) { try c.validate() }
    }
}

@Suite(.serialized)
struct WorkshopTests {
    @Test(arguments: Shoot.allCases, [false, true])
    func allPresets(shot: Shoot, lite: Bool) throws {
        let scene = shot.compose(lite: lite)
        try scene.stage.validate()
        #expect(scene.stage.triangleCount > 10000)
        #expect(scene.stage.panels.isEmpty == false)
        #expect(
            scene.stage.substances.contains { $0.finish == .glass }
                == (shot.hasFilmGear || shot == .bistro || shot == .citrus))
        #expect((scene.stage.vapor != nil) == shot.hasDrink)
        try scene.exposure.validate()
        for ratio: Float in [0.52, 1, 1.5, 16 / 9] {
            var pose = scene.camera.fitting(aspect: ratio)
            try pose.validate()
            let before = distance(pose.eye, pose.aim)
            pose.orbit(yaw: 0.4, pitch: 0.72)
            try pose.validate()
            let after = distance(pose.eye, pose.aim)
            #expect(abs(before - after) < 0.001)
        }
    }

    @Test(arguments: Lighting.allCases)
    func espressoExcludesMilk(_ light: Lighting) throws {
        let stage = Shoot.morning.compose(light: light, lite: true, milk: false).stage
        try stage.validate()
        let finishes = Set(stage.substances.map(\.finish))
        #expect(finishes.contains(.microfoam) == false)
        #expect(finishes.isSuperset(of: [.crema, .glaze, .glass, .walnut, .turned]))
    }

    @Test(.enabled(if: Fixture.available))
    func vaporIsWorldSpaceAndMoves() throws {
        var scene = Fixture.field(color: [0.08, 0.075, 0.02], sky: .one)
        scene.vapor = Vapor(center: [0, -5, 25], radius: 10, height: 12, extinction: 0.09)
        let lens = Fixture.camera(gate: 66)
        let sensor = try Fixture.record(scene, lens, width: 71, height: 43)
        try sensor.expose(samples: 16)
        let start = try sensor.linearRGB()
        try sensor.reset(lens, time: 0.7)
        try sensor.expose(samples: 16)
        let end = try sensor.linearRGB()
        #expect(zip(start, end).map(maxDeviation).max() ?? 0 > 0.02)
        #expect(maxDeviation(start[0], end[0]) < 0.00001)
    }

    @Test(.enabled(if: Fixture.available), arguments: [true, false])
    func fullCoffeeFrameHasNoHorizontalDropout(lite: Bool) throws {
        let scene = Shoot.porcelain.compose(lite: lite)
        let engine = try Engine(splitGlass: !lite)
        let model = try engine.prepare(scene.stage)
        let film = try model.camera(scene.camera, size: RenderSize(1024, 576), maxBounces: 14)
        try film.expose(samples: 64)
        let reference = try film.linearRGB()
        try film.reset(scene.camera)
        try film.expose(samples: 64)
        let repeated = try film.linearRGB()
        var changed = 0
        var maxRun = 0, run = 0
        for i in repeated.indices {
            let error = maxDeviation(reference[i], repeated[i])
            if error > 0.01 || !error.isFinite {
                changed += 1
                run += 1
                maxRun = max(maxRun, run)
            } else {
                run = 0
            }
        }
        #expect(changed < 50)
        #expect(maxRun < 12)
    }
}
