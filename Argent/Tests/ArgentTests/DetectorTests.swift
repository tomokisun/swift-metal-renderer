import CoreGraphics
import Metal
import Foundation
import Testing
import simd
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct DetectorTests {
    @Test func protectedBlackAndNeutralHighlights() throws {
        for level: Float in [0, 0.06, 0.25, 0.5, 1, 16] {
            let stage = Fixture.field(color: .one, sky: Color(repeating: level))
            let film = try Fixture.record(stage, width: 19, height: 9)
            try film.expose(samples: 2)
            film.printSettings = Exposure(iso: 0, halo: 0, naturalFalloff: 0, development: .bayer)
            let sample = try pixels(film)
            let spread = sample.map { $0.max() - $0.min() }.max() ?? 255
            #expect(spread <= 1)
            if level == 0 { #expect(sample.allSatisfy { $0.max() == 0 }) }
            if level > 1 { #expect(sample.allSatisfy { $0.min() >= 247 }) }
        }
    }

    @Test func samplesAreNotContaminatedByTheBayerProcess() throws {
        let stage = Fixture.field(color: [0.64, 0.36, 0.09])
        let film = try Fixture.record(stage, width: 31, height: 40)
        try film.expose(samples: 5)
        let linear = try film.linearRGB()
        film.printSettings = Exposure(iso: 400, development: .bayer)
        let first = try pixels(film)
        let repeated = try pixels(film)
        #expect(first == repeated)
        film.grainFrame = 12
        #expect(try pixels(film) != first)
        #expect(try film.linearRGB() == linear)
        film.printSettings.iso = 0
        let noiseless = try pixels(film)
        film.grainFrame = 20
        #expect(try pixels(film) == noiseless)
    }

    @Test(arguments: [Float(0), 0.11, 0.42, 1.11]) func neutralSlantedEdge(slope: Float) throws {
        var scene = Stage()
        scene.ambient = .one
        let white = scene.register(Substance(.plain, Color(repeating: 0.8), specular: 0))
        let black = scene.register(Substance(.plain, Color(repeating: 0.008), specular: 0))
        scene.square(z: -5, material: black)
        scene.triangle([-80, -50, 0], [slope * 50 + 0.053, -50, 0], [-slope * 50 + 0.053, 50, 0], surface: white)
        scene.triangle([-80, -50, 0], [-slope * 50 + 0.053, 50, 0], [-80, 50, 0], surface: white)
        let film = try Fixture.record(scene, Fixture.camera(gate: 25), width: 171, height: 113)
        try film.expose(samples: 64)
        film.printSettings = Exposure(iso: 0, halo: 0, naturalFalloff: 0, development: .bayer)
        let image = try pixels(film)
        let spread = image.map { pixel in pixel.max() - pixel.min() }
        let mean = spread.reduce(0, +) / Float(image.count)
        let tail = spread.sorted()[Int(Float(spread.count) * 0.997)]
        print("neutral-edge", slope, mean, tail)
        #expect(mean < 0.6)
        #expect(tail < 36)
        let whiteSide = image[56 * 171 + 2]
        let blackSide = image[56 * 171 + 165]
        #expect(whiteSide.min() > 215)
        #expect(blackSide.max() < 32)
    }

    @Test func viewfinderInterpolatesTheDevelopedFrame() throws {
        var scene = Stage()
        scene.ambient = .one
        let light = scene.register(Substance(.plain, Color(repeating: 0.77), specular: 0))
        let dark = scene.register(Substance(.plain, Color(repeating: 0.03), specular: 0))
        scene.square(z: -1, material: dark)
        scene.square(z: 0, x: -40, r: 40, material: light)
        let film = try Fixture.record(scene, Fixture.camera(gate: 30), width: 32, height: 24)
        film.printSettings = Exposure(iso: 0, halo: 0, naturalFalloff: 0, development: .bayer)
        try film.expose(samples: 8)
        let reference = try pixels(film)
        let buffer = try Fixture.gpu.get().printBuffer(size: RenderSize(96, 72))
        #expect(throws: ArgentError.self) { try film.printFrame(to: buffer) }
        try film.printFrame(to: buffer, scaled: true)
        let result = try Fixture.gpu.get().readImage(buffer)
        let bytes = try #require(result.dataProvider?.data) as Data
        let row = 3 * 12 + 1
        let values = (0..<96).map { Float(bytes[(96 * row + $0) * 4 + 1]) }
        let centers = (0..<32).map { abs(values[3 * $0 + 1] - reference[12 * 32 + $0].y) }
        #expect(centers.max() ?? .infinity <= 1)
        #expect(values[46] > values[47] && values[47] > values[48] && values[48] > values[49])
    }

    private func pixels(_ film: Sensor) throws -> [Color] {
        let frame = try film.snapshot()
        let bytes = try #require(frame.dataProvider?.data) as Data
        return stride(from: 0, to: bytes.count, by: 4).map {
            Color(Float(bytes[$0 + 2]), Float(bytes[$0 + 1]), Float(bytes[$0]))
        }
    }
}
