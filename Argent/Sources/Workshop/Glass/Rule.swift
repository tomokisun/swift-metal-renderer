import Argent
import Foundation
import simd

/// A 300 mm brass rule. The scale is real geometry in front of the prism,
/// so its image in the glass is traced with the other reflected rays.
func measuringRule(_ stage: inout Stage) throws {
    let rail = stage.register(
        Substance(
            .turned, [0.764, 0.511, 0.193], roughness: 0.38, metal: 0.93,
            anisotropy: 0.36, patina: 0.69))
    let ink = stage.register(Substance(.ink, [0.028, 0.016, 0.009], roughness: 0.47, specular: 0.019))
    let oxide = stage.register(Substance(.enamel, [0.338, 0.037, 0.012], roughness: 0.56, patina: 0.13))
    let metal = try Mesh.box(size: [310, 1.63, 21.8], bevel: 0.23, steps: 8)
    let middle = Point(101, 0.817, -63)
    let tilt = simd_quatf(angle: -0.115, axis: [0, 1, 0])
    try stage.place(metal, surface: rail, at: middle, rotation: tilt)
    func mark(_ a: Pair, _ b: Pair, _ width: Float, _ material: SurfaceID) {
        let along = normalize(b - a)
        let delta = Pair(-along.y, along.x) * 0.5 * width
        func vertex(_ p: Pair) -> Point { middle + tilt.act([p.x - 150, 0.819, p.y]) }
        let l = a - along * width * 0.29, r = b + along * width * 0.29
        let p = vertex(l + delta), q = vertex(r + delta), s = vertex(l - delta), t = vertex(r - delta)
        stage.triangle(p, q, t, surface: material)
        stage.triangle(p, t, s, surface: material)
    }
    // Slim engraved figures drawn as strokes in a 6 x 10 local chart.
    let figures: [[[Pair]]] = [
        [
            [
                [3, 0], [5, 0.6], [6, 3], [6, 7], [5, 9.4], [3, 10], [1, 9.4], [0, 7], [0, 3], [1, 0.6], [3, 0],
            ]
        ],
        [[[0.8, 2], [3.6, 0], [3.6, 10]], [[1.1, 10], [6, 10]]],
        [[[0, 2], [1.5, 0.25], [3, 0], [5, 0.5], [6, 2], [5.5, 4], [0, 10], [6, 10]]],
        [
            [
                [0, 1.6], [1.2, 0.3], [3, 0], [5, 0.5], [6, 2], [5.2, 4], [3, 5], [5.2, 5.7], [6, 8], [5, 9.5],
                [2.5, 10], [0, 8.9],
            ]
        ],
        [[[4.6, 10], [4.6, 0], [0, 7], [6.2, 7]]],
        [
            [
                [6, 0], [0.6, 0], [0.5, 4.6], [3, 4], [5, 4.5], [6, 6.4], [5.6, 8.8], [4, 9.9], [1.6, 9.9],
                [0, 8.5],
            ]
        ],
        [
            [
                [5.2, 0.5], [3.1, 0], [1, 1.4], [0, 5], [0.3, 8], [1.5, 9.5], [3, 10], [5.1, 9.1], [6, 7],
                [5, 4.7], [3.1, 4], [0, 5.3],
            ]
        ],
        [[[0, 0], [6, 0], [2.1, 10]]],
        [
            [
                [3, 4.7], [1.1, 4], [0.4, 2.6], [1.1, 0.7], [3, 0], [5, 0.7], [5.6, 2.7], [4.8, 4], [3, 4.7],
                [1.1, 5.3], [0, 7], [0.9, 9.2], [3, 10], [5.2, 9.1], [6, 7], [5, 5.3], [3, 4.7],
            ]
        ],
        [
            [
                [0.6, 9.5], [3.2, 10], [5.1, 8.7], [6, 5], [5.7, 2], [4, 0.4], [3, 0], [1.1, 0.7], [0, 3],
                [1, 5.1], [3, 6], [6, 4.5],
            ]
        ],
    ]
    for mm in 0...300 {
        let x = Float(mm)
        let cm = mm.isMultiple(of: 10)
        let half = mm.isMultiple(of: 5)
        let size: Float = cm ? 6.1 : half ? 4.2 : 2.28
        let pen: Float = cm ? 0.19 : 0.11
        let dye = mm.isMultiple(of: 50) ? oxide : ink
        for sign: Float in [-1, 1] {
            mark([x, sign * 10.4], [x, sign * (10.4 - size)], pen, dye)
        }
        guard cm else { continue }
        let digits = String(mm / 10).compactMap(\.wholeNumberValue)
        let scale: Float = 0.33
        for (n, d) in digits.enumerated() {
            let origin = Pair(x + 2.8 * (Float(n) - 0.5 * Float(digits.count - 1)), 0) - Pair(3, 5) * scale
            for path in figures[d] {
                for (p, q) in zip(path, path.dropFirst()) {
                    mark(origin + p * scale, origin + q * scale, 0.226, dye)
                }
            }
        }
    }
}
