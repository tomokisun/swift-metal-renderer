import Argent
import Foundation
import Metal
import simd
import Testing

@Suite(.enabled(if: Fixture.available), .serialized)
struct ShutterTests {
    @Test func weightedExposureUsesLinearSamples() throws {
        let a = try Fixture.record(Fixture.field(color: [0.5, 0.25, 0.75]), seed: 19)
        let b = try Fixture.record(Fixture.field(color: [0.25, 0.5, 0.125]), seed: 44)
        a.printSettings.ev = 3
        b.printSettings.ev = -3
        try a.expose(samples: 7)
        try b.expose(samples: 21)
        let before = try b.linearRGB()
        try a.integrate(b)
        let target = Color(0.3125, 0.4375, 0.28125)
        #expect(a.sampleCount == 28)
        #expect(b.sampleCount == 21)
        #expect(try a.linearRGB().allSatisfy { maxDeviation($0, target) < 1e-5 })
        #expect(try b.linearRGB() == before)
        #expect(a.printSettings.ev == 3)
        try a.expose(samples: 7)
        let final = (target * 4 + Color(0.5, 0.25, 0.75)) / 5
        #expect(try a.linearRGB().allSatisfy { maxDeviation($0, final) < 1e-5 })
    }

    @Test func rejectsIncompatibleExposures() throws {
        let a = try Fixture.record(Fixture.field())
        let b = try Fixture.record(Fixture.field())
        let wrong = try Fixture.record(Fixture.field(), width: 8, height: 8)
        try a.expose(samples: 2)
        try wrong.expose(samples: 3)
        #expect(throws: ArgentError.self) { try a.integrate(a) }
        #expect(throws: ArgentError.self) { try a.integrate(wrong) }
        #expect(throws: ArgentError.self) { try a.integrate(b) }
        try b.exposeAdaptively(budget: 64, pilot: 8)
        #expect(throws: ArgentError.self) { try a.integrate(b) }
        try b.track(Fixture.camera(), seed: 121)
        try b.expose(samples: 1)
        #expect(throws: ArgentError.self) { try a.integrate(b) }
        #expect(a.sampleCount == 2)
    }
}
