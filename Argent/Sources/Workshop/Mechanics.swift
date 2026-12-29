import Argent
import simd
import Foundation

extension Fabricator {
    /// Cut individual longitudinal flutes between chamfers rather than drawing
    /// grooves in a texture. A bevel on the ridge carries the specular line.
    func flutes(
        _ f: Frame, _ radius: Float, _ height: Float, count: Int, cut: Float, surface: ID,
        sector: Float = 360, start: Float = 0
    ) {
        var m = Patch()
        let pitch = rad(sector) / Float(count)
        let d = min(cut * 0.93, height * 0.19)
        let profile: [UV] = [[0, 0], [0.32, 1], [0.64, 1], [0.97, 0]]
        for i in 0..<count {
            for j in 0..<(profile.count - 1) {
                let a = profile[j], b = profile[j + 1]
                let t = rad(start) + Float(i) * pitch
                let da = direction(t + a.x * pitch), db = direction(t + b.x * pitch)
                let values = [
                    (Float.zero, Float.zero), (d, Float(1)), (height - d, Float(1)), (height, Float.zero),
                ]
                for layer in 0..<3 {
                    let first = m.index
                    var points = [V]()
                    let up = V(0, 0, 1)
                    for k in [layer, layer + 1] {
                        let (z0, amp) = values[k]
                        points.append(da * (radius - cut + amp * cut * a.y) + up * z0)
                        points.append(db * (radius - cut + amp * cut * b.y) + up * z0)
                    }
                    let face = normalize(cross(points[1] - points[0], points[2] - points[0]))
                    for k in 0..<4 {
                        let p = points[k]
                        let arc = radius * (t + (k % 2 == 0 ? a.x : b.x) * pitch)
                        let wear: Float = k % 2 == 0 ? a.y : b.y
                        m.sample(f, p, face, [arc, p.z], wear)
                    }
                    m.quad(first, first + 1, first + 3, first + 2)
                }
            }
        }
        m.add(to: &stage, as: surface)
    }

    func ridgedRing(
        _ f: Frame, radius r: Float, hole: Float, height h: Float, count: Int,
        depth: Float, metal: ID
    ) {
        ring(f, r - depth + 0.012, hole, h, metal, bevel: min(h * 0.16, 0.16))
        flutes(f, r, h, count: count, cut: depth, surface: metal)
    }

    /// Alternating pyramid knurl. The peaks lie on the outer cylinder.
    func knurl(_ f: Frame, radius: Float, h: Float, columns: Int, rows: Int, depth: Float, surface: ID) {
        var mesh = Patch()
        let angle = 2 * π / Float(columns)
        func p(_ i: Int, _ j: Int) -> V {
            let low = (i + j).isMultiple(of: 2)
            let u = Float(j) / Float(rows)
            let r = low || j == 0 || j == rows ? radius - depth : radius
            return direction(Float(i % columns) * angle) * r + V(0, 0, h * u)
        }
        for j in 0..<rows {
            for i in 0..<columns {
                let points = [p(i, j), p(i + 1, j), p(i + 1, j + 1), p(i, j + 1)]
                let peak = (i + j).isMultiple(of: 2) ? 0 : 1
                let start = mesh.index
                let center = (points[0] + points[1] + points[2] + points[3]) * 0.25
                for k in 0...3 {
                    let a = points[k], b = points[(k + 1) % 4]
                    let n = normalize(cross(b - a, center - a))
                    for (l, v) in [a, b, center].enumerated() {
                        let u = radius * Float(i) * angle + length(v - a)
                        mesh.sample(f, v, n, [u, v.z], l == 2 ? 0.3 : Float((k + l + peak) % 2))
                    }
                    mesh.face(start + k * 3, start + k * 3 + 1, start + k * 3 + 2)
                }
            }
        }
        mesh.add(to: &stage, as: surface)
    }

    func fastener(_ f: Frame, r: Float, head: ID, slot: ID, angle: Float = 0, philips: Bool = false) {
        ring(f, r * 1.14, r * 0.85, 0.10, slot, bevel: 0.035, facets: 24)
        disc(f.lift(0.008), r, 0.19, head, bevel: 0.08, facets: 32)
        let basis = f.lift(0.205).spin(angle)
        lines(basis, [[[-r * 0.84, 0], [r * 0.84, 0]]], thickness: r * 0.21, slot)
        if philips { lines(basis.lift(0.005), [[[0, -r * 0.68], [0, r * 0.68]]], thickness: r * 0.21, slot) }
    }

