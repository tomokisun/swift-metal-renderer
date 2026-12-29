import Argent
import Foundation
import simd

private struct Sector {
    let start, end: Float
    let curlA, curlB: Float
    let phase: Float
    let fruit: Mandarin

    func boundary(_ t: Float, _ side: Float) -> Float {
        let a = mix(start, end, t: side)
        let bend = mix(curlA, curlB, t: side)
        return a + bend * sin(t * π) + 0.013 * sin(a * 9.1 + t * 12.4)
    }

    func radii(_ angle: Float) -> UV {
        let early = 3.25 + 0.9 * sin(angle * 4.1 + fruit.phase) + 0.68 * cos(angle * 2.3)
        let late =
            fruit.r * 0.91 + 0.59 * cos(6 * angle - phase) + 0.28 * sin(19.3 * angle) + 0.74 * sin(2 * angle - 0.61)
        return [early, late]
    }

    func xy(_ u: Float, _ v: Float) -> UV {
        let a = boundary(u, v)
        let pair = radii(a)
        let distance = mix(pair.x, pair.y, t: u)
        let delta = abs(v - 0.5) * 2
        let endCurve = (0.25 + 1.52 * u) * pow(delta, 7) * (0.72 + 0.23 * sin(a * 13.1))
        let d = distance - endCurve * u * u + 0.64 * endCurve * (1 - u)
        let inset = 0.23 + 0.129 * cos(0.73 * distance + a) + 0.43 * exp(-14 * u)
        let angle = a + (1 - 2 * v) * inset / max(2, d)
        let position = fruit.chart(angle) * (d / fruit.r)
        let noise = tissueNoise(V(position * 1.23, phase))
        let displacement = UV(0.127, 0.101) * polar(a + phase * 2.41) * sin(u * 24 + v * 3.2)
        let edgeDamage = polar(a) * noise * (0.37 + 0.55 * u * u)
        return position + displacement + edgeDamage + UV(1.25, -0.473) * (1 - u)
    }

    func point(_ u: Float, _ v: Float) -> V {
        let p = xy(u, v)
        let t = length(p)
        let across = (v - 0.5) * t * (end - start)
        let flow = across + 0.099 * cos(t * 1.68 + phase) + 0.23 * sin(0.47 * p.x + 0.42 * p.y)
        // An elongated, warped Voronoi partition forms the cut juice vesicles.
        // Each cell has a different ridge height and an indentation at the seam.
        let q = UV(t * 0.39 + 0.21 * cos(flow * 1.51 + t * 0.9), flow * 0.87 + 0.041 * t + phase)
        let x = Int(floor(q.x)), y = Int(floor(q.y))
        var nearest: Float = 9, next: Float = 9, level: Float = 0, core = UV.zero
        for j in (y - 1)...(y + 1) {
            for i in (x - 1)...(x + 1) {
                let id = UInt64(truncatingIfNeeded: i &* 0x3bbdf71 ^ j &* 0xa370d9ff)
                var seed = Dice((id &+ UInt64(7331 + Int(phase * 388))) &* 0x9e3779b97f4a7c15)
                let delta = q - UV(Float(i) + seed.value(0.08, 0.92), Float(j) + seed.value(0.08, 0.92))
                let d = length_squared(delta)
                if d < nearest {
                    next = nearest
                    nearest = d
                    level = seed.value(0.092, 0.239)
                    core = delta
                } else if d < next {
                    next = d
                }
            }
        }
        let seam = sqrt(next) - sqrt(nearest)
        let lift = 0.64 + 0.36 * min(1, seam * 8)
        let bubble = max(0, 1 - 1.5 * nearest) * level * lift
        let fibers = 0.021 * sin(6.51 * flow + 0.52 * sin(flow * 9.2 - t)) * cos(1.64 * t + core.y)
        let softEdge = min(min(u, 1 - u) * 32, min(v, 1 - v) * 18)
        let raised = 0.139 * min(1, softEdge)
        let crowns = 0.047 * cos(p.x * 0.77 + p.y * 0.36) + 0.053 * sin(p.y * 1.11 + phase)
        let height = 0.062 + raised + bubble + fibers + crowns + 0.057 * sin(π * u)
        return V(p, height)
    }
}

private func mix(_ a: Float, _ b: Float, t: Float) -> Float { a + (b - a) * t }

