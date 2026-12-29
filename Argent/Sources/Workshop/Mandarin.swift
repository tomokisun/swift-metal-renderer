import Argent
import Foundation
import simd

/// Local Z is the stem axis. The same outline is used for the peel, cut edge
/// and membranes so that the lobes continue over the edge of the section.
struct Mandarin {
    let r: Float
    let h: Float
    let phase: Float
    let count: Int
    let seed: UInt64

    init(radius: Float, aspect: Float, phase: Float, segments: Int, seed: UInt64) {
        self.r = radius
        h = radius * aspect
        self.phase = phase
        count = segments
        self.seed = seed
    }

    func profile(angle a: Float, latitude t: Float) -> V {
        let up = sin(t)
        let width: Float = abs(t) > π * 0.5 - 0.00001 ? 0 : pow(max(0, cos(t)), 0.933)
        let twist = 0.37 * sin(a * 2 + phase) + 0.24 * cos(a * 3 - 0.5 * phase)
        let folds = sin(Float(count) * a + twist + 0.26 * up - phase)
        let seam = pow(max(0, (folds + 1) * 0.5), 4)
        let oval = 0.020 * sin(2 * a + phase) + 0.012 * cos(3 * a - phase + 0.39 * up)
        let bend = 0.008 * cos(5 * a + 2.3 * up - phase) + 0.005 * sin(7 * a - 1.8 * up + phase)
        let ribs = (0.006 + 0.022 * pow(up, 4)) * seam
        let s = r * width * (1 + oval + bend - ribs + 0.023 * up)
        let u = s * cos(a), v = s * sin(a)
        let star = 0.955 + 0.045 * cos(Float(count - 1) * a + phase) * min(1, 0.29 * s)
        let depression: Float =
            up > 0
            ? -0.132 * r * exp(-s * s / (0.065 * r * r)) * star : 0.063 * r * exp(-s * s / (0.052 * r * r)) * star
        let axial = up * h + depression + 0.03 * (u * up + v * 0.51)
        let local = V(u, v, axial) + V(phase * 4.72, phase, -phase * 7.17)
        let uneven = 0.261 * tissueNoise(local * 0.164) + 0.163 * tissueNoise(local * 0.417)
        let grain = uneven + 0.081 * tissueNoise(local * 1.06)
        let unit = V(width * cos(a), width * sin(a), up)
        return V(u, v, axial) + grain * unit
    }

    func chart(_ angle: Float) -> UV {
        let p = profile(angle: angle, latitude: 0)
        return [p.x, p.y]
    }
}

extension Fabricator {
    /// Build a closed fruit or the lower half of one. Place the lowest vertex
    /// against the actual table after applying the tilt to the stem axis.
    func fruit(_ shape: Mandarin, base: Frame, cut: Bool, color: V, dew: Bool = true, leaves: Bool = false) {
        let peel = stage.register(
            Substance(
                .peel, color, roughness: 0.374, relief: 1.26, patina: 0.37,
                specular: 0.043, subsurface: 0.37, scatterMM: 0.47))
        let n = lite ? 152 : 360
        let m = (lite ? 46 : 108) * (cut ? 1 : 2)
        let span: Float = cut ? 0.5 * π : π
        var patch = Patch()
        patch.points.reserveCapacity((m + 1) * n)
        var bottom = Float.greatestFiniteMagnitude
        for j in 0...m {
            let t = Float(j) / Float(m) * span - 0.5 * π
            for i in 0..<n {
                let a = 2 * π * Float(i) / Float(n)
                let point = shape.profile(angle: a, latitude: t)
                bottom = min(bottom, base.point(point).y)
                patch.sample(base, point, [0, 0, 1], [a * shape.r, t * shape.r], abs(sin(t)))
            }
        }
        var f = base
        f.o.y -= bottom
        for i in patch.points.indices { patch.points[i].point.y -= bottom }
        for j in 0...m {
            for i in 0..<n {
                let k = j * n + i
                let prev = j * n + (i + n - 1) % n
                let next = j * n + (i + 1) % n
                let dx = patch.points[next].point - patch.points[prev].point
                let dy = patch.points[min(m, j + 1) * n + i].point - patch.points[max(j - 1, 0) * n + i].point
                var normal = cross(dx, dy)
                if length_squared(normal) < 1e-15 {
                    normal = j == 0 ? -base.z : base.z
                }
                patch.points[k].normal = normalize(normal)
                if j < m { patch.quad(k, next, next + n, k + n) }
            }
        }
        patch.add(to: &stage, as: peel)
        if cut { crossSection(shape, f, peel: peel) } else { crown(shape, f, leaves: leaves) }
        if dew { condensation(shape, f, cut: cut) }
    }

