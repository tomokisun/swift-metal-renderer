import MetalRenderer
import simd
import Foundation

// A field of intersecting ridgelines. Fine erosion follows the warped drainage
// directions instead of applying isotropic white noise to a cone.
private enum Massif {
    static func elevation(_ x: Float, _ z: Float) -> Float {
        let p = V2(x, z)
        let region = Noise.fractal(p * 0.00038 + 27.3, octaves: 4)
        let q = p - V2(365, -90)
        let fade = smooth(0, 1800, length(q))
        let warp = V2(Noise.fractal(p * 0.00094 + 9.37), Noise.fractal(p * 0.00085 + 68.6))
        let w = q + warp * (128 + 226 * fade)
        let u = w.x, v = w.y
        let face = max(0.88 * u - 0.50 * v, -0.85 * u - 0.35 * v, 0.45 * u + 0.84 * v, -0.71 * u + 0.54 * v)
        let summit = 3725 - 1.05 * face
        let west = 2730 - length((w - V2(-1330, 345)) * V2(0.57, 0.93))
        let east = 2800 - length((w - V2(1400, -720)) * V2(0.71, 0.97))
        let toe = 2360 - length((w - V2(525, 1520)) * V2(1.28, 0.76))
        let far = smooth(2400, 6700, length(p)) * (1 - smooth(600, 4500, z))
        let base = 610 + 1430 * far + (1180 + 700 * far) * region - 420 * smooth(1900, 6200, x)
        let ridges = max(max(summit, west), max(east, toe), base)
        var t = V2(u * 0.0019, v * 0.00091) + warp * 0.25 + 8.42
        var fracturing: Float = 0, weight: Float = 1
        var amplitude: Float = 169 + 52 * fade
        for _ in 0..<7 {
            let ridge = 1 - abs(Noise.value(t))
            let r = ridge * ridge * weight
            fracturing += (r - 0.49) * amplitude
            weight = min(1, 0.29 + 1.55 * r)
            amplitude *= 0.485
            t = Noise.rotated(t) * 2.09 + 2.13
        }
        return ridges + fracturing * (0.76 + 0.24 * smooth(10, 950, length(q)))
    }
}

func makeAlpine(_ renderer: MeshLoader, fast: Bool) throws -> World {
    let resolution = fast ? 416 : 832
    let mountain = Mesh.heightField(
        center: [0, -1000], size: [29000, 26000],
        columns: resolution, rows: resolution, concentration: 2.7,
        erosion: TerrainErosion(iterations: fast ? 1 : 3, incision: 0.32, talus: 2.4),
        height: Massif.elevation)
    let model = try renderer.makeModel(mesh: mountain, material: Material(.alpine))
    var scene = Scene(
        models: [model], sun: Sun(azimuth: 69, elevation: 5.1, shadowCenter: [0, 2200, 0], shadowRadius: 6600),
        clouds: CloudLayer(
            base: 1440, thickness: 950, coverage: 0.79, density: 1.67, wind: [9, -4], cellFrequency: 2.05,
            shape: .stratiform),
        haze: 0.000028, exposure: -0.09)
    scene.atmosphere = Atmosphere(rayleigh: 1.02, aerosols: 1.4, ozone: 1.55)
    return World(
        scene: scene,
        camera: Camera(
            position: [0, 2790, 5110], target: [0, 2800, 0], fieldOfView: 44,
            near: 1, far: 65000))
}