extension Fabricator {
    func crossSection(_ fruit: Mandarin, _ f: Frame, peel: ID) {
        let white = stage.register(
            Substance(
                .pith, [0.875, 0.738, 0.531], roughness: 0.54, specular: 0.028,
                subsurface: 0.49, scatterMM: 0.24))
        let strand = stage.register(
            Substance(
                .pith, [0.897, 0.759, 0.511], roughness: 0.39, specular: 0.021,
                subsurface: 0.27, scatterMM: 0.18))
        let wet = stage.register(
            Substance(
                .pith, [0.801, 0.473, 0.099], roughness: 0.314, specular: 0.03,
                subsurface: 0.38, scatterMM: 0.39))
        let n = lite ? 152 : 360
        func layer(_ outer: Float, _ inner: Float, _ key: ID, _ height: Float, _ m: Int) {
            var disk = Patch()
            var boundary = [UV]()
            for i in 0..<n { boundary.append(fruit.chart(2 * π * Float(i) / Float(n))) }
            for j in 0...m {
                let t = Float(j) / Float(m)
                let r = outer + t * (inner - outer)
                for i in 0..<n {
                    let w = tissueNoise(V(boundary[i] * 0.74, fruit.phase))
                    let p = boundary[i] * (r + (r > 0.96 && r < 0.999 ? w * 0.009 : 0))
                    let vari = 0.065 * tissueNoise(V(p * 0.98, 1)) + 0.035 * tissueNoise(V(p * 2.67, 4.2))
                    disk.sample(f, V(p, height + vari * r), [0, 0, 1], p, key == peel ? 0 : pow(r, 9) * 0.54)
                }
            }
            for j in 0..<m {
                for i in 0..<n {
                    let k = j * n + i, next = j * n + (i + 1) % n
                    disk.quad(k, next, next + n, k + n)
                }
            }
            disk.add(to: &stage, as: key)
        }
        // Continue the equatorial peel onto the knife plane. Even at a
        // grazing angle there is no open gap into the fruit.
        var edge = Patch()
        for k in 0..<n {
            let a = 2 * π * Float(k) / Float(n)
            let xy = fruit.chart(a)
            let z = 0.065 * tissueNoise(V(xy * 0.98, 1)) + 0.035 * tissueNoise(V(xy * 2.67, 4.2))
            let position = fruit.profile(angle: a, latitude: 0)
            edge.sample(f, position, V(polar(a), 0), xy)
            edge.sample(f, V(xy, 0.040 + z), normalize(V(polar(a), 1)), xy)
        }
        for k in 0..<n {
            let a = k * 2, b = (k + 1) % n * 2
            edge.quad(a, b, b + 1, a + 1)
        }
        edge.add(to: &stage, as: peel)
        layer(1, 0.981, peel, 0.040, 2)
        layer(0.982, 0, white, 0.024, lite ? 8 : 22)
        var rng = Dice(fruit.seed &+ 71737)
        var boundaries = [Float]()
        var curls = [Float]()
        let step = 2 * π / Float(fruit.count)
        for i in 0..<fruit.count {
            boundaries.append(Float(i) * step + rng.value(-0.235, 0.235) * step + fruit.phase)
            curls.append(rng.value(-0.082, 0.082))
        }
        let tones: [V] = [
            [0.716, 0.152, 0.0059], [0.748, 0.176, 0.008], [0.798, 0.171, 0.0038], [0.76, 0.193, 0.0101],
        ]
        for i in boundaries.indices {
            let next = (i + 1) % boundaries.count
            let a = boundaries[i], b = boundaries[next] + (next == 0 ? 2 * π : 0)
            let s = Sector(
                start: a, end: b, curlA: curls[i], curlB: curls[next], phase: rng.value(-4, 4), fruit: fruit)
            let flesh = stage.register(
                Substance(
                    .flesh, tones[i % tones.count], roughness: rng.value(0.225, 0.303),
                    relief: 0.66, specular: 0.029, subsurface: 0.54, scatterMM: 1.11))
            let extent = fruit.r * 0.868 * (b - a)
            grid(f, lite ? 48 : 119, lite ? 24 : 70, flesh, size: [fruit.r * 0.806, extent]) { u, v in s.point(u, v)
            }
            // The white partition is a narrow, irregular ridge between juice segments.
            grid(f, lite ? 24 : 88, 5, i % 4 == 0 ? wet : strand, size: [fruit.r, 0.46]) { u, v in
                let theta = s.boundary(u, 0)
                let r = s.radii(theta)
                let dist = mix(r.x - 0.84, r.y + 0.77, t: u)
                let thickness = 0.22 + 0.11 * sin(4 * π * u + s.phase) + 0.057 * cos(0.93 * dist)
                let delta = (2 * v - 1) * max(0.07, thickness)
                let p =
                    fruit.chart(theta) * (dist / fruit.r) + delta * polar(theta + π / 2) + 0.124
                    * UV(tissueNoise(V(dist, theta, v)), tissueNoise(V(dist * 1.1, theta, tanh(v))))
                let h = 0.13 + 0.173 * sin(π * v) + 0.077 * sin(2.62 * dist + v) + 0.095 * sin(8.1 * u)
                return V(p + UV(1.25, -0.473) * (1 - u), h)
            }
            for _ in 0..<(lite ? 3 : 12) {
                let u = rng.value(0.09, 0.83)
                let side: Float = rng.value() < 0.5 ? 0 : 1
                let center = mix(side, 0.5, t: rng.value(0.12, 0.46))
                let last = min(0.986, u + rng.value(0.054, 0.265))
                let width = rng.value(0.019, 0.047)
                var tip = s.point(u, side)
                for step in 1...5 {
                    let t = Float(step) * 0.2
                    let x = mix(u, last, t: t)
                    let y = mix(side, center, t: t * t * (3 - 2 * t))
                    var point = s.point(x, y)
                    point.z += 0.031 + 0.065 * sin(π * t)
                    rod(
                        from: f.point(tip), to: f.point(point), radius: width * (1 - 0.73 * t), material: wet,
                        facets: 5)
                    tip = point
                }
            }
        }
        // Loose strands in the core, clipped by the knife at slightly different heights.
        for _ in 0..<(lite ? 26 : 107) {
            let a = rng.value(0, 2 * π)
            let reach = rng.value(0.4, 2.94)
            let p = polar(a) * reach + UV(1.25, -0.473)
            let q = polar(a + 0.4) * reach * 0.54 + UV(1.25, -0.473)
            let z = rng.value(0.04, 0.41)
            rod(
                from: f.point(V(p, -0.018)), to: f.point(V(q, z)), radius: rng.value(0.031, 0.104),
                material: strand, facets: 6)
        }
    }

