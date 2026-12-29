import Argent
import Foundation
import simd

struct Stock {
    let amber, cream, indigo, vermillion, midnight, logo, gray, spool, foil, emulsion, leader, code: ID
    init(_ b: Fabricator) {
        amber = b.material(.paper, [0.962, 0.392, 0.025], 0.49, wear: 0.27)
        cream = b.material(.paper, [0.89, 0.829, 0.69], 0.62, wear: 0.2)
        indigo = b.material(.paper, [0.008, 0.038, 0.084], 0.41, wear: 0.18)
        vermillion = b.material(.paper, [0.721, 0.046, 0.012], 0.54, wear: 0.29)
        midnight = b.material(.ink, [0.009, 0.011, 0.013], 0.38)
        logo = b.material(.ink, [0.86, 0.815, 0.662], 0.56)
        gray = b.material(.ink, [0.285, 0.258, 0.234], 0.46)
        spool = b.material(.rubber, [0.013, 0.014, 0.014], 0.42, wear: 0.35, relief: 0.49)
        foil = b.material(.turned, [0.521, 0.534, 0.536], 0.36, 0.97, a: 0.63, wear: 0.58)
        emulsion = b.material(.film, [0.067, 0.022, 0.013], 0.25, 0.09, scale: 0.49)
        leader = b.material(.film, [0.227, 0.058, 0.016], 0.31, 0.13, scale: 0.78)
        code = b.material(.ink, [0.76, 0.37, 0.081], 0.51)
    }
}

extension Fabricator {
    func sleeve(
        _ frame: Frame, radius: Float, from: Float, to: Float,
        bottom: Float, top: Float, material: ID
    ) {
        let steps = max(1, Int(ceil((to - from) / 1.6)))
        var m = Patch()
        for j in 0...steps {
            let a = rad(from + (to - from) * Float(j) / Float(steps))
            let n = direction(a)
            for z in [bottom, top] {
                m.sample(frame, n * radius + V(0, 0, z), n, [radius * a, z])
            }
            if j > 0 {
                let i = 2 * j
                m.quad(i - 2, i, i + 1, i - 1)
            }
        }
        m.add(to: &stage, as: material)
    }

    /// A 135 metal cassette. Local Z runs along the spool.
    func roll(_ f: Frame, _ k: Kit, _ film: Stock) {
        disc(f, 12.51, 1.35, k.black, bevel: 0.36, facets: 112)
        torus(f.lift(1.28), 12.23, 0.31, k.graphite, facets: 112)
        disc(f.lift(1.23), 11.91, 37.94, k.enamel, bevel: 0.42, facets: 140)
        disc(f.lift(39.09), 12.58, 1.22, k.black, bevel: 0.3, facets: 124)
        torus(f.lift(40.14), 11.91, 0.44, k.graphite, facets: 120)
        disc(f.lift(40.22), 10.34, 0.32, k.enamel)
        torus(f.lift(40.46), 7.84, 0.136, k.black, facets: 96)
        ring(f.lift(40.49), 6.65, 5.76, 0.44, k.graphite)
        ring(f.lift(40.51), 5.35, 3.88, 6.64, film.spool, bevel: 0.21, facets: 88)
        disc(f.lift(40.51), 4.07, 0.29, k.seam)
        for i in 0..<3 {
            plate(f.lift(43.21).spin(Float(i) * 120).at(3.59), 1.01, 0.88, 5.26, 0.19, 0.1, film.spool)
        }
        sleeve(f, radius: 12.086, from: -192, to: 157, bottom: 1.81, top: 38.68, material: film.amber)
        func band(_ a: Float, _ b: Float, _ s: ID) {
            sleeve(f, radius: 12.108, from: -192, to: 157, bottom: a, top: b, material: s)
        }
        band(1.81, 8.32, film.midnight)
        band(8.52, 9.12, film.vermillion)
        band(22.75, 31.68, film.indigo)
        band(31.85, 32.66, film.vermillion)
        band(37.68, 38.66, film.midnight)
        func label(
            _ text: String, _ h: Float, _ size: Float, _ s: ID, weight: Float = 0.105,
            tracking: Float = 0.21, angle: Float = -86
        ) {
            type(
                text, f.barrel(radius: 12.166, angle: angle, height: h), size: size, s, weight: weight,
                tracking: tracking, width: 0.92, italic: 0, barrel: 12.166)
        }
        label("COLOR  NEGATIVE", 35.15, 1.73, film.midnight, weight: 0.155)
        label("SOLIS", 27.32, 4.63, film.logo, weight: 0.167, tracking: 0.31)
        label("400", 16.83, 7.71, film.midnight, weight: 0.17, tracking: 0.18)
        label("DAYLIGHT", 10.98, 1.54, film.midnight, weight: 0.124, tracking: 0.19)
        label("135 - 36", 5.16, 2.47, film.logo, weight: 0.122)
        // DX code, printed bars and a folded felt light trap.
        sleeve(f, radius: 12.126, from: -15, to: 135, bottom: 2.31, top: 37.64, material: film.foil)
        for column in 0..<6 {
            for row in 0..<2 {
                let a = Float(column) * 17.9 - 8.6
                let z = Float(row) * 9.34 + 15.71
                if (column + row * 3) % 4 != 1 {
                    sleeve(
                        f, radius: 12.15, from: a, to: a + 17.84, bottom: z, top: z + 9.33, material: film.midnight)
                }
            }
        }
        var dice = Dice(5712021)
        for i in 0..<41 {
            let angle = Float(i) * 2.91 - 3.8
            sleeve(
                f, radius: 12.15, from: angle, to: angle + dice.value(0.4, 1.88),
                bottom: 3.24, top: 9.57, material: film.midnight)
        }
        let trap = f.spin(-169)
        plate(trap.at(12.98, 0, 20.04), 7.62, 3.34, 37.76, 1.1, 0.23, k.enamel)
        plate(trap.at(16.8, 0, 20.04), 0.32, 1.67, 36, 0.14, 0.11, k.bore)
        plate(trap.at(16.93, 0.87, 20.04), 0.24, 0.44, 36.44, 0.11, 0.1, film.spool)
    }

