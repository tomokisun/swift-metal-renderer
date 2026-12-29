import Argent
import Foundation
import simd

extension Workshop {
    /// A wider, shallow café cup with a bright porcelain glaze.
    public static func bistro(lite: Bool = false, light: Lighting = .window, milk: Bool = true) -> Composition {
        let b = Fabricator(lite: lite)
        let oak = b.material(.walnut, [0.119, 0.042, 0.014], 0.427, wear: 0.74, relief: 1.13, scale: 0.78)
        let gap = b.material(.plain, [0.024, 0.006, 0.001], 0.81)
        b.plane(.top([0, -4, 0]), 4000, 4000, gap)
        let planks = Frame.top([4, -3, 7]).spin(61)
        for i in -6...6 {
            let place = planks.at(0, Float(i) * 133.58)
            b.plank(place, material: oak, index: i)
        }
        b.bistroPorcelain(milk: milk)
        b.spoon()
        b.tumbler(.top([90, 0, -121]))
        b.napkin(at: Frame([-74, 0.1, -10]).yawed(-18))
        b.sugar(at: .top([-101, 0.018, -54]).spin(-72))
        b.stage.vapor = Vapor(center: [0, 57, 0], radius: 39, height: 112, extinction: 0.0036)
        if light == .window {
            b.stage.ambient = [0.017, 0.015, 0.011]
            b.softbox([-357, 351, -246], [0, 46, 6], 306, 431, [8.47, 9.21, 9.88], grid: [2, 3], feather: 0.022)
            b.softbox([-267, 84, 251], [0, 19, 0], 205, 297, [1.74, 1.37, 1.06], feather: 0.47)
            b.softbox([233, 120, 375], [0, 31, 6], 122, 302, [0.56, 0.45, 0.34], feather: 0.41)
            b.softbox([-76, 449, 31], [0, 0, 0], 266, 263, [1.09, 1.013, 0.96], feather: 0.58)
        } else {
            b.illuminate(light)
        }
        var pose = Camera(eye: [74, 241, 247], aim: [2, 33, 6], focalMM: 47, fStop: 5.6, focusMM: 314)
        pose.rollDegrees = -4.1
        return Composition(
            stage: b.stage, camera: pose,
            exposure: Exposure(ev: 0.16, iso: 280, halo: 0.021, temperature: 0.049, development: .bayer))
    }
}

extension Fabricator {
    /// Restrict the bounding boxes of long boards. A fan from the center to
    /// rounded corners makes many thin triangles overlap every shadow ray.
    fileprivate func plank(_ f: Frame, material: ID, index: Int) {
        let half: Float = 66.71
        let bevel: Float = 0.48
        let n = 32
        let count = lite ? 3 : 6
        var profile = [(UV, UV)]()
        profile.append(([-half, -2.99], [-1, 0]))
        for sign: Float in [-1, 1] {
            for i in 0...count {
                let turn = sign < 0 ? (count - i) : i
                let angle = sign * 0.5 * π * Float(turn) / Float(count)
                let normal = UV(sin(angle), cos(angle))
                let p = UV(sign * (half - bevel), 3 - bevel) + bevel * normal
                profile.append((p, normal))
            }
        }
        profile.append(([half, -2.99], [1, 0]))
        var patch = Patch()
        let offset = UV(Float(index) * 142.3, Float(index) * 67.4)
        for (j, pair) in profile.enumerated() {
            let (v, normal) = pair
            for i in 0...n {
                let x = -1248 + 2496 * Float(i) / Float(n)
                let k = patch.index
                patch.sample(f, [x, v.x, v.y], [0, normal.x, normal.y], UV(x, v.x) + offset)
                if i > 0 && j > 0 { patch.quad(k - n - 2, k - n - 1, k, k - 1) }
            }
        }
        patch.add(to: &stage, as: material)
    }