    func leaf(_ f: Frame, length: Float, width: Float, lift: Float, curve: Float, color: V) {
        let green = stage.register(
            Substance(
                .leaf, color, roughness: 0.33, anisotropy: 0.36, relief: 0.93,
                specular: 0.028, transmission: 0.43))
        let vein = material(.peduncle, [0.176, 0.224, 0.039], 0.412)
        func blade(_ u: Float, _ v: Float) -> V {
            let w = 2 * v - 1
            let breadth = width * pow(max(0, sin(π * pow(u, 0.84))), 0.87) * 0.5
            let edge = 1 + 0.012 * sin(113.2 * u + 2 * v) * sin(29 * u)
            let y = breadth * w * edge + curve * (4.83 * u * u + 0.67 * sin(7 * u))
            let t = length * u
            let mid = lift * u + 5.25 * sin(π * u) - 0.71 * sin(6.283 * u)
            let ridge = breadth * (0.27 * abs(w) + 0.138 * curve * w + 0.036 * sin(11.3 * u))
            let sag = 0.66 * sin(14.2 * u + 1.16 * v) * w * w + 0.23 * w * sin(25.6 * u + v)
            let h = mid + ridge + sag + 0.082 * tissueNoise(V(t * 0.52, y * 0.41, 0.8))
            return [t, y, h]
        }
        grid(f, lite ? 64 : 152, lite ? 16 : 50, green, size: [length, width]) { u, v in
            blade(u, v)
        }
        func strand(u1: Float, u2: Float, v2: Float, weight: Float) {
            let n = lite ? 9 : 19
            var start = f.point(blade(u1, 0.5))
            for k in 1...n {
                let t = Float(k) / Float(n)
                let u = mix(u1, u2, t: t)
                let v = mix(0.5, v2, t: t * (1.32 - 0.32 * t))
                let p = f.point(blade(u, v))
                rod(from: start, to: p, radius: max(0.015, weight * (1 - 0.9 * t)), material: vein, facets: 6)
                start = p
            }
        }
        strand(u1: 0, u2: 0.976, v2: 0.5, weight: 0.224)
        if !lite {
            for k in 1...9 {
                let u = 0.088 * Float(k)
                strand(u1: u, u2: u + 0.133, v2: 0.93, weight: 0.051)
                strand(u1: u + 0.025, u2: u + 0.168, v2: 0.06, weight: 0.046)
            }
        }
    }
}
