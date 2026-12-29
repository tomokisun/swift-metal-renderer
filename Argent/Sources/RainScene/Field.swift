import Foundation
import simd

struct RainField {
    static let edge = XY(144, 104)
    private let columns = 72, rows = 52
    private let step: Double = 4
    private var buckets = [[Int]](repeating: [], count: 72 * 52)
    private(set) var drops = [Bead]()
    private var largest: Double = 0
    var moving = false

    struct Trail {
        var head: XY
        var radius: Double
        var phase: Double
        func x(_ y: Double) -> Double {
            let height = y - head.y
            return head.x + 1.47 * (sin(height * 0.124 + phase) - sin(phase)) + 0.24 * sin(height * 0.84)
        }
    }

    init(seed: UInt64, density: Double, lite: Bool) {
        var random = Generator(seed: seed)
        var trails = [Trail]()
        for _ in 0..<Int(14 * density) {
            let center = XY(random.between(-140, 140), random.between(-99, 50))
            let r = random.between(0.93, 2.13)
            let trail = Trail(head: center, radius: r, phase: random.between(0, 6.28))
            let drop = Bead(center: center, radius: r, running: true, random: &random)
            if insert(drop) { trails.append(trail) }
        }
        // Smaller satellites follow behind mobile drops. New independent beads
        // are less likely to survive in those recently cleared paths.
        for trail in trails {
            var y = trail.head.y + trail.radius * 3
            while y < 103 {
                let r = 0.095 + pow(random.uniform(), 2) * 0.376
                let p = XY(trail.x(y) + random.between(-0.19, 0.19), y)
                insert(Bead(center: p, radius: r, running: random.uniform() < 0.5, random: &random))
                y += r * 2.25 + random.between(0.13, 2.1)
            }
        }
        let strata: [(Int, Double, Double)] = [
            (235, 1.15, 2.52), (1290, 0.455, 1.18), (2900, 0.208, 0.49),
            (lite ? 1150 : 7600, 0.066, 0.22),
        ]
        for (count, small, big) in strata {
            for _ in 0..<Int(Double(count) * density) {
                let p = XY(random.between(-144, 144), random.between(-104, 104))
                let dry = trails.contains { path in
                    p.y > path.head.y && abs(p.x - path.x(p.y)) < 1.24 * path.radius
                }
                if dry && random.uniform() > 0.08 { continue }
                let r = small + (big - small) * pow(random.uniform(), 1.51)
                insert(Bead(center: p, radius: r, running: false, random: &random))
            }
        }
    }

    private func bin(_ p: XY) -> SIMD2<Int> {
        SIMD2<Int>((p + Self.edge) / step)
    }

    @discardableResult
    mutating func insert(_ d: Bead) -> Bool {
        guard (Self.edge - abs(d.center)).min() > d.bound + 0.03 else { return false }
        let span = Int(ceil((d.bound + largest + 0.02) / step))
        let cell = bin(d.center)
        for y in max(0, cell.y - span)...min(rows - 1, cell.y + span) {
            for x in max(0, cell.x - span)...min(columns - 1, cell.x + span) {
                for i in buckets[y * columns + x] {
                    let a = drops[i]
                    let limit = a.bound + d.bound + 0.018
                    if length_squared(d.center - a.center) < limit * limit { return false }
                }
            }
        }
        buckets[cell.y * columns + cell.x].append(drops.count)
        drops.append(d)
        largest = max(largest, d.bound)
        return true
    }

    /// Weighted Voronoi cells partition the plane without superposing an
    /// air/glass surface on a water/glass interface. The power bisector
    /// cannot cut either circle because their bounding discs are disjoint.
    func polygon(for index: Int) -> [XY] {
        let d = drops[index], cell = bin(d.center)
        let low = -Self.edge - d.center, high = Self.edge - d.center
        var poly = [low, XY(high.x, low.y), high, XY(low.x, high.y)]
        var next = [XY]()
        next.reserveCapacity(16)
        for ring in 0...max(columns, rows) {
            for y in max(0, cell.y - ring)...min(rows - 1, cell.y + ring) {
                for x in max(0, cell.x - ring)...min(columns - 1, cell.x + ring) {
                    if max(abs(x - cell.x), abs(y - cell.y)) != ring { continue }
                    for other in buckets[y * columns + x] where other != index {
                        let bead = drops[other]
                        let axis = bead.center - d.center
                        let right = 0.5 * (length_squared(axis) + d.bound * d.bound - bead.bound * bead.bound)
                        guard poly.contains(where: { dot(axis, $0) > right }) else { continue }
                        next.removeAll(keepingCapacity: true)
                        var previous = poly[poly.count - 1]
                        var margin = dot(axis, previous) - right
                        for v in poly {
                            let delta = dot(axis, v) - right
                            if (margin > 0) != (delta > 0) {
                                next.append(previous + (v - previous) * (margin / (margin - delta)))
                            }
                            if delta <= 0 { next.append(v) }
                            previous = v
                            margin = delta
                        }
                        swap(&poly, &next)
                    }
                }
            }
            // Any unvisited site is at least ring*step away. Even with the
            // largest weight it cannot clip a point inside this radius.
            let reach = sqrt(poly.reduce(0.0) { max($0, length_squared($1)) })
            let unseen = Double(ring) * step
            if unseen > reach + sqrt(reach * reach + largest * largest - d.bound * d.bound) { break }
        }
        return poly
    }
}
