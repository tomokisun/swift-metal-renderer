import Foundation
import simd

struct Hit: Sendable {
    let point: Vec
    let normal: Vec
    let depth: Double

    var reversed: Hit { Hit(point: point, normal: -normal, depth: depth) }
}

struct OrientedBox {
    let center: Vec
    let basis: Mat
    let half: Vec

    init(_ body: RigidBody) {
        center = body.position
        basis = Mat(body.orientation)
        half = body.collider.dimensions
    }

    func radius(along n: Vec) -> Double {
        dot(half, abs(basis.transpose * n))
    }

    func support(_ dir: Vec, excluding axis: Int = -1) -> Vec {
        var p = center
        for i in 0..<3 where i != axis {
            p += basis[i] * (dot(basis[i], dir) >= 0 ? half[i] : -half[i])
        }
        return p
    }
}

private func sphereSphere(_ a: Vec, _ ra: Double, _ b: Vec, _ rb: Double) -> Hit? {
    let diff = b - a
    let d = length(diff)
    let depth = ra + rb - d
    guard depth >= -1e-8 else { return nil }
    let n = normalized(diff)
    return Hit(point: a + n * (ra - depth * 0.5), normal: n, depth: max(0, depth))
}

private func sphereBox(_ p: Vec, _ radius: Double, _ box: OrientedBox) -> Hit? {
    let local = box.basis.transpose * (p - box.center)
    let q = simd_clamp(local, -box.half, box.half)
    let diff = q - local
    let d = length(diff)
    if d > radius + 1e-8 { return nil }
    if d > 1e-11 {
        let n = box.basis * (diff / d)
        return Hit(point: p + n * ((radius + d) * 0.5), normal: n, depth: max(0, radius - d))
    }
    // The center is inside. Choose the shortest route to the outside.
    let gap = box.half - abs(local)
    let axis = gap.x <= gap.min() ? 0 : (gap.y <= gap.z ? 1 : 2)
    let n = box.basis[axis] * (local[axis] < 0 ? 1.0 : -1.0)
    return Hit(point: p - n * gap[axis], normal: n, depth: radius + gap[axis])
}

private func edgePoints(_ a: Vec, _ da: Vec, _ b: Vec, _ db: Vec) -> (Vec, Vec) {
    let r = a - b
    let aa = dot(da, da), bb = dot(db, db), ab = dot(da, db)
    let ar = dot(da, r), br = dot(db, r)
    let det = aa * bb - ab * ab
    var s = det > 1e-16 ? min(1, max(0, (ab * br - bb * ar) / det)) : 0
    let t = bb > 1e-16 ? min(1, max(0, (ab * s + br) / bb)) : 0
    if aa > 1e-16 { s = min(1, max(0, (ab * t - ar) / aa)) }
    return (a + s * da, b + t * db)
}

private func clipped(_ polygon: [Vec], against normal: Vec, limit: Double) -> [Vec] {
    guard var prev = polygon.last else { return [] }
    var result = [Vec]()
    result.reserveCapacity(polygon.count + 1)
    var a = dot(prev, normal) - limit
    for next in polygon {
        let b = dot(next, normal) - limit
        if (a > 0) != (b > 0) { result.append(prev + (next - prev) * (a / (a - b))) }
        if b <= 0 { result.append(next) }
        prev = next
        a = b
    }
    return result
}

// Clip the incident face to the reference face's four side planes. Keep a broad
// support polygon even when two rotated faces intersect in an octagon.
private func faceContacts(_ ref: OrientedBox, _ other: OrientedBox, _ axis: Int, _ n: Vec) -> [Hit] {
    let distances = other.basis.transpose * n
    let weights = abs(distances)
    let i = weights.x >= weights.max() ? 0 : (weights.y >= weights.z ? 1 : 2)
    let a = (i + 1) % 3, b = (i + 2) % 3
    let u = other.basis[a] * other.half[a], v = other.basis[b] * other.half[b]
    let c = other.center + other.basis[i] * (distances[i] > 0 ? -other.half[i] : other.half[i])
    var face = [c - u - v, c + u - v, c + u + v, c - u + v]
    for j in 0..<3 where j != axis {
        let tangent = ref.basis[j]
        let offset = dot(tangent, ref.center)
        face = clipped(face, against: tangent, limit: offset + ref.half[j])
        face = clipped(face, against: -tangent, limit: ref.half[j] - offset)
    }
    let height = dot(ref.center, n) + ref.half[axis]
    var hits = [Hit]()
    for p in face {
        let d = height - dot(p, n)
        if d >= -0.0015 {
            let point = p + n * (d * 0.5)
            if !hits.contains(where: { length_squared($0.point - point) < 1e-16 }) {
                hits.append(Hit(point: point, normal: n, depth: d))
            }
        }
    }
    if hits.count <= 4 { return hits }
    var selected = [hits.removeFirst()]
    while selected.count < 4 {
        func score(_ p: Vec) -> Double {
            selected.reduce(Double.infinity) { min($0, length_squared(p - $1.point)) }
        }
        let index = hits.indices.max { score(hits[$0].point) < score(hits[$1].point) }!
        selected.append(hits.remove(at: index))
    }
    return selected
}

