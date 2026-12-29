import Argent
import Foundation
import simd

extension Fabricator {
    func pot(_ f: Frame, _ profile: [UV], material: ID, band: Float, frequency: Float = 1) {
        var points = profile
        for _ in 0..<(lite ? 1 : 2) {
            var rounded = [points[0]]
            for i in 1..<points.count {
                let p = points[i - 1], q = points[i]
                rounded.append(0.76 * p + 0.24 * q)
                rounded.append(0.24 * p + 0.76 * q)
            }
            rounded.append(points.last!)
            points = rounded
        }
        func location(_ index: Int, _ angle: Float) -> V {
            let p = points[index]
            let wobble = sin(3 * angle + 0.031 * p.y) * 0.265 + 0.16 * cos(angle * 7 - 0.063 * p.y)
            let r = p.x * (1 + (wobble + 0.119 * sin(p.y * 1.065 + 0.11 * cos(angle))) * 0.016 * frequency)
            let z = p.y + frequency * min(1, p.y * 0.42) * p.x * 0.006 * sin(2 * angle + 0.34 + 0.012 * p.y)
            return V(r * polar(angle), z)
        }
        let n = lite ? 128 : 284
        let step = 2 * π / Float(n)
        let radius = (profile.map(\.x).max() ?? 40) * 0.92
        var m = Patch()
        for i in points.indices {
            for j in 0...n {
                let a = step * Float(j == n ? 0 : j)
                let p = location(i, a)
                var normal: V
                if points[i].x < 0.0001 {
                    normal = V(0, 0, i == 0 ? -1 : 1)
                } else {
                    let a1 = location(i, a + 0.001) - location(i, a - 0.001)
                    let prev = location(i - 1, a)
                    let next = location(i + 1, a)
                    let turn = normalize(p - prev) + normalize(next - p)
                    normal = normalize(cross(a1, turn))
                }
                let top: Float = max(0, 1 - abs(p.z - band) * 0.84)
                let uv = abs(normal.z) > 0.88 ? UV(p.x, p.y) : UV(step * Float(j) * radius, p.z)
                m.sample(f, p, normal, uv, top)
                if i > 0 && j > 0 {
                    let k = m.index - 1
                    m.quad(k - n - 2, k - n - 1, k, k - 1)
                }
            }
        }
        m.add(to: &stage, as: material)
    }

    /// A swept D handle with asymmetric finger clearance, flared at the joints.
    func ear(_ f: Frame, _ s: ID, inset: Float = 0) {
        let profiles: [V] = [
            [39 - inset, 0, 55], [48, 0, 58], [60, 0, 57], [66, 0, 50], [65, 0, 40],
            [59, 0, 30], [49, 0, 23], [38, 0, 22], [34.5 - inset, 0, 24],
        ]
        func center(_ t: Float) -> V {
            let k = min(profiles.count - 2, max(0, Int(floor(t))))
            let w = t - Float(k)
            let a = profiles[max(0, k - 1)], b = profiles[k], c = profiles[k + 1],
                d = profiles[min(profiles.count - 1, k + 2)]
            return b + (c - b) * (w * w * (3 - 2 * w)) + (c - a) * 0.5 * w * (1 - w) * (1 - w) - (d - b) * 0.5 * w
                * w * (1 - w)
        }
        let n = lite ? 48 : 120, m = lite ? 18 : 36
        var shell = Patch()
        for i in 0...n {
            let t = Float(i) * 8 / Float(n), pos = center(t)
            let tangent = normalize(center(t + 0.01) - center(t - 0.01))
            let a = V(0, 1, 0), b = cross(tangent, a)
            let thick = 4.16 + 3.7 * exp(-t * t * 1.11) + 3.82 * exp(-(8 - t) * (8 - t) * 0.96)
            for j in 0...m {
                let u = Float(j) / Float(m) * 2 * π
                let p = pos + (a * (1.33 * cos(u)) + b * sin(u)) * thick
                let n = normalize(a * cos(u) + b * (1.33 * sin(u)))
                shell.sample(f, p, n, [4.8 * u, t * 9.1])
                if j > 0 && i > 0 {
                    let k = shell.index - 1
                    shell.quad(k - m - 2, k - m - 1, k, k - 1)
                }
            }
        }
        shell.add(to: &stage, as: s)
    }

