import simd

// For frictional bodies with no lateral motion, a planar inelastic contact
// can balance an entire load at its center of pressure. Eliminate forces from
// the leaves to the base of each support tree. The support is valid only if
// its projected resultant lies inside BOTH faces, so overhangs still topple.
// General motion, multiple supports and angled contacts use the impulse solver.
private struct Support {
    let lower: Int
    let overlap: Double
    let height: Double
}

private func containsPoint(_ p: Vec, in box: RigidBody) -> Bool {
    let local = box.orientation.inverse.act(p - box.position)
    return all(abs(local) .<= box.collider.dimensions + 1e-9)
}

struct SupportSolution {
    var contacts: [Contact]
    var shifts: [Double]
}

func solveSupports(_ bodies: [RigidBody], gravity: Vec, dt: Double, slop: Double) -> SupportSolution? {
    let g = length(gravity)
    guard g > 0 else { return nil }
    let up = -gravity / g
    var heights = [Double]()
    heights.reserveCapacity(bodies.count)
    for b in bodies {
        guard case let .box(e) = b.collider, !b.isSleeping, b.motion != .kinematic,
            b.restitution == 0, b.angularVelocity == .zero, dot(b.velocity, up) <= 0,
            length_squared(cross(b.velocity, up)) < 1e-24
        else { return nil }
        let n = abs(b.orientation.inverse.act(up))
        guard n.max() > 1 - 1e-14 else { return nil }
        heights.append(dot(n, e))
    }
    var supports = [Support?](repeating: nil, count: bodies.count)
    for pair in candidates(bodies) {
        let a = bodies[pair.a], b = bodies[pair.b]
        let d = dot(b.position - a.position, up)
        let low = d > 0 ? pair.a : pair.b
        let high = d > 0 ? pair.b : pair.a
        let lowHeight = dot(bodies[low].position, up) + heights[low]
        let overlap = heights[low] + heights[high] - abs(d)
        if overlap < -1e-11 { continue }
        // Contacts from opposite sides or a deep interpenetration need the
        // complete separating-axis test. Never assume a collision from AABBs alone.
        guard supports[high] == nil, bodies[high].movable,
            overlap < min(heights[high], heights[low]) * 0.2
        else { return nil }
        supports[high] = Support(lower: low, overlap: max(0, overlap), height: lowHeight)
    }
    var order = bodies.indices.filter { bodies[$0].movable }
    order.sort { dot(bodies[$0].position, up) > dot(bodies[$1].position, up) }
    var load = bodies.map { $0.movable ? (g * dt - dot($0.velocity, up)) / $0.inverseMass : 0 }
    var moments = bodies.indices.map { bodies[$0].position * load[$0] }
    var shifts = [Double](repeating: .nan, count: bodies.count)
    var solved = [Contact]()
    solved.reserveCapacity(order.count)
    for i in order {
        guard let support = supports[i] else { continue }
        let j = support.lower
        if bodies[j].movable && supports[j] == nil { return nil }
        let center = moments[i] / load[i]
        let point = center + dot(up * support.height - center, up) * up
        guard containsPoint(point, in: bodies[i]), containsPoint(point, in: bodies[j]) else { return nil }
        // The next step independently tests static stability under gravity.
        let n = i > j ? up : -up
        solved.append(
            Contact(
                a: min(i, j), b: max(i, j), point: point, normal: n,
                penetration: support.overlap, impulse: load[i], frictionVector: .zero))
        load[j] += load[i]
        moments[j] += moments[i]
    }
    guard !solved.isEmpty else { return nil }
    for i in order.reversed() {
        guard let s = supports[i] else { continue }
        let lowerShift = bodies[s.lower].movable ? shifts[s.lower] : 0
        shifts[i] = lowerShift + max(0, s.overlap - slop)
    }
    return SupportSolution(contacts: solved, shifts: shifts)
}