// If the entire projected footprint fits a larger face, its side planes cannot
// clip the contact. Treat the supporting face as a plane and avoid testing
// the nine edge pairs. A deep overlap still goes through the full SAT.
private func faceInterior(_ a: OrientedBox, _ b: OrientedBox) -> [Hit]? {
    let center = a.basis.transpose * (b.center - a.center)
    let gap = abs(center) - a.half
    let i = gap.x >= gap.max() ? 0 : (gap.y >= gap.z ? 1 : 2)
    if gap[i] <= 0 { return nil }
    let n = center[i] >= 0 ? a.basis[i] : -a.basis[i]
    let depth = b.radius(along: n) - gap[i]
    if depth < -0.0015 { return [] }
    if depth > min(2 * a.half[i], b.half.min()) * 0.5 { return nil }
    for j in 0..<3 where i != j {
        if gap[j] + b.radius(along: a.basis[j]) >= -max(0, depth) { return nil }
    }
    let local = b.basis.transpose * n
    let absN = abs(local)
    let h = absN.x >= absN.max() ? 0 : (absN.y >= absN.z ? 1 : 2)
    let u = (h + 1) % 3, v = (h + 2) % 3
    let c = b.center + b.basis[h] * (local[h] >= 0 ? -b.half[h] : b.half[h])
    let x = b.basis[u] * b.half[u], y = b.basis[v] * b.half[v]
    let height = dot(a.center, n) + a.half[i]
    var hits = [Hit]()
    hits.reserveCapacity(4)
    for index in 0..<4 {
        let p = c + (index & 1 == 0 ? -x : x) + (index & 2 == 0 ? -y : y)
        let d = height - dot(n, p)
        if d >= -0.0015 { hits.append(Hit(point: p + n * (0.5 * d), normal: n, depth: d)) }
    }
    return hits.isEmpty ? nil : hits
}

private func boxBox(_ a: OrientedBox, _ b: OrientedBox) -> [Hit] {
    if a.half.max() > 2 * b.half.max(), let patch = faceInterior(a, b) { return patch }
    if b.half.max() > 2 * a.half.max(), let patch = faceInterior(b, a) { return patch.map(\.reversed) }
    let diff = b.center - a.center
    var overlap = Double.infinity, normal = Vec.zero
    var id = 0
    func test(_ axis: Vec, _ index: Int) -> Bool {
        let squared = length_squared(axis)
        if squared < 1e-14 { return true }
        let n = axis / sqrt(squared)
        let separation = dot(n, diff)
        let depth = a.radius(along: n) + b.radius(along: n) - abs(separation)
        if depth < -0.0015 { return false }
        // Prefer a face manifold to a numerically equivalent edge.
        let tolerance = index < 6 ? 1e-5 : max(0.0015, 0.025 * depth)
        if depth + tolerance < overlap {
            overlap = depth
            normal = separation >= 0 ? n : -n
            id = index
        }
        return true
    }
    for i in 0..<3 {
        if !test(a.basis[i], i) || !test(b.basis[i], i + 3) { return [] }
    }
    for i in 0..<3 {
        for j in 0..<3 where !test(cross(a.basis[i], b.basis[j]), 6 + i * 3 + j) { return [] }
    }
    if id < 6 {
        let hits = id < 3 ? faceContacts(a, b, id, normal) : faceContacts(b, a, id - 3, -normal).map(\.reversed)
        if !hits.isEmpty { return hits }
        return [Hit(point: (a.support(normal) + b.support(-normal)) * 0.5, normal: normal, depth: overlap)]
    }
    let i = (id - 6) / 3, j = (id - 6) % 3
    let p = a.support(normal, excluding: i), q = b.support(-normal, excluding: j)
    let u = a.basis[i] * a.half[i], v = b.basis[j] * b.half[j]
    let (left, right) = edgePoints(p - u, 2 * u, q - v, 2 * v)
    return [Hit(point: (left + right) * 0.5, normal: normal, depth: overlap)]
}