    func service(_ f: Frame, milk: Bool) {
        let stone = material(.glaze, [0.558, 0.498, 0.385], 0.239, wear: 0.62, relief: 0.67, spec: 0.042)
        let blue = material(.glaze, [0.164, 0.219, 0.202], 0.267, wear: 0.51, relief: 1.23, spec: 0.046)
        let clay = material(.terrazzo, [0.319, 0.158, 0.05], 0.74, relief: 1.13)
        let dish: [UV] = [
            [0, 1.36], [36.1, 1.36], [37, 0.03], [42, 0.03], [43.2, 1.65], [55, 3.75],
            [69, 7.46], [79, 12.75], [80.54, 13.91], [80.46, 15.54], [79.22, 16.48], [77.89, 16.11],
            [70.89, 12.52], [59, 8.95], [46, 6.68], [33, 5.69], [31.44, 5.34], [30.17, 4.46], [26.65, 4.28],
            [0, 4.28],
        ]
        pot(f, dish, material: blue, band: 16.34)
        let cup = f.lift(4.28)
        ring(cup, 27.82, 23, 2.19, clay, bevel: 0.51)
        let shape: [UV] = [
            [0, 2.6], [23, 2.6], [27.68, 1.83], [29.6, 2.38], [30.12, 3.96], [31.67, 5.65],
            [34.71, 8.17], [37.37, 12.85], [39.08, 18.32], [40.65, 28.2], [41.66, 41.94], [42.19, 55.31],
            [42.75, 63.6], [43.57, 68], [43.31, 69], [42.39, 69.62], [41.16, 69.5], [40.49, 68.51],
            [40.0, 65.31], [39.52, 59.6], [38.46, 49.91], [37.15, 35.4], [35.32, 22.09], [32.44, 15.18],
            [25.82, 10.14], [17.67, 8.09], [0, 7.29],
        ]
        pot(cup, shape, material: stone, band: 69.49)
        ear(cup.spin(4.72), stone)
        espresso(cup, milk: milk)
    }

    func espresso(_ f: Frame, milk: Bool) {
        let crema = material(milk ? .microfoam : .crema, [0.28, 0.095, 0.031], 0.38, relief: 0.69, spec: 0.026)
        let base = f.lift(59.04)
        lathe(
            base, [[40.36, 1.23], [39.72, 0.94], [39.31, 0.27], [38.67, 0.061], [37.7, 0], [0, 0]], crema,
            facets: lite ? 110 : 300, smooth: true, planarChart: true)
        bubbles(base)
    }
}

extension Workshop {
    public static func coffee(lite: Bool = false, light: Lighting = .window, milk: Bool = true) -> Composition {
        let b = Fabricator(lite: lite)
        let plaster = b.material(.terrazzo, [0.34, 0.311, 0.27], 0.615, wear: 0.28, relief: 0.92, scale: 0.75)
        b.plane(Frame.top([0, 0, 0]), 2400, 2400, plaster)
        b.service(Frame.top([0, 0, 0]), milk: milk)
        b.spoon()
        b.napkin()
        b.beans()
        b.stage.vapor = Vapor(center: [0, 63.5, 0], radius: 36, height: 123, extinction: 0.0071)
        if light == .window || light == .warm {
            b.breakfastLight(sunny: light == .warm)
        } else {
            b.illuminate(light)
        }
        return Composition(
            stage: b.stage,
            camera: Camera(eye: [156, 311, 375], aim: [6, 31, 1], focalMM: 58, fStop: 9, focusMM: 457),
            exposure: Exposure(ev: 0.34, iso: 80))
    }
}
