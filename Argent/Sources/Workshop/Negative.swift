import Argent
import simd
import Foundation

extension Fabricator {
    /// A gently curled unexposed 135 strip. Holes are cut out of the triangle mesh.
    func negative(_ film: Stock) {
        let length: Float = 38 * 4
        let start = V(-70, 0, 55)
        let x = normalize(V(0.792, 0, 0.658))
        let z = V(0, 1, 0)
        let y = cross(z, x)
        func curl(_ s: Float, _ t: Float) -> Float {
            let wave = 0.34 * (1 + cos(s * 0.081))
            return 0.11 + wave + 7.9 * exp(-0.066 * s) + 2.5 * exp((s - length) * 0.1) + 0.00073 * t * t
        }
        func point(_ s: Float, _ t: Float, _ dz: Float = 0) -> V {
            start + x * s + y * t + z * (curl(s, t) + dz)
        }
        func normal(_ s: Float, _ t: Float) -> V {
            normalize(cross(point(s + 0.03, t) - point(s - 0.03, t), point(s, t + 0.03) - point(s, t - 0.03)))
        }
        func corner(_ s: Float, _ t: Float, _ dz: Float = 0) -> Corner {
            Corner(point(s, t, dz), normal(s, t), [s, t])
        }
        func patch(_ m: inout Patch, _ a: Float, _ b: Float, _ c: Float, _ d: Float, _ dz: Float = 0) {
            let k = m.index
            m.points += [corner(a, c, dz), corner(b, c, dz), corner(b, d, dz), corner(a, d, dz)]
            m.quad(k, k + 1, k + 2, k + 3)
        }
        var edge = Patch(), base = Patch(), dark = Patch(), frame = Patch()
        let pitch: Float = 4.75
        for i in 0..<32 {
            let a = Float(i) * pitch, b = a + pitch
            for sign: Float in [-1, 1] {
                let t: Float = sign * 14.94
                patch(&edge, a, b, t - 2.56, t - 0.96)
                patch(&edge, a, b, t + 0.96, t + 2.56)
                patch(&edge, a, a + 0.985, t - 0.96, t + 0.96)
                patch(&edge, b - 0.985, b, t - 0.96, t + 0.96)
            }
            for j in 0..<4 {
                let left = a + Float(j) * pitch / 4
                patch(&base, left, left + pitch / 4, -12.38, 12.38)
            }
        }
        for i in 0..<4 {
            let left = Float(i) * 38
            for j in 0..<40 {
                let x = left + 1 + 0.9 * Float(j)
                patch(&dark, x, x + 0.9, -11.98, 11.98, 0.04)
            }
            // Exposed frame indices and edge codes are printed into a narrow border.
            let station = left + 3.58
            let n = normal(station, 16.77)
            let f = Frame(
                point(station, 16.77, 0.044), x: normalize(point(station + 1, 16.77) - point(station, 16.77)),
                y: normalize(cross(n, x)), z: n)
            type(String(i + 16), f, size: 0.86, film.code, weight: 0.15)
            for j in 0..<16 {
                let u = left + Float(j) * 0.72 + 8.21
                patch(&frame, u, u + (j.isMultiple(of: 3) ? 0.43 : 0.23), -17.24, -16.48, 0.041)
            }
        }
        edge.add(to: &stage, as: film.leader)
        base.add(to: &stage, as: film.leader)
        dark.add(to: &stage, as: film.emulsion)
        frame.add(to: &stage, as: film.code)
    }
}
