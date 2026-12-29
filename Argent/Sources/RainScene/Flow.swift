import Argent
import Foundation
import simd

/// A narrow run of water on glass. After the contact line releases, balance
/// the effective weight against linear drag. Distances are in mm, time in s.
struct Streamlet {
    let origin: XY
    let release: Double
    let terminal: Double
    let radius: Double
    let seed: UInt64
    var response: Double { 0.057 + 0.023 * radius }

    static let lanes = [
        Streamlet(origin: [-58, 38], release: 0, terminal: 27.6, radius: 1.38, seed: 701),
        Streamlet(origin: [-22, 26], release: 0.45, terminal: 25.5, radius: 1.74, seed: 517),
        Streamlet(origin: [12, 54], release: 1.18, terminal: 34.5, radius: 1.32, seed: 124),
        Streamlet(origin: [39, -9], release: 2.33, terminal: 23, radius: 1.58, seed: 471),
        Streamlet(origin: [62, 48], release: 0.12, terminal: 25.2, radius: 1.16, seed: 214),
    ]
    func distance(at instant: Double) -> Double {
        let dt = max(0, instant - release)
        return terminal * (dt - response * (1 - exp(-dt / response)))
    }
    func path(_ s: Double) -> XY {
        let phi = Double(seed) * 0.0154
        return origin + XY(1.13 * sin(0.117 * s + phi) + 0.33 * sin(0.453 * s + 2 * phi), -s)
    }
    // Bind the swept channel once, independently of shutter time. Even
    // neighbouring drops cannot blink out when the leader approaches.
    static let clearances: [Double] = lanes.map { lane in
        let maximum =
            (0...96).map { k in
                lane.particles(at: Double(k) / 24).last?.bound ?? 0
            }.max() ?? 0
        return maximum + 0.02
    }
    func closeTo(_ d: Bead, clearance: Double) -> Bool {
        let s = min(distance(at: 4), max(0, origin.y - d.center.y))
        // Bound the normal distance to the path by its maximum lateral slope.
        return simd_distance(d.center, path(s)) < 1.041 * (clearance + d.bound) + 0.03
    }

    // Small beads are picked up in front and a fraction of the water is
    // left in the wake. Allocate the remainder to the moving volume.
    func particles(at instant: Double) -> [Bead] {
        let traveled = distance(at: instant)
        let length = distance(at: 4)
        var droplets = [Bead]()
        var rand = Generator(seed: seed)
        var inventory = 1.36 * radius * radius * radius
        let step = { (v: Double) -> Double in
            let x = min(1, max(0, v))
            return x * x * (3 - 2 * x)
        }
        var s: Double = 5.5
        while s < length {
            let r = rand.between(0.11, 0.41)
            let residual = rand.between(0.035, 0.25)
            let q = s - traveled
            let incoming = step((q - 4.76) / 1.7)
            let outgoing = residual * step((-q - 4.76) / 1.18)
            let fraction = incoming + outgoing
            let volume = r * r * r * 0.82
            let current = fraction > 0.001 ? volume * fraction : 0
            inventory += volume - current
            var local = Generator(seed: UInt64(1019 * Int(s * 100)) + seed)
            if current > 0 {
                var part = Bead(center: path(s), radius: r * cbrt(fraction), running: false, random: &local)
                part.volume = current
                droplets.append(part)
            }
            s += rand.between(1.35, 3.2)
        }
        var primary = Generator(seed: seed + 18312)
        var lead = Bead(center: path(traveled), radius: cbrt(inventory / 1.36), running: true, random: &primary)
        lead.volume = inventory
        droplets.append(lead)
        return droplets
    }
}

extension RainField {
    func moving(at instant: Double) throws -> RainField {
        guard (0...4).contains(instant) else { throw ArgentError.invalid("雨粒の時刻") }
        var next = RainField(seed: 0, density: 0, lite: true)
        next.moving = true
        let lanes = Streamlet.lanes
        let reserve = Streamlet.clearances
        for d in drops where !lanes.indices.contains(where: { lanes[$0].closeTo(d, clearance: reserve[$0]) }) {
            guard next.insert(d) else { throw ArgentError.invalid("静止した雨粒が重なりました。") }
        }
        for lane in lanes {
            for d in lane.particles(at: instant) {
                guard next.insert(d) else { throw ArgentError.invalid("移動中の雨粒が重なりました。") }
            }
        }
        return next
    }
}
