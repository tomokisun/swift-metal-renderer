import Argent
import Foundation
import simd

private func hermite(_ a: V, _ b: V, _ c: V, _ d: V, _ t: Float) -> V {
    let start = (c - a) * 0.5
    let end = (d - b) * 0.5
    let t2 = t * t, t3 = t2 * t
    return b + (c - b) * (3 * t2 - 2 * t3) + start * (t3 - 2 * t2 + t) + end * (t3 - t2)
}

private struct Knot {
    var frame: Frame
    var halfWidth: Float
    var distance: Float
}

private func frames(_ points: [V]) -> [Knot] {
    var list = [Knot]()
    var arc: Float = 0
    var prev = points[0]
    for j in 0..<(points.count - 1) {
        let a = points[max(j - 1, 0)], b = points[j], c = points[j + 1], d = points[min(j + 2, points.count - 1)]
        let count = max(6, Int(ceil(distance(b, c) / 0.84)))
        for i in 0..<(count + (j + 2 == points.count ? 1 : 0)) {
            let t = Float(i) / Float(count)
            var p = hermite(a, b, c, d, t)
            p.y = max(p.y, 1.06)
            arc += distance(p, prev)
            let x = normalize(hermite(a, b, c, d, t + 0.003) - hermite(a, b, c, d, t - 0.003))
            let y = normalize(cross(V(0, 1, 0), x))
            let z = normalize(cross(x, y))
            let widen = min(1, max(0, (arc - 18) / 32))
            let half: Float = 3.05 + 4.53 * widen * widen * (3 - 2 * widen)
            list.append(Knot(frame: Frame(p, x: x, y: y, z: z), halfWidth: half, distance: arc))
            prev = p
        }
    }
    for i in list.indices {
        let remaining = arc - list[i].distance
        guard remaining < 50 else { continue }
        let t = min(1, max(0, (remaining - 18) / 32))
        list[i].halfWidth = 3.05 + 4.53 * t * t * (3 - 2 * t)
    }
    return list
}

extension Fabricator {
    func strap(_ k: Kit) {
        let face = material(.leather, [0.144, 0.042, 0.0152], 0.48, wear: 0.38, relief: 0.42, scale: 1.53)
        let edge = material(.enamel, [0.057, 0.019, 0.009], 0.41, wear: 0.26, relief: 1.02)
        let inside = material(.fabric, [0.296, 0.127, 0.043], 0.79, wear: 0.27)
        let thread = material(.fabric, [0.497, 0.289, 0.139], 0.56, wear: 0.16, relief: 0.65)
        let routes: [[V]] = [
            [
                [-77.18, 40.42, 0], [-83.9, 29.94, 1.06], [-91.5, 12.35, 3.76], [-104.6, 2.39, 13.83],
                [-122.2, 1.09, 26.69], [-134, 1.07, 49], [-124, 1.06, 72], [-82, 1.06, 103],
                [-42, 1.06, 135], [3, 1.06, 168], [81, 1.06, 204], [172, 1.06, 183],
            ],
            [
                [77.14, 40.46, 0], [85.2, 30.31, -1.02], [99.2, 14.5, -5.7], [112.6, 2.64, -15.33],
                [124.2, 1.08, -44.72], [108.3, 1.22, -77.36], [63, 1.08, -101], [13, 1.1, -106],
                [-66, 1.07, -124], [-124, 1.09, -172], [-198, 1.06, -162],
            ],
        ]
        // The strap is one continuous length of leather. Return around the
        // outside of the work surface and taper back into the opposite lug.
        let bend: [V] = [
            [211, 1.06, 142], [237, 1.11, 78], [224, 1.06, -47], [190, 1.16, -132],
            [104, 1.07, -197], [-37, 1.06, -229], [-162, 1.11, -248],
            [-226, 1.08, -237], [-249, 1.06, -208], [-246, 1.1, -179], [-223, 1.06, -164],
        ]
        let knots = frames(routes[0] + bend + routes[1].reversed())
        do {
            // The edge roll and the two faces follow the same tangents.
            var upper = Patch(), lower = Patch(), edges = Patch()
            for (i, knot) in knots.enumerated() {
                let f = knot.frame, hw = knot.halfWidth, d = knot.distance
                let u0 = upper.index
                for sign: Float in [-1, 1] {
                    let y = (hw - 0.42) * sign
                    upper.sample(f, [0, y, 1.05], [0, 0, 1], [d, y], 0.23)
                    lower.sample(f, [0, y, -1.04], [0, 0, -1], [d, y])
                    for (yy, h, n) in [
                        (hw - 0.42, Float(1.05), Float(0.95)), (hw, 0.64, 0.35), (hw, -0.73, -0.24),
                        (hw - 0.42, -1.04, -0.95),
                    ] {
                        edges.sample(f, [0, yy * sign, h], normalize(V(0, sign, n)), [d, h], 0.86)
                    }
                }
                if i == 0 { continue }
                upper.quad(u0 - 2, u0, u0 + 1, u0 - 1)
                lower.quad(u0 - 2, u0 - 1, u0 + 1, u0)
                for side in [0, 4] {
                    for j in 0..<3 {
                        let x = 8 * i + side + j
                        if side == 0 {
                            edges.quad(x - 8, x - 7, x + 1, x)
                        } else {
                            edges.quad(x - 8, x, x + 1, x - 7)
                        }
                    }
                }
            }
            upper.add(to: &stage, as: face)
            lower.add(to: &stage, as: inside)
            edges.add(to: &stage, as: edge)
            // Saddle stitches bow slightly out of the leather before entering the two holes.
            var anchor = 0
            while anchor + 5 < knots.count {
                let k0 = knots[anchor]
                if k0.distance > 7 && k0.distance < knots[knots.count - 1].distance - 7 {
                    let k1 = knots[anchor + 2], k2 = knots[anchor + 3]
                    for side: Float in [-1, 1] {
                        func point(_ knot: Knot, _ z: Float) -> V {
                            knot.frame.point([0, (knot.halfWidth - 1.24) * side, z])
                        }
                        let a = point(k0, 0.95), b = point(k1, 1.18), c = point(k2, 1.02)
                        rod(from: a, to: b, radius: 0.118, material: thread, facets: 7)
                        rod(from: b, to: c, radius: 0.117, material: thread, facets: 7)
                    }
                }
                anchor += 5
            }
        }
        for end in [false, true] {
            func joint(_ i: Int) -> Knot { knots[end ? knots.count - 1 - i : i] }
            let studBase = joint(14).frame.lift(0.98)
            disc(studBase, 1.65, 0.45, k.brassDark)
            stud(studBase.lift(0.38), radius: 1.43, k.brass)
            let loop = joint(29)
            let keeper = loop.frame
            plate(keeper.lift(1.38), 5.32, loop.halfWidth * 2 + 1.85, 1.03, 0.99, 0.42, face)
            for side: Float in [-1, 1] {
                plate(keeper.at(0, side * (loop.halfWidth + 0.39)), 5.32, 0.98, 3.14, 0.45, 0.35, edge)
            }
            let root = joint(0).frame
            let fold = Frame(root.o, x: root.x, y: -root.z, z: root.y)
            ring(fold.lift(-2.51), 1.8, 0.92, 5.02, face, bevel: 0.24, facets: 36)
        }
    }
}