    func carton(_ f: Frame, _ film: Stock) {
        let edge = material(.paper, [0.54, 0.392, 0.19], 0.69, wear: 0.22)
        plate(f, 55.8, 38.2, 38.4, 1.05, 0.71, film.amber)
        // Folded end flap, the outside printing and a paper seam.
        for sign: Float in [-1, 1] {
            let side = f.at(sign * 27.93).yawed(90 * sign)
            plate(side.lift(0.06), 37.44, 37.13, 0.42, 0.74, 0.17, film.amber)
            plate(side.at(0, -13.66, 0.32), 36.4, 6.54, 0.24, 0.9, 0.09, edge)
            type("400", side.at(0, 4, 0.33), size: 10.6, film.midnight, weight: 0.176)
            type("C-41", side.at(0, -6, 0.33), size: 2.36, film.midnight, weight: 0.12)
        }
        let face = f.lift(19.236)
        plane(face.at(0, 9), 54.34, 14.01, film.indigo)
        plane(face.at(0, -15), 54.34, 4.1, film.midnight)
        plane(face.at(0, 0.77), 54.34, 0.85, film.vermillion)
        type("SOLIS", face.at(-5, 9, 0.07), size: 8.7, film.logo, weight: 0.184, tracking: 0.22)
        type("400", face.at(-13, -6.22, 0.07), size: 8.2, film.midnight, weight: 0.178)
        type("COLOR", face.at(10, -4.21, 0.07), size: 2.64, film.midnight, weight: 0.14)
        type("NEGATIVE", face.at(12.1, -8.83, 0.07), size: 2.42, film.midnight, weight: 0.15)
        type("DAYLIGHT      135     36 EXP", face.at(0, -15.06, 0.07), size: 1.67, film.logo, weight: 0.12)
        let lid = f.at(0, 19.16).tilted(-90)
        plane(lid.at(-12.34, 0), 19.3, 36.33, film.indigo)
        type("SOLIS", lid.at(-12.4, 0, 0.04).spin(90), size: 6.45, film.logo, weight: 0.173)
        type("400", lid.at(11.17, -1.5, 0.03), size: 8.47, film.midnight, weight: 0.161)
        type("36", lid.at(11.17, -10.3, 0.03), size: 3.17, film.midnight, weight: 0.143)
        plane(lid.at(15.42, 12.13), 20.9, 3.46, film.vermillion)
    }
}