    private func crown(_ shape: Mandarin, _ f: Frame, leaves: Bool) {
        let c = f.lift(shape.profile(angle: 0, latitude: 0.5 * π).z - 0.06)
        let hull = material(.peduncle, [0.195, 0.186, 0.029], 0.62, wear: 0.27)
        let bud = material(.peduncle, [0.079, 0.119, 0.013], 0.63, relief: 1.2)
        let stem = material(.peduncle, [0.053, 0.067, 0.009], 0.64)
        let wood = material(.paper, [0.344, 0.196, 0.071], 0.78)
        var rng = Dice(shape.seed)
        for i in 0..<6 {
            let root = c.spin(Float(i) * 60 + shape.phase * 9 + rng.value(-4, 4))
            let reach = rng.value(3.4, 5.46)
            let curve = rng.value(-0.9, 0.9)
            let cut = rng.value(0.16, 0.65)
            grid(root, 26, 12, i.isMultiple(of: 2) ? bud : hull, size: [reach, 3.1]) { u, v in
                let t = 2 * v - 1
                let l = 0.44 + reach * u
                let width = (1.46 + 0.33 * sin(π * u)) * (1 - u * u)
                let p = l * polar(shape.phase)
                let sag = 0.042 * dot(p, p)
                let z = 0.633 + 0.042 * sin(u * 27) + sag + cut * u * u - 0.22 * t * t + 0.14 * cos(2.1 * t)
                return [l, t * width + curve * u * u, z]
            }
        }
        let height: Float = leaves ? 6.64 : 2.3
        let neck = c.turn(8, around: [1, 0, 0])
        lathe(
            neck,
            [
                [0, -0.1], [2.74, 0.25], [2.15, 0.84], [1.57, 1.54], [1.32, height - 0.19],
                [1.18, height], [0, height],
            ], stem, facets: 36, smooth: true)
        disc(neck.lift(height - 0.01), 1.07, 0.05, wood, bevel: 0.015, facets: 24)
        if leaves {
            leaf(
                neck.lift(height - 1.9).spin(152), length: 51, width: 21, lift: 3.1, curve: -0.7,
                color: [0.041, 0.125, 0.013])
            leaf(
                neck.lift(height - 2.6).spin(211), length: 32, width: 14, lift: -0.4, curve: 0.48,
                color: [0.056, 0.134, 0.016])
        }
    }

    private func condensation(_ fruit: Mandarin, _ frame: Frame, cut: Bool) {
        let water = glass([0.999, 0.9995, 0.9997], ior: 1.333)
        var random = Dice(fruit.seed &+ 28711)
        var positions = [V]()
        var sizes = [Float]()
        for _ in 0..<(cut ? 86 : 241) {
            let a = random.value(0, 2 * π)
            let t = random.value(cut ? -0.57 : -0.38, cut ? -0.09 : 1.08)
            let p = fruit.profile(angle: a, latitude: t)
            let field = 0.53 + 0.21 * cos(a * 4.3 - 2.7 * t) + 0.24 * sin(5.2 * a + 6.31 * t)
            let w = random.value()
            let size = (0.091 + 1.338 * pow(w, 4.6)) * min(1, field + 0.27)
            guard size > (lite ? 0.231 : 0.092), field > 0.32 else { continue }
            if positions.indices.contains(where: { distance(p, positions[$0]) < 1.32 * (size + sizes[$0]) }) {
                continue
            }
            positions.append(p)
            sizes.append(size)
            let x = normalize(
                fruit.profile(angle: a + 0.01, latitude: t) - fruit.profile(angle: a - 0.01, latitude: t))
            let tangent = fruit.profile(angle: a, latitude: t + 0.01) - fruit.profile(angle: a, latitude: t - 0.01)
            let z = normalize(cross(x, tangent))
            let basis = frame.local(Frame(p + z * 0.006, x: x, y: cross(z, x), z: z))
            droplet(basis, water, radius: size, high: random.value(0.48, 0.875))
        }
    }

    func droplet(_ frame: Frame, _ water: ID, radius: Float, high: Float) {
        let h = radius * high
        let globe = (radius * radius + h * h) / (2 * h)
        let angle = acos(1 - h / globe)
        var profile = [UV.zero, UV(radius * 0.96, 0)]
        let steps = lite ? 4 : 7
        for i in 0...steps {
            let a = angle * Float(steps - i) / Float(steps)
            profile.append([globe * sin(a), h - globe * (1 - cos(a)) + h * 0.046])
        }
        lathe(frame, profile, water, facets: lite ? 10 : (radius > 0.47 ? 27 : 14), smooth: true)
    }
}
