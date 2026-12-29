import Foundation
import simd
import Testing
import Workshop
@testable import Argent

@Suite(.serialized)
struct GlassScenesTests {
    @Test(arguments: OpticalStudy.allCases, [true, false])
    func generatedInterfaces(_ study: OpticalStudy, lite: Bool) throws {
        let sample = try study.compose(lite: lite)
        try sample.stage.validate()
        try sample.camera.validate()
        let glass = sample.stage.substances.filter { $0.finish == .glass }
        let contacts = glass.filter { $0.exterior != nil }
        #expect(sample.stage.caustics != nil)
        #expect(sample.stage.sampleWavelengths)
        #expect(glass.contains { $0.abbeNumber != nil })
        switch study {
        case .prism, .fluted: #expect(contacts.isEmpty)
        case .water, .tea: #expect(contacts.count == 2)
        case .iced, .melt: #expect(contacts.count == 4)
        }
        if study != .prism {
            #expect(lite ? sample.stage.triangleCount < 310_000 : sample.stage.triangleCount > 280_000)
        }
        try study.framed(sample.camera, aspect: 0.51).validate()
        try study.framed(sample.camera, aspect: 1.73).validate()
        #expect(study.framed(sample.camera, aspect: 1.5) == sample.camera)
        let portrait = study.framed(sample.camera, aspect: 896.0 / 1371.0)
        if study != .melt { #expect(portrait.forward.y < sample.camera.forward.y) }
    }

    @Test(.enabled(if: Fixture.available))
    func previewResetsWavelengthPolicy() throws {
        let paint: Color = [0.58, 0.17, 0.46]
        var stage = Fixture.field(color: paint)
        stage.sampleWavelengths = true
        let camera = Fixture.camera()
        let sensor = try Fixture.record(stage, camera)
        try sensor.track(camera, seed: 1431, referenceWavelength: true)
        let achromatic = try sensor.average(1)
        #expect(maxDeviation(achromatic, paint) < 0.00001)
        try sensor.reset(camera, seed: 1431)
        try sensor.expose(samples: 1)
        let sampled = try sensor.linearRGB()
        #expect(sampled.contains { maxDeviation($0, paint) > 0.6 })
        try sensor.expose(samples: 255)
        let integrated = try sensor.linearRGB().reduce(.zero, +) / Float(sampled.count)
        #expect(maxDeviation(integrated, paint) < 0.001)
    }

    @Test(.enabled(if: Fixture.available))
    func wavelengthDependentDeviation() throws {
        // Compare where the red and blue energy from the same white slit land.
        let engine = try Fixture.gpu.get()
        func separation(dispersion: Bool) throws -> Float {
            var setup = try OpticalStudy.prism.compose(dispersion: dispersion)
            setup.stage.caustics?.size = RenderSize(512, 342)
            setup.stage.caustics?.photons = 1 << 24
            let sensor = try engine.prepare(setup.stage).camera(
                setup.camera, size: RenderSize(240, 160), maxBounces: 12)
            try sensor.expose(samples: 128)
            let result = try sensor.linearRGB()
            var weight = Pair.zero, moment = Pair.zero
            for x in 162..<194 {
                for y in 91..<146 {
                    let color = result[x + y * 240]
                    let excess = Pair(max(0, color.x - 0.35), max(0, color.z - 0.35))
                    weight += excess
                    moment += excess * Float(y)
                }
            }
            #expect(weight.min() > 4)
            let center = moment / weight
            return center.y - center.x
        }
        let spread = try separation(dispersion: true)
        let baseline = try separation(dispersion: false)
        #expect(spread > 2.0)
        #expect(abs(baseline) < 0.6)
    }
}
