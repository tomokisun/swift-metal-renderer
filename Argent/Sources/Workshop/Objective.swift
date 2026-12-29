import Argent
import Foundation
import simd

extension Fabricator {
    /// A 40 mm prime with a bayonet, two control rings, a threaded filter
    /// receptacle, a ten-leaf stop and three separated optical elements.
    func objective(_ base: Frame, _ k: Kit, opening: Float = 0.48) {
        let f = base
        disc(f, 29.75, 1.96, k.steel, bevel: 0.31)
        ring(f.lift(1.86), 29.45, 24.6, 1.12, k.silver, bevel: 0.14)
        for angle: Float in [38, 135, 225, 322] {
            fastener(
                f.circle(radius: 27.65, angle: angle, height: 2.94), r: 0.88, head: k.chrome, slot: k.seam,
                angle: angle * 0.51)
        }
        disc(f.lift(2.28), 25.94, 3.15, k.chrome, bevel: 0.42)
        ring(f.lift(4.97), 26.77, 21.36, 0.89, k.black)
        // The thin grooves are separate turned lips with dark valleys.
        ring(f.lift(5.78), 26.61, 21, 1.28, k.bright, bevel: 0.22)
        ring(f.lift(6.96), 26.22, 22.82, 5.04, k.satin)
        ring(f.lift(12.0), 26.73, 23, 0.72, k.chrome)
        for i in -6...6 {
            let angle = 90 + Float(i) * 5.5
            let h: Float = i == 0 ? 3.8 : (i.isMultiple(of: 2) ? 1.6 : 0.85)
            let base = f.barrel(radius: 26.24, angle: angle, height: 11.72 - h / 2)
            lines(
                base, [[[0, -h / 2], [0, h / 2]]], thickness: i == 0 ? 0.38 : 0.15, i == 0 ? k.red : k.charcoal)
            if i != 0 && i.isMultiple(of: 2) {
                type(
                    ["", "2", "8", "16"][abs(i) / 2], f.barrel(radius: 26.24, angle: angle, height: 8.61),
                    size: 1.42, k.charcoal, weight: 0.105, width: 0.88, barrel: 26.24)
            }
        }
        stud(f.barrel(radius: 26.225, angle: 36, height: 9.35), radius: 0.96, k.red)
        ring(f.lift(12.25), 26.1, 20, 3.9, k.enamel, bevel: 0.24)
        let marks = ["∞", "8", "5", "3", "2", "1.5", "1.2", "1", "0.8", "0.7", "0.6", "0.5", "m"]
        for (i, label) in marks.enumerated() {
            let angle = 52 + Float(i) * 10.8
            type(
                label, f.barrel(radius: 26.126, angle: angle, height: 14.35), size: 1.83,
                i == 0 ? k.amber : k.ivory, weight: 0.089, width: 0.85, barrel: 26.126)
        }
        ring(f.lift(16.03), 26.85, 20, 0.76, k.black)
        ring(f.lift(16.76), 27.23, 20, 9.7, k.grip, bevel: 0.19)
        knurl(
            f.lift(16.75), radius: 27.67, h: 9.65, columns: lite ? 142 : 202, rows: lite ? 8 : 12, depth: 0.543,
            surface: k.grip)
        ring(f.lift(26.3), 27.22, 18, 0.83, k.ebonite, bevel: 0.12)
        ring(f.lift(27.03), 26.93, 19, 0.72, k.bright)
        ring(f.lift(27.33), 26.57, 19, 4.88, k.enamel)
        for (j, label) in ["1.8", "2.8", "4", "5.6", "8", "11", "16", "22", "A"].enumerated() {
            type(
                label, f.barrel(radius: 26.591, angle: 37 + Float(j) * 13.25, height: 29.8), size: 2.13,
                j == 8 ? k.green : k.ivory, weight: 0.10, tracking: 0.2, width: 0.86, barrel: 26.59)
        }
        ring(f.lift(32.14), 26.47, 19, 0.31, k.steel)
        ridgedRing(f.lift(32.42), radius: 26.59, hole: 19, height: 4.22, count: 156, depth: 0.31, metal: k.black)
        ring(f.lift(36.58), 26.25, 19, 0.49, k.chrome, bevel: 0.105)
        ring(f.lift(36.99), 25.62, 23.12, 3.18, k.black)
        ring(f.lift(40.09), 25.73, 23.48, 0.73, k.graphite, bevel: 0.15)
        // Screw mount and stepped flocking reduce stray light.
        for j in 0..<6 {
            torus(f.lift(37.48 + Float(j) * 0.49), 23.27, 0.162, k.graphite, facets: lite ? 96 : 196)
        }
        ring(f.lift(36.68), 23.39, 15.48, 0.85, k.enamel, bevel: 0.26)
        ring(f.lift(37.51), 22.44, 16.0, 0.325, k.black, bevel: 0.066)
        ring(f.lift(37.78), 22.08, 16.47, 0.10, k.optic, bevel: 0.014)
        ring(f.lift(37.77), 22.59, 22.42, 0.12, k.steel, bevel: 0.03)
        type(
            "ARGENT   OPTICS", f.lift(37.914).at(0, 19.32), size: 2.62, k.ivory,
            weight: 0.087, tracking: 0.269, width: 0.96, arc: 19.32)
        type(
            "1:1.8   f=40mm", f.lift(37.913).at(0, -19.29), size: 2.51, k.ivory,
            weight: 0.094, tracking: 0.23, width: 0.94, arc: -19.29)
        type(
            "N° 024781", f.circle(radius: 19.28, angle: -3, height: 37.916), size: 1.63, k.ivory,
            weight: 0.096, tracking: 0.28, width: 0.93, arc: 19.28)
        type(
            "MADE  IN  JAPAN", f.circle(radius: 19.28, angle: 184, height: 37.916), size: 1.38, k.ivory,
            weight: 0.085, tracking: 0.22, width: 0.85, arc: 19.28)
        for angle: Float in [27, 148, 216, 330] {
            let a = f.circle(radius: 19.15, angle: angle, height: 37.91)
            stud(a, radius: 0.38, k.amber)
        }
        ring(f.lift(36.21), 16.36, 15.23, 1.72, k.graphite, bevel: 0.2)
        for j in 0..<7 {
            let radius = 14.42 + Float(j) * 0.159
            ring(
                f.lift(33.76 + Float(j) * 0.40), radius + 0.36, radius, 0.49, k.optic, bevel: 0.05,
                facets: lite ? 72 : 172)
        }
        ring(f.lift(7), 22, 14.26, 27.1, k.bore, bevel: 0.06)
        for j in 0..<10 where !lite {
            torus(f.lift(12.5 + Float(j) * 1.24), 14.22, 0.18, k.black, facets: 96)
        }
        let film = material(.plain, [0.018, 0.0155, 0.016], 0.52, spec: 0.018)
        disc(f.lift(5.54), 21, 0.68, film, bevel: 0.04)
        lensElement(f.lift(7.28), aperture: 12.7, front: 54, back: 68, thickness: 4.8, material: k.lensBlue)
        iris(f.lift(14.15), radius: 2.7 + 8.4 * opening, outer: 14.2, k)
        lensElement(f.lift(18.56), aperture: 14.1, front: 41, back: -92, thickness: 4.78, material: k.lensGreen)
        lensElement(f.lift(25.68), aperture: 14.25, front: 27.4, back: -82, thickness: 8.27, material: k.lensBlue)
        ring(f.lift(24.65), 14.29, 13.9, 1.98, k.optic, bevel: 0.065)
        ring(f.lift(31.63), 14.35, 14.05, 0.92, k.black, bevel: 0.06)
    }

    private func iris(_ f: Frame, radius r: Float, outer: Float, _ k: Kit) {
        let count = 10
        var blades = [ID]()
        for j in 0..<count {
            let v = Float(j % 3) * 0.007 + 0.025
            blades.append(material(.turned, V(v, v * 1.035, v * 1.12), 0.49, 0.67, a: 0.82, wear: 0.09, scale: 2))
        }
        for i in 0..<count {
            let a = f.spin(Float(i) * 360 / Float(count))
            var m = Patch()
            for j in 0...8 {
                let t = Float(j) / 8
                let angle = t * 2 * π / Float(count)
                let p = polar(angle) * r * (1 - 0.11 * t * (1 - t))
                let q = polar(angle + 0.458) * outer
                let z = 0.14 * t
                m.sample(a, V(p, z), [0, 0, 1], p)
                m.sample(a, V(q, z), [0, 0, 1], q)
                if j > 0 { m.quad(j * 2 - 2, j * 2 - 1, j * 2 + 1, j * 2) }
            }
            m.add(to: &stage, as: blades[i])
            let p = UV(r, 0), q = polar(0.458) * outer
            lines(a.lift(0.146), [[p, q]], thickness: 0.036, k.graphite)
        }
    }
}
