import Argent
import Foundation
import simd

extension Fabricator {
    /// A sampled two-parameter patch with centered derivatives. A whole row
    /// may converge to a pole, as on a spoon or a closed grain.
    func grid(
        _ frame: Frame, _ n: Int, _ m: Int, _ surface: ID,
        size: UV, reverse: Bool = false, point: (Float, Float) -> V
    ) {
        var shape = Patch()
        let pitch = n + 1
        for j in 0...m {
            let v = Float(j) / Float(m)
            for i in 0...n {
                let u = Float(i) / Float(n)
                let p = point(u, v)
                shape.sample(frame, p, [0, 0, 1], [u * size.x, v * size.y])
            }
        }
        for j in 0...m {
            for i in 0...n {
                let k = j * pitch + i
                let dx = shape.points[k + (i == n ? 0 : 1)].point - shape.points[k - (i == 0 ? 0 : 1)].point
                let dy = shape.points[k + (j == m ? 0 : pitch)].point - shape.points[k - (j == 0 ? 0 : pitch)].point
                var normal = cross(dx, dy)
                if length_squared(normal) < 1e-16 { normal = frame.z }
                shape.points[k].normal = normalize(normal) * (reverse ? -1 : 1)
                if i < n && j < m {
                    if reverse {
                        shape.quad(k, k + pitch, k + pitch + 1, k + 1)
                    } else {
                        shape.quad(k, k + 1, k + pitch + 1, k + pitch)
                    }
                }
            }
        }
        shape.add(to: &stage, as: surface)
    }

    func spoon() {
        let silver = material(
            .turned, [0.602, 0.567, 0.498], 0.164, 0.993, a: 0.38, wear: 0.66, relief: 0.54, scale: 1.16)
        let basis = Frame.top([-19, 9.43, 57]).spin(-2.5)
        func bowl(_ u: Float, _ v: Float, _ t: Float) -> V {
            let a = cos(π * (1 - u)), b = sin(π * u) * (2 * v - 1)
            let x = a * 19.34, y = b * (12.47 - 1.69 * a)
            let slope = -0.0537 * x - 0.254 * y
            let z = slope + 5.68 * (a * a + b * b) + t
            return [x, y, z]
        }
        for side: Float in [0, 0.67] {
            grid(basis, lite ? 30 : 66, lite ? 18 : 32, silver, size: [38.68, 24.94], reverse: side == 0) {
                bowl($0, $1, side)
            }
        }
        for side: Float in [0, 1] {
            grid(basis, 64, 3, silver, size: [38.68, 0.7], reverse: side == 1) { u, v in
                var p = bowl(u, side, v * 0.67)
                p.y += (side * 2 - 1) * 0.14 * sin(v * π)
                return p
            }
        }
        func handle(_ u: Float, _ t: Float) -> V {
            let x = 16.43 + 87.43 * u
            let halfWidth = 1.86 + 2.43 * pow(0.5 + 0.5 * cos((u - 0.89) * π * 1.87), 2.4) + 1.61 * exp(-u * 16)
            let radius = sqrt(max(0, 1 - pow(max(0, (u - 0.946) / 0.054), 2)))
            let y = cos(t) * halfWidth * radius
            let arc = 3.93 + 4.77 * u + 1.03 * sin(π * u) - 0.0077 * x
            let h = arc - (0.139 + 0.115 * exp(-u * 19)) * y + radius * 0.76 * sin(t)
            return [x, y, h]
        }
        grid(basis, 93, 24, silver, size: [87.43, 13.87], reverse: true) { handle($0, $1 * π * 2) }
    }

