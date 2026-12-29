import Foundation
import simd
import Testing
import Metal
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct SensorTests {
    @Test func addingBatchesMatchesSingleExposure() throws {
        var stage = Fixture.field(color: [0.62, 0.73, 0.44], sky: .zero)
        stage.panels = [Fixture.lamp()]
        let sensor = try Fixture.record(stage)
        try sensor.expose(samples: 9)
        try sensor.expose(samples: 1)
        try sensor.expose(samples: 15)
        let segmented = try sensor.linearRGB()
        #expect(sensor.sampleCount == 25)
        try sensor.reset(Fixture.camera())
        #expect(sensor.sampleCount == 0)
        #expect(sensor.gpuSeconds == 0)
        try sensor.expose(samples: 25)
        let joined = try sensor.linearRGB()
        let deviation = zip(segmented, joined).map(maxDeviation).max() ?? .infinity
        #expect(deviation < 0.000002)
        try sensor.reset(Fixture.camera(), seed: 991)
        let newAverage = try sensor.average(25)
        let oldAverage = joined.reduce(.zero, +) / Float(joined.count)
        #expect(maxDeviation(newAverage, oldAverage) < 0.002)
        #expect(try sensor.linearRGB() != joined)
    }

    @Test func rejectsInvalidRequestsWithoutLosingHistory() throws {
        let sensor = try Fixture.record(Fixture.field())
        #expect(throws: ArgentError.self) { try sensor.snapshot() }
        #expect(throws: ArgentError.self) { try sensor.expose(samples: 0) }
        #expect(throws: ArgentError.self) { try sensor.linearRGB() }
        #expect(throws: ArgentError.self) { try sensor.expose(samples: Int.max) }
        try sensor.expose(samples: 3)
        let original = try sensor.linearRGB()
        var wrong = Fixture.camera()
        wrong.aim = wrong.eye
        #expect(throws: ArgentError.self) { try sensor.reset(wrong) }
        #expect(throws: ArgentError.self) { try sensor.reset(Fixture.camera(), duration: -1) }
        #expect(throws: ArgentError.self) { try sensor.focusDistance(at: [-0.5, 0.5]) }
        #expect(throws: ArgentError.self) { try sensor.focusDistance(at: [.infinity, 0]) }
        #expect(throws: ArgentError.self) { try sensor.exposeAdaptively(budget: 128) }
        sensor.printSettings.iso = 70000
        #expect(throws: ArgentError.self) { try sensor.snapshot() }
        #expect(sensor.sampleCount == 3)
        #expect(try sensor.linearRGB() == original)
    }

    @Test func displayTransformIsReversible() throws {
        var stage = Fixture.field(sky: .zero)
        stage.panels = [Fixture.lamp()]
        let sensor = try Fixture.record(stage, width: 33, height: 17)
        try sensor.expose(samples: 13)
        let original = try sensor.linearRGB()
        let reference = try sensor.snapshot()
        let source = try #require(reference.dataProvider?.data)
        sensor.printSettings.ev = 1.8
        sensor.printSettings.iso = 0
        sensor.denoise = false
        let bright = try #require(sensor.snapshot().dataProvider?.data)
        #expect((bright as Data) != (source as Data))
        sensor.printSettings = Exposure()
        sensor.denoise = true
        for channel in Channel.allCases {
            sensor.printSettings.channel = channel
            let image = try sensor.snapshot()
            #expect(image.width == 33 && image.height == 17)
        }
        sensor.printSettings.channel = .photo
        let restored = try #require(sensor.snapshot().dataProvider?.data)
        #expect((restored as Data) == (source as Data))
        #expect(try sensor.linearRGB() == original)
        #expect(sensor.sampleCount == 13)
    }

    @Test(arguments: [(1, 1), (7, 16), (17, 25), (31, 19)])
    func tileRemainders(width: Int, height: Int) throws {
        var scene = Fixture.field(sky: .zero)
        scene.panels = [Fixture.lamp()]
        let sensor = try Fixture.record(scene, width: width, height: height)
        let report = try sensor.exposeAdaptively(budget: 96, pilot: 16)
        #expect(report.bins.reduce(0, +) == width * height)
        #expect(report.minimum >= 16)
        #expect(report.maximum <= 400)
        #expect(abs(report.mean - 80) < 1.01)
        #expect(report.mean <= 80)
        #expect(sensor.sampleCount == Int(report.mean.rounded()))
        let image = try sensor.linearRGB()
        #expect(image.count == width * height)
        #expect(image.allSatisfy { $0.min() > 0 && length_squared($0).isFinite })
        #expect(try sensor.snapshot().width == width)
        #expect(throws: ArgentError.self) { try sensor.expose(samples: 1) }
        try sensor.reset(Fixture.camera())
        try sensor.expose(samples: 1)
        #expect(sensor.sampleCount == 1)
    }

    @Test func pilotDoesNotEnterTheFinalEstimate() throws {
        var scene = Fixture.field(sky: .zero)
        scene.panels = [Fixture.lamp()]
        let sensor = try Fixture.record(scene, width: 5, height: 8)
        let report = try sensor.exposeAdaptively(budget: 57, pilot: 17)
        #expect(report.maximum == 40)
        let adaptive = try sensor.linearRGB()
        try sensor.reset(Fixture.camera())
        try sensor.expose(samples: 40)
        let direct = try sensor.linearRGB()
        let error = zip(adaptive, direct).map(maxDeviation).max() ?? .infinity
        #expect(error < 0.000001)
    }

    @Test func axialFocusAtImageEdge() throws {
        var lens = Fixture.camera(gate: 36)
        lens.distortion = -0.021
        let sensor = try Fixture.record(Fixture.field(), lens, width: 401, height: 211)
        try sensor.expose(samples: 1)
        for uv: Pair in [[0, 0], [0.5, 0.5], [0.93, 0.71], [1, 1]] {
            let focus = try #require(try sensor.focusDistance(at: uv))
            #expect(abs(focus - 100) < 0.15)
        }
    }

    @Test func focusSkipsSky() throws {
        var lens = Fixture.camera()
        lens.aim = [0, 0, 200]
        let sensor = try Fixture.record(Fixture.field(), lens)
        try sensor.expose(samples: 1)
        #expect(try sensor.focusDistance(at: [0.5, 0.5]) == nil)
    }

    @Test func movementIsIntegratedDuringExposure() throws {
        var scene = Stage()
        let white = scene.register(Substance(.plain, .one, specular: 0))
        let black = scene.register(Substance(.plain, .zero, specular: 0))
        scene.square(z: -10, material: black)
        scene.square(z: 0, x: -5, r: 5, material: white)
        scene.ambient = .one
        var left = Fixture.camera()
        left.eye.x = -2
        left.aim.x = -2
        var right = left
        right.eye.x = 2
        right.aim.x = 2
        let sensor = try Fixture.record(scene, left)
        let start = try sensor.average(4)
        try sensor.reset(right)
        let end = try sensor.average(4)
        #expect(start.min() > 0.999)
        #expect(end.max() < 0.001)
        try sensor.reset(left, shutterEnd: right, duration: 1 / 48)
        let blurred = try sensor.average(128)
        #expect(maxDeviation(blurred, Color(repeating: 0.5)) < 0.01)
    }

    @Test func gaussFocusRemainsSharpAtWideAperture() throws {
        var scene = Stage()
        let white = scene.register(Substance(.plain, .one, specular: 0))
        let black = scene.register(Substance(.plain, .zero, specular: 0))
        scene.square(z: -4, material: black)
        scene.square(z: 0, x: -30, r: 30, material: white)
        scene.ambient = .one
        var lens = Fixture.camera(gate: 30)
        lens.fStop = 1.8
        lens.focusMM = 100
        let sensor = try Fixture.record(scene, lens, width: 48, height: 8)
        try sensor.expose(samples: 48)
        let sharp = try sensor.linearRGB()
        lens.focusMM = 155
        try sensor.reset(lens)
        try sensor.expose(samples: 48)
        let soft = try sensor.linearRGB()
        let sharpEdges = sharp.filter { (0.1...0.9).contains($0.x) }.count
        let softEdges = soft.filter { (0.1...0.9).contains($0.x) }.count
        #expect(sharpEdges == 0)
        #expect(softEdges > 60)
    }
}