    func bistroPorcelain(milk: Bool) {
        let white = stage.register(
            Substance(
                .porcelain, [0.845, 0.826, 0.776], roughness: 0.139, relief: 0.457,
                patina: 0.081, specular: 0.042, subsurface: 0.32, scatterMM: 0.32))
        let foot = material(.porcelain, [0.531, 0.492, 0.438], 0.412)
        let dish: [UV] = [
            [0, 1.36], [36.1, 1.36], [37, 0.03], [42, 0.03], [43.2, 1.65], [55, 3.75],
            [69, 7.46], [79, 12.75], [80.54, 13.91], [80.46, 15.54], [79.22, 16.48], [77.89, 16.11],
            [70.89, 12.52], [59, 8.95], [46, 6.68], [33, 5.69], [31.44, 5.34], [30.17, 4.46], [26.65, 4.28],
            [0, 4.28],
        ]
        let base = Frame.top(.zero)
        pot(base, dish, material: white, band: 16.2, frequency: 0.14)
        let cup = base.lift(4.32)
        ring(cup, 26.6, 22.2, 2.04, foot, bevel: 0.45)
        let profile: [UV] = [
            [0, 3.86], [21.3, 3.86], [25, 1.31], [26.9, 1.86], [28.5, 4.46],
            [33.47, 7.9], [37.89, 13.72], [41.61, 21.65], [44.49, 31.03], [46.09, 42.24],
            [47.08, 51.01], [47.68, 56.8], [47.1, 58.3], [45.76, 58.99], [44.29, 58.5],
            [43.79, 57.4], [43.12, 53.76], [41.17, 43.94], [38.76, 34.66], [35.17, 25.34],
            [29.41, 17.23], [19.11, 11.13], [10.09, 9.18], [0, 8.4],
        ]
        pot(cup, profile, material: white, band: 58.46, frequency: 0.229)
        var grip = cup.at(3.96, 0, -0.43).spin(1.3)
        grip.z *= 0.83
        ear(grip, white, inset: 3.58)
        var foam = cup.lift(52.74)
        let scale: Float = 1.087
        foam.x *= scale
        foam.y *= scale
        foam.z *= scale
        espresso(foam.lift(-59.04), milk: milk)
    }

    func tumbler(_ f: Frame) {
        let glass = glass([0.966, 0.991, 0.973], ior: 1.52)
        let water = stage.register(
            Substance(.glass, [0.997, 0.9997, 0.9999], roughness: 0, refractiveIndex: 1.333))
        let shape: [UV] = [
            [0, 1.21], [24, 1.21], [27.6, 0.08], [28.71, 0.05], [29.53, 1.36],
            [30.02, 6.1], [33.82, 85.07], [33.62, 85.96], [33.06, 86.31], [32.38, 86.04],
            [32.15, 85.31], [28.03, 8.42], [27.27, 6.41], [24.38, 5.86], [0, 5.86],
        ]
        lathe(f, shape, glass, facets: lite ? 106 : 200, smooth: true)
        let liquid: [UV] = [
            [0, 6.04], [24.24, 6.04], [27.11, 6.64], [27.99, 8.65], [30.92, 64.83],
            [30.31, 64.41], [29.14, 64.08], [27.66, 64.03], [0, 64.03],
        ]
        lathe(f, liquid, water, facets: lite ? 106 : 200, smooth: true)
    }

    func sugar(at f: Frame) {
        let kraft = material(.paper, [0.627, 0.467, 0.271], 0.58, wear: 0.16, relief: 1.21)
        let ink = material(.ink, [0.091, 0.043, 0.018], 0.49)
        func parcel(_ u: Float, _ v: Float, _ h: Float) -> V {
            let envelope = pow(max(0, sin(π * u)), 0.41) * pow(max(0, sin(π * v)), 0.64)
            let pinch = abs(u - 0.5) > 0.43 || abs(v - 0.5) > 0.413
            let crimp = pinch ? 0.21 * sin(v * 116.2) : 0
            let base = 0.28 + 0.72 * cos(π * u + 0.45 * v) + 1.31 * pow(2 * v - 1, 2)
            let bump = 1.71 + 0.23 * sin(u * 27.4 + v * 7.9)
            return [(u - 0.5) * 65, (v - 0.5) * 28, 2.96 + base + crimp + h * bump * envelope]
        }
        var lowest = Float.infinity
        for y in 0...46 {
            for x in 0...57 {
                lowest = min(lowest, parcel(Float(x) / 57, Float(y) / 46, -1).z)
            }
        }
        let wrapper = f.lift(-lowest)
        for h: Float in [-1, 1] {
            grid(wrapper, 57, 46, kraft, size: [65, 28], reverse: h < 0) { u, v in parcel(u, v, h) }
        }
        type("SUCRE", wrapper, size: 4.91, ink, weight: 0.137, tracking: 0.38) { uv in
            parcel(0.5 + uv.x / 65, 0.5 + uv.y / 28, 1).z + 0.035
        }
    }
}