    func napkin(at anchor: Frame = Frame()) {
        let linen = material(.fabric, [0.32, 0.293, 0.224], 0.736, wear: 0.31, relief: 1.01, scale: 0.63)
        let stripe = material(.fabric, [0.035, 0.092, 0.133], 0.61, wear: 0.19, relief: 1.16, scale: 0.63)
        let border = material(.fabric, [0.42, 0.393, 0.331], 0.74, wear: 0.43, scale: 0.63)
        let floor = anchor.local(.top([-77.6, 0.1, 7])).spin(14)
        func textile(_ x: Float, _ y: Float) -> V {
            let shift = sin(y * 0.029) * 5.88 + 2.27 * sin(y * 0.011 - x * 0.031)
            let u = x + shift
            let undulation = sin(0.104 * u + 0.47 * cos(y * 0.034)) + 0.25 * sin(0.18 * u - 0.054 * y)
            let wrinkle = sin(0.22 * u - 0.021 * y) * sin(0.045 * u + 0.115 * y)
            let fold = exp(-pow((u + 17.3 + 0.042 * y) / 12.56, 2)) * (3.63 + 1.73 * sin(y * 0.024))
            let tail = exp(-pow((u + 59.14 + 0.11 * y) / 12.7, 2)) * (9.84 + 2.34 * sin(y * 0.027))
            let edge = sin(y * 0.0871) * 0.243 + 0.08 * sin(y * 0.71)
            let px = x + 0.7 * shift + edge
            let h = 2.88 + 1.72 * undulation + 0.33 * wrinkle + fold + tail
            return [px, y, h + 0.042 * sin(x * 1.3 + y * 0.32)]
        }
        let regions: [(Float, Float, ID)] = [
            (-170, -39, linen), (-39, -36.75, stripe), (-36.75, -34.6, linen), (-34.6, -33.65, stripe),
            (-33.65, -30, linen), (-30, -27.55, stripe), (-27.55, -2.8, linen), (-2.8, 0, border),
        ]
        let ny = lite ? 108 : 288
        for (l, r, id) in regions {
            grid(floor, max(3, Int((r - l) * (lite ? 0.5 : 1.4))), ny, id, size: [r - l, 444]) { u, v in
                textile(l + u * (r - l), -175 + v * 444)
            }
        }
        grid(floor, 12, ny, border, size: [6, 444], reverse: true) { u, v in
            let p = textile(0, -175 + v * 444)
            return p + V(1.7 * sin(u * π), 0, (cos(u * π) - 1) * 0.475 * p.z)
        }
        var yarn = Dice(52441)
        for _ in 0..<(lite ? 75 : 238) {
            let y = yarn.value(-138, 163)
            let p = textile(0, y)
            let start = floor.point(p + V(0.97, 0, -0.11 * p.z))
            let end = start + V(yarn.value(0.39, 2.55), yarn.value(-1.21, 0.64), yarn.value(-1.3, 1.67))
            rod(from: start, to: end, radius: yarn.value(0.027, 0.061), material: border, facets: 4)
        }
    }

    func beans() {
        let brown = [
            material(.roast, [0.089, 0.026, 0.009], 0.39, relief: 0.92),
            material(.roast, [0.142, 0.042, 0.013], 0.46),
            material(.roast, [0.064, 0.016, 0.004], 0.34, relief: 0.68),
        ]
        var seed = Dice(54334)
        let locations: [UV] = [
            [77, -51], [88, -58], [88, -40], [102, -45], [119, -32], [61, -88], [110, 26],
        ]
        for (index, p) in locations.enumerated() {
            let r = seed.value(0.88, 1.13)
            let theta = seed.value(0, 360)
            let crease = seed.value(0.24, 0.55)
            let base = Frame.top([p.x, 2.72 * r, p.y]).spin(theta)
            grid(base, lite ? 30 : 52, lite ? 36 : 60, brown[index % 3], size: [11, 21], reverse: true) { u, v in
                let x = cos(π * (1 - u))
                let h = sin(π * u)
                let y = cos(2 * π * v)
                let z = sin(2 * π * v)
                let dx = 5.72 * x + 0.103 * y * h * sin(11 * x)
                let dy = h * y * (3.91 + 0.18 * sin(13 * x + 1.61 * y))
                let wave = crease * sin(3.01 * x) + 0.12 * sin(8 * x)
                let split = exp(-pow((dy - wave) * 3.4, 2))
                let height = h * z * (z < 0 ? 2.72 : 1.91)
                let dent = z > 0 ? h * (split * 1.25 + 0.73 * exp(-pow((dy - wave) * 0.6, 2))) : 0
                return V(dx, dy, height - dent) * r
            }
        }
    }
}
