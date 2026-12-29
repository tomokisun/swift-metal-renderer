import Foundation
import Testing
import simd
import MetalRenderer

struct HazeColorTests {
    let renderer: Renderer
    let camera = Camera(position: [0, 2, 0], target: [0, 1.6, -10])

    init() throws { renderer = try Renderer(quality: .fast) }

    private func pixels(haze: Float, color: HazeColor?, sun: Sun = Sun(azimuth: 180, elevation: 50)) throws -> [UInt8] {
        let ground = try renderer.makeModel(
            mesh: .box(size: [4000, 1, 4000]), material: Material(color: [0.3, 0.3, 0.3]))
        var scene = Scene(models: [ground], sun: sun, haze: haze)
        scene.hazeColor = color
        let image = try renderer.snapshot(scene, camera: camera, width: 96, height: 96)
        return Array(try #require(image.dataProvider?.data) as Data)
    }

    @Test func clearAirIgnoresTheColor() throws {
        let vivid = HazeColor(awayFromSun: [4, 0, 0], towardSun: [0, 4, 0])
        #expect(try pixels(haze: 0, color: nil) == pixels(haze: 0, color: vivid))
    }

    @Test func thickDefaultHazeKeepsItsNoonHorizon() throws {
        let noon = HazeColor(awayFromSun: [0.54, 0.68, 0.86], towardSun: [1.13, 1.28, 1.42])
        let expected = try pixels(haze: 100, color: noon), actual = try pixels(haze: 100, color: nil)
        #expect(zip(expected, actual).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    }

    @Test func distantGroundTakesTheColorOfItsSideOfTheSky() throws {
        let color = HazeColor(awayFromSun: [0, 0, 0.6], towardSun: [0.6, 0, 0])
        let facing = try pixels(haze: 100, color: color, sun: Sun(azimuth: 180, elevation: 5))
        let opposite = try pixels(haze: 100, color: color, sun: Sun(azimuth: 0, elevation: 5))
        let ground = (70 * 96 + 48) * 4
        #expect(facing[ground + 2] > 2 * facing[ground])
        #expect(opposite[ground] > 2 * opposite[ground + 2])
    }

    @Test func rejectsNegativeAndInfiniteColors() throws {
        #expect(throws: RenderError.invalidLights) {
            try pixels(haze: 0.1, color: HazeColor(awayFromSun: [-1, 0, 0], towardSun: .zero))
        }
        #expect(throws: RenderError.invalidLights) {
            try pixels(haze: 0.1, color: HazeColor(awayFromSun: .zero, towardSun: [.infinity, 0, 0]))
        }
    }
}