private func capsuleBox(_ a: RigidBody, _ radius: Double, _ h: Double, _ b: OrientedBox) -> [Hit] {
    let half = a.orientation.act([0, h, 0])
    let start = b.basis.transpose * (a.position - half - b.center)
    let delta = b.basis.transpose * (2 * half)
    // On each interval, distance to the clamped box is a single quadratic.
    let cuts = boxCrossings(start, delta, b.half)
    var candidates = [0.0, 1.0]
    for i in 1..<cuts.count {
        let lo = cuts[i - 1], hi = cuts[i]
        let (offset, rate) = distanceTerms(start, delta, b.half, (lo + hi) / 2)
        let d2 = dot(rate, rate)
        if d2 > 1e-16 {
            candidates.append(min(hi, max(lo, -dot(offset, rate) / d2)))
        } else {
            candidates += [lo, hi]
        }
    }
    let hits = candidates.compactMap { t in sphereBox(a.position + (2 * t - 1) * half, radius, b) }
    guard let deepest = hits.max(by: { $0.depth < $1.depth }) else { return [] }
    let parallel = hits.filter { dot($0.normal, deepest.normal) > 0.99 }
    let ordered = parallel.sorted { dot($0.point, half) < dot($1.point, half) }
    if let start = ordered.first, let end = ordered.last, length_squared(end.point - start.point) > 1e-12 {
        return [start, end]
    }
    return [deepest]
}

func contacts(_ a: RigidBody, _ b: RigidBody) -> [Hit] {
    func one(_ hit: Hit?) -> [Hit] { hit.map { [$0] } ?? [] }
    switch (a.collider, b.collider) {
    case let (.sphere(ra), .sphere(rb)): return one(sphereSphere(a.position, ra, b.position, rb))
    case let (.sphere(r), .box): return one(sphereBox(a.position, r, OrientedBox(b)))
    case let (.box, .sphere(r)): return one(sphereBox(b.position, r, OrientedBox(a))?.reversed)
    case (.box, .box): return boxBox(OrientedBox(a), OrientedBox(b))
    case let (.capsule(r, h), .box): return capsuleBox(a, r, h, OrientedBox(b))
    case let (.box, .capsule(r, h)): return capsuleBox(b, r, h, OrientedBox(a)).map(\.reversed)
    case let (.capsule(ra, h), .sphere(rb)):
        let dir = a.orientation.act([0, 1, 0])
        let t = max(-h, min(h, dot(dir, b.position - a.position)))
        return one(sphereSphere(a.position + t * dir, ra, b.position, rb))
    case (.sphere, .capsule): return contacts(b, a).map(\.reversed)
    case let (.capsule(ra, ha), .capsule(rb, hb)):
        let u = a.orientation.act([0, ha, 0]), v = b.orientation.act([0, hb, 0])
        let (p, q) = edgePoints(a.position - u, 2 * u, b.position - v, 2 * v)
        return one(sphereSphere(p, ra, q, rb))
    }
}

// A uniform normal load through the centers of mass produces no torque. For a
// level support patch with no spin or slip, its resultant is sufficient. Once
// the contact tilts, slides or receives torque, solve the individual points.
func pressureContacts(_ a: RigidBody, _ b: RigidBody, hits: [Hit]) -> [Hit] {
    guard hits.count > 1, let ref = hits.first else { return hits }
    let n = ref.normal
    guard length_squared(a.angularVelocity) + length_squared(b.angularVelocity) < 1e-16,
        length_squared(cross(a.velocity - b.velocity, n)) < 1e-16,
        hits.allSatisfy({ abs($0.depth - ref.depth) < 1e-9 && dot($0.normal, n) > 0.999999 })
    else { return hits }
    let center = hits.reduce(Vec.zero) { $0 + $1.point } / Double(hits.count)
    if a.movable && length_squared(cross(center - a.position, n)) > 1e-16 { return hits }
    if b.movable && length_squared(cross(center - b.position, n)) > 1e-16 { return hits }
    return [Hit(point: center, normal: n, depth: ref.depth)]
}
