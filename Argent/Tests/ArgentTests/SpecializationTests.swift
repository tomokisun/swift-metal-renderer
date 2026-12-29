import Metal
import Testing
import simd
@testable import Argent

@Suite(.enabled(if: Fixture.available), .serialized)
struct SpecializationTests {
    @Test(arguments: [true, false])
    func cameraAndUniversalVariantsAgree(splitGlass: Bool) throws {
        let engine = try Engine(splitGlass: splitGlass)
        var stage = Fixture.field(color: [0.364, 0.025, 0.103], sky: [0.052, 0.069, 0.089])
        let optics = stage.register(
            Substance(.glass, [0.913, 0.972, 0.995], refractiveIndex: 1.58, coatingNM: 119))
        try stage.place(.sphere(radius: 6, segments: 64), surface: optics, at: [-4, 0, 9])
        let brass = stage.register(
            Substance(.turned, [0.57, 0.31, 0.113], roughness: 0.25, metal: 0.87, patina: 0.29))
        try stage.place(.box(size: [11, 13, 7], bevel: 0.62), surface: brass, at: [8, 1, 4])
        stage.panels = [Fixture.lamp(offset: 10)]
        let small = try engine.prepare(stage)
        // Unreferenced advanced finish forces the general program without
        // changing any triangle, material index or camera sample.
        stage.register(Substance(.leaf, .one, transmission: 0.23))
        let general = try engine.prepare(stage)
        #expect(small.mechanicalOnly)
        #expect(general.mechanicalOnly == false)
        let pose = Fixture.camera(gate: 32)
        let size = RenderSize(144, 97)
        let a = try small.camera(pose, size: size)
        let b = try general.camera(pose, size: size)
        // Reuse the same sensors to catch non-deterministic changes in
        // either branch without allowing larger errors on validation builds.
        for _ in 0..<4 {
            try a.reset(pose)
            try b.reset(pose)
            try a.expose(samples: 32)
            try b.expose(samples: 32)
            let x = try a.linearRGB()
            let y = try b.linearRGB()
            let diff = zip(x, y).map { length_squared($0 - $1) }
            let rmse = sqrt(diff.reduce(0, +) / Float(3 * x.count))
            #expect(rmse < 0.00001)
        }
    }

    @Test func advancedFeaturesAreNeverRemoved() throws {
        let engine = try Fixture.gpu.get()
        var stage = Fixture.field()
        stage.vapor = Vapor(center: .zero, radius: 2, height: 20, extinction: 0.05)
        #expect(try engine.prepare(stage).mechanicalOnly == false)
        stage.vapor = nil
        stage.register(Substance(.plain, .one, subsurface: 0.25, scatterMM: 0.2))
        #expect(try engine.prepare(stage).mechanicalOnly == false)
    }
}
