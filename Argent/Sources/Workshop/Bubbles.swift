import Argent
import Foundation
import simd

extension Fabricator {
    // Height of the coffee surface in the curved boundary against the cup.
    private func surfaceHeight(_ radius: Float) -> Float {
        if radius <= 37.70 { return 0 }
        if radius <= 38.67 { return 0.061 * (radius - 37.70) / 0.97 }
        if radius <= 39.31 { return 0.061 + (radius - 38.67) * (0.209 / 0.64) }
        return 0.27 + (radius - 39.31) * (0.67 / 0.41)
    }

    /// Emitter-free, finite geometry for the larger wet bubbles. Smaller cells are
    /// resolved by the material. Dimensions are in mm on the local coffee surface.
    func bubbles(_ base: Frame) {
        let hazel = material(.plain, [0.143, 0.054, 0.014], 0.082, spec: 0.025)
        let dark = material(.plain, [0.023, 0.0062, 0.0019], 0.067, spec: 0.024)
        let tan = material(.plain, [0.278, 0.125, 0.059], 0.123, spec: 0.023)
        let rim = material(.plain, [0.433, 0.202, 0.061], 0.192, spec: 0.029)
        let colors = [dark, hazel, tan, rim]
        var shells = Array(repeating: Patch(), count: colors.count)
        struct Drop { let p: UV; let r: Float }
        var accepted = [Drop]()
        var rng = Dice(0xba063d1)
        // Segregated clusters, largest caps are pushed towards the wall.
        var centers = [UV]()
        for _ in 0..<64 {
            let polarAngle = rng.value(0, 2 * π)
            let reach = rng.value()
            centers.append(polar(polarAngle) * (39.1 - 7.56 * reach * reach))
        }
        centers += [[9.86, 22.18], [22.72, 4.77], [-26.2, 9.68], [-17.32, -16.24], [19, -8.2]]
        let n = lite ? 8 : 14
        let vectors = (0..<n).map { polar(2 * π * Float($0) / Float(n)) }
        for step in 0..<(lite ? 660 : 2200) {
            let family = Int(rng.value() * Float(centers.count))
            let offset = polar(rng.value(0, 2 * π)) * rng.value(0.14, 3.56)
            let p =
                step.isMultiple(of: 4)
                ? polar(rng.value(0, 2 * π)) * rng.value(37.2, 39.4) : centers[family] + offset
            let r = length(p)
            let size = rng.value()
            let radius = (r > 30 ? 1 : 0.64) * (0.066 + 0.457 * size * size * size)
            guard r + radius * 1.2 < 39.60 else { continue }
            guard
                !accepted.contains(where: { distance_squared($0.p, p) < 0.94 * ($0.r + radius) * ($0.r + radius) })
            else { continue }
            accepted.append(Drop(p: p, r: radius))
            let shade = rng.value()
            let body = shade < 0.23 ? 0 : (shade < 0.67 ? 1 : 2)
            let flat: Float = rng.value(0.39, 0.93)
            let eccentricity = rng.value(0.84, 1.01)
            let axis = polar(rng.value(0, 2 * π))
            let perpendicular = UV(-axis.y, axis.x)
            let raised: Float = rng.value(0.054, 0.11)
            let shift = surfaceHeight(r + 0.01) - surfaceHeight(r - 0.01)
            let incline = normalize(p) * (shift * 50)
            func skin(_ patch: inout Patch, _ profile: [UV]) {
                let start = patch.index
                for k in profile.indices {
                    let ring = profile[k]
                    let d = profile[min(k + 1, profile.count - 1)] - profile[max(0, k - 1)]
                    for i in 0..<n {
                        let v = vectors[i]
                        let axis2 = axis * v.x + perpendicular * (v.y * eccentricity)
                        let q = p + radius * ring.x * axis2
                        let height = surfaceHeight(length(q)) + radius * ring.y
                        let m =
                            ring.x < 0.0001 ? UV.zero : (axis * v.x + perpendicular * (v.y / eccentricity)) * d.y
                        let normal = normalize(V(m + d.x * incline, -d.x))
                        patch.sample(base, [q.x, q.y, height], normal, q, 0)
                    }
                    if k > 0 {
                        let a = start + (k - 1) * n
                        for i in 0..<n {
                            let j = (i + 1) % n
                            patch.quad(a + i, a + j, a + n + j, a + n + i)
                        }
                    }
                }
            }
            skin(&shells[3], [[1.13, -0.024], [1.03, raised], [0.89, 0.031]])
            skin(&shells[body], [[0.89, 0.031], [0.81, 0.28 * flat], [0.51, 0.448 * flat], [0, 0.551 * flat]])
        }
        for i in colors.indices { shells[i].add(to: &stage, as: colors[i]) }
    }
}
