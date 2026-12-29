import simd

struct Bounds {
    let min, max: Vec
    let index: Int

    init(_ body: RigidBody, index: Int, dt: Double) {
        self.index = index
        let half: Vec
        switch body.collider {
        case let .sphere(radius): half = Vec(repeating: radius)
        case let .box(e):
            let m = Mat(body.orientation)
            half = abs(m[0]) * e.x + abs(m[1]) * e.y + abs(m[2]) * e.z
        case let .capsule(radius, h):
            half = abs(body.orientation.act([0, h, 0])) + radius
        }
        let end = body.position + body.velocity * dt
        min = simd_min(body.position, end) - half - 0.00075
        max = simd_max(body.position, end) + half + 0.00075
    }

    func intersects(_ other: Bounds) -> Bool {
        all(min .<= other.max) && all(max .>= other.min)
    }
}

struct Pair: Hashable, Sendable, Comparable {
    let a, b: Int

    init(_ i: Int, _ j: Int) { a = min(i, j); b = max(i, j) }

    static func < (l: Pair, r: Pair) -> Bool { l.a == r.a ? l.b < r.b : l.a < r.a }
}

/// Sweep along the axis with the largest variance. Ties are ordered by insertion index.
func candidates(_ bodies: [RigidBody], sweptFor dt: Double = 0) -> [Pair] {
    guard bodies.count > 1 else { return [] }
    var sum = Vec.zero, squares = Vec.zero
    var bounds = [Bounds]()
    bounds.reserveCapacity(bodies.count)
    for i in bodies.indices {
        let b = bodies[i]
        sum += b.position
        squares += b.position * b.position
        bounds.append(Bounds(b, index: i, dt: dt))
    }
    let variance = squares - sum * sum / Double(bodies.count)
    let axis = variance.x >= variance.max() ? 0 : (variance.y >= variance.z ? 1 : 2)
    bounds.sort {
        let a = $0.min[axis], b = $1.min[axis]
        return a == b ? $0.index < $1.index : a < b
    }
    var result = [Pair]()
    for i in bounds.indices {
        let left = bounds[i], a = bodies[left.index]
        for j in (i + 1)..<bounds.count {
            let right = bounds[j]
            if right.min[axis] > left.max[axis] { break }
            if !left.intersects(right) { continue }
            let b = bodies[right.index]
            if !a.movable && !b.movable { continue }
            if !a.active && !b.active && a.motion != .kinematic && b.motion != .kinematic { continue }
            if a.mask & b.category == 0 || b.mask & a.category == 0 { continue }
            if dt > 0 && !a.continuous && !b.continuous { continue }
            result.append(Pair(left.index, right.index))
        }
    }
    result.sort()
    return result
}
