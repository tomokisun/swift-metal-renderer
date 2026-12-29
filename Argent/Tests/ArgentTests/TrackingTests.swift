import Foundation
import CoreGraphics
import Testing
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct TrackingTests {
    private func bytes(_ sensor: Sensor) throws -> Data {
        let image = try sensor.snapshot()
        return try #require(image.dataProvider?.data) as Data
    }

    @Test func historyDoesNotAlterRadianceOrAdvanceOnRedisplay() throws {
        var stage = Fixture.field(color: [0.44, 0.25, 0.11], sky: .zero)
        stage.panels = [Fixture.lamp()]
        let pose = Fixture.camera(gate: 33)
        let sensor = try Fixture.record(stage, pose, width: 41, height: 19)
        for i in 0..<20 {
            try sensor.track(pose, seed: UInt32(i + 1))
            try sensor.expose(samples: 1)
            _ = try sensor.snapshot()
        }
        let current = try sensor.linearRGB()
        let previous = try bytes(sensor)
        let next = try bytes(sensor)
        #expect(previous == next)
        #expect(sensor.sampleCount == 1)
        try sensor.reset(pose, seed: 20)
        try sensor.expose(samples: 1)
        #expect(try sensor.linearRGB() == current)
        #expect(try bytes(sensor) != previous)
    }

    @Test func disoccludedRedPanelLeavesNoGhost() throws {
        var stage = Stage()
        let red = stage.register(Substance(.plain, [1, 0, 0], specular: 0))
        let blue = stage.register(Substance(.plain, [0, 0, 1], specular: 0))
        stage.ambient = .one
        stage.square(z: -60, r: 60, material: blue)
        stage.square(z: 0, x: -3, r: 3, material: red)
        let a = Camera(eye: [-2, 0, 100], aim: [-2, 0, 0], focalMM: 50, fStop: 0)
        var left = a
        left.filmWidth = 2
        left.aberration = 0
        left.distortion = 0
        var right = left
        right.eye.x = 2
        right.aim.x = 2
        let film = try Fixture.record(stage, left, width: 32, height: 36)
        film.printSettings = Exposure(iso: 0, halo: 0)
        try film.track(left, seed: 1)
        try film.expose(samples: 1)
        let redFrame = try bytes(film)
        try film.track(right, seed: 2)
        try film.expose(samples: 1)
        let blueFrame = try bytes(film)
        #expect(redFrame != blueFrame)
        // Use the same one-sample spatial estimator in both views. Only
        // temporal reuse differs, not the high-sample print reconstruction.
        film.clearTracking()
        try film.track(right, seed: 2)
        try film.expose(samples: 1)
        let isolated = try bytes(film)
        let maxChannelError = zip(isolated, blueFrame).map { abs(Int($0) - Int($1)) }.max() ?? 255
        #expect(maxChannelError == 0)
        let leakedRed = blueFrame.enumerated().filter { $0.offset % 4 == 2 }.map { Int($0.element) }.max()
        #expect(leakedRed == 0)
    }

    @Test func clearHistoryRestoresTheFirstView() throws {
        var stage = Fixture.field(sky: .zero)
        stage.panels = [Fixture.lamp()]
        let pose = Fixture.camera(gate: 25)
        let sensor = try Fixture.record(stage, pose)
        try sensor.track(pose, seed: 17)
        try sensor.expose(samples: 1)
        let first = try bytes(sensor)
        try sensor.track(pose, seed: 18)
        try sensor.expose(samples: 1)
        #expect(try bytes(sensor) != first)
        sensor.clearTracking()
        try sensor.track(pose, seed: 17)
        try sensor.expose(samples: 1)
        #expect(try bytes(sensor) == first)
    }
}
