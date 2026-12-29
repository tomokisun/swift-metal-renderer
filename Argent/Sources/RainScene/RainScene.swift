import Argent
import Foundation
import simd

public struct RainScene {
    public var scene: Stage
    public var camera: Camera
    public var development: Exposure
    public let drops: Int
    public let movingVolumeMM3: Double

    public init(
        weather: Weather = .midnight, seed: UInt64 = 121, density: Double = 1, lite: Bool = false,
        disperse: Bool = false, time: Double? = nil
    ) throws {
        guard (0...2).contains(density) else { throw ArgentError.invalid("雨の密度") }
        var layer = RainField(seed: seed, density: density, lite: lite)
        if let time { layer = try layer.moving(at: time) }
        drops = layer.drops.count
        var panel = Stage()
        movingVolumeMM3 = glaze(layer, scene: &panel, lite: lite, disperse: disperse)
        var city = try City(pane: panel, weather: weather, seed: seed &+ 875821)
        try city.populate(time: Float(time ?? 0))
        scene = city.scene
        camera = Camera(eye: [-12, -10, 314], aim: [0, 0, -4], focalMM: 56, fStop: 3.5, focusMM: 316.1)
        camera.objective = .standard
        camera.blades = 11
        development = Exposure(
            ev: weather == .midnight ? 0.03 : -0.53, iso: 235, halo: 0.065,
            naturalFalloff: 0.52, temperature: 0.02, saturation: 0.986, development: .bayer)
    }
}