    func lensElement(_ f: Frame, aperture r: Float, front: Float, back: Float, thickness: Float, material s: ID) {
        let bands = lite ? 10 : 24
        func sag(_ t: Float, _ radius: Float) -> Float {
            if radius == 0 { return 0 }
            let a = abs(radius)
            return copysign(a - sqrt(max(0, a * a - t * t)), radius)
        }
        var shape = [UV]()
        for j in 0...bands {
            let d = r * Float(j) / Float(bands)
            shape.append([d, sag(d, back)])
        }
        precondition(thickness - sag(r, front) > shape.last!.y)
        for j in (0...bands).reversed() {
            let d = r * Float(j) / Float(bands)
            shape.append([d, thickness - sag(d, front)])
        }
        lathe(f, shape, s, facets: lite ? 88 : 208, smooth: false)
    }

    func stud(_ f: Frame, radius: Float, _ s: ID) {
        var profile = [UV(0, 0)]
        for i in 0...7 {
            let a = Float(i) * π / 14
            profile.append([i == 7 ? 0 : radius * cos(a), 0.36 * radius * sin(a)])
        }
        lathe(f, profile, s, facets: 28, smooth: true)
    }
}

/// Silver halide era fittings, with physically separate substrate and ink.
struct Kit {
    let alloy, steel, chrome, satin, silver, bright, black, body, enamel, bore, grip, ebonite, graphite, optic: ID
    let ivory, charcoal, amber, red, green, brass, brassDark, blueGlass, lensGreen, lensBlue, prism, seam: ID
    init(_ b: Fabricator) {
        alloy = b.material(
            .turned, [0.6, 0.575, 0.515], 0.346, 0.83, a: 0.56, wear: 0.45, relief: 1.37, scale: 0.86)
        steel = b.material(.turned, [0.284, 0.287, 0.285], 0.28, 0.87, a: 0.46, wear: 0.65)
        bright = b.material(.turned, [0.76, 0.745, 0.7], 0.197, 0.99, a: 0.35, wear: 0.26)
        chrome = b.material(.turned, [0.647, 0.646, 0.618], 0.122, 0.997, a: 0.24, wear: 0.24, relief: 0.28)
        satin = b.material(.turned, [0.47, 0.465, 0.442], 0.376, 0.84, a: 0.35, wear: 0.61)
        silver = b.material(.turned, [0.76, 0.735, 0.693], 0.32, 0.755, a: 0.41, wear: 0.27)
        black = b.material(.blackened, [0.0088, 0.0098, 0.011], 0.36, 0.16, wear: 0.28)
        body = b.material(.leather, [0.016, 0.016, 0.015], 0.61, 0, wear: 0.21, relief: 1.21, scale: 0.89)
        enamel = b.material(.enamel, [0.015, 0.016, 0.017], 0.262, 0.24, wear: 0.56)
        bore = b.material(.plain, [0.0027, 0.0032, 0.004], 0.65, spec: 0.013)
        grip = b.material(.rubber, [0.0125, 0.013, 0.0145], 0.51, 0, wear: 0.16, relief: 0.85)
        ebonite = b.material(.enamel, [0.019, 0.020, 0.021], 0.32, 0.05, wear: 0.35)
        graphite = b.material(.turned, [0.064, 0.066, 0.064], 0.346, 0.86, a: 0.58, wear: 0.41)
        optic = b.material(.blackened, [0.0061, 0.0066, 0.007], 0.335, 0.39, wear: 0.12)
        ivory = b.material(.ink, [0.79, 0.748, 0.65], 0.48)
        charcoal = b.material(.ink, [0.004, 0.0042, 0.0048], 0.49)
        amber = b.material(.ink, [0.97, 0.381, 0.079], 0.42)
        red = b.material(.enamel, [0.64, 0.021, 0.006], 0.285)
        green = b.material(.ink, [0.16, 0.572, 0.42], 0.5)
        brass = b.material(.turned, [0.824, 0.492, 0.146], 0.237, 0.964, a: 0.42, wear: 0.49)
        brassDark = b.material(.turned, [0.421, 0.214, 0.076], 0.362, 0.914, a: 0.73, wear: 0.71)
        blueGlass = b.glass([0.26, 0.37, 0.419], ior: 1.47, coating: 294)
        lensGreen = b.glass([0.776, 0.923, 0.865], ior: 1.62, coating: 320)
        lensBlue = b.glass([0.917, 0.935, 0.989], ior: 1.76, coating: 126)
        prism = b.glass([0.706, 0.8, 0.764], ior: 1.59, coating: 82)
        seam = b.material(.plain, [0.003, 0.0026, 0.0023], 0.65, spec: 0.004)
    }
}
