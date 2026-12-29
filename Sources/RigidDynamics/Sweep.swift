import Foundation
import simd

// Break a segment into intervals that share the same closest feature of an AABB.
func boxCrossings(_ p: Vec, _ v: Vec, _ e: Vec) -> [Double] {
    var times = [0.0, 1.0]
    for axis in 0..<3 where abs(v[axis]) > 1e-15 {
        let t0 = (-e[axis] - p[axis]) / v[axis]
        let t1 = (e[axis] - p[axis]) / v[axis]
        if t0 > 0 && t0 < 1 { times.append(t0) }
        if t1 > 0 && t1 < 1 { times.append(t1) }
    }
    return times.sorted()
}

func distanceTerms(_ p: Vec, _ v: Vec, _ e: Vec, _ t: Double) -> (Vec, Vec) {
    let point = p + v * t
    var a = Vec.zero, b = Vec.zero
    for i in 0..<3 where abs(point[i]) > e[i] {
        a[i] = p[i] - copysign(e[i], point[i])
        b[i] = v[i]
    }
    return (a, b)
}

private func root(_ a: Vec, _ b: Vec, _ r: Double, _ start: Double, _ stop: Double) -> Double? {
    let c = dot(a, a) - r * r
    let d = dot(a, b)
    let s = dot(b, b)
    let determinant = d * d - s * c
    guard s > 1e-24, determinant >= 0 else { return nil }
    // Use the conjugate when subtracting two nearly equal magnitudes.
    let t = d < 0 ? c / (-d + sqrt(determinant)) : (-d - sqrt(determinant)) / s
    if t >= start - 1e-12 && t <= stop + 1e-12 { return max(start, min(stop, t)) }
    return nil
}

/// Sweeping a sphere against a box is equivalent to testing a line against its
/// rounded Minkowski sum. The piecewise quadratic also covers edge and vertex hits.
func firstContact(_ a: RigidBody, _ b: RigidBody, _ dt: Double) -> Double? {
    guard case let .sphere(r) = a.collider, a.continuous else { return nil }
    let p = a.position - b.position
    let v = (a.velocity - b.velocity) * dt
    if length_squared(v) < r * r * 0.01 { return nil }
    switch b.collider {
    case let .sphere(otherRadius):
        return root(p, v, r + otherRadius, 0, 1)
    case .box, .capsule:
        let e: Vec, radius: Double
        if case let .capsule(radiusB, h) = b.collider {
            e = [0, h, 0]
            radius = r + radiusB
        } else {
            e = b.collider.dimensions
            radius = r
        }
        let local = b.orientation.inverse.act(p)
        let delta = b.orientation.inverse.act(v)
        let cuts = boxCrossings(local, delta, e)
        for i in 1..<cuts.count {
            let lower = cuts[i - 1], upper = cuts[i]
            let (a, b) = distanceTerms(local, delta, e, (lower + upper) * 0.5)
            if let t = root(a, b, radius, lower, upper) { return t }
        }
        return nil
    }
}

/// The first object encountered by a ray cast through a physics world.
public struct RayHit: Sendable {
    /// The body index.
    public let body: Int
    /// The distance measured along the normalized query direction.
    public let distance: Double
    /// The point of entry.
    public let point: SIMD3<Double>
    /// The unit surface normal.
    public let normal: SIMD3<Double>
}

func rayHit(_ body: RigidBody, _ id: Int, _ origin: Vec, _ direction: Vec, _ maxDistance: Double) -> RayHit? {
    let p = body.orientation.inverse.act(origin - body.position)
    let d = body.orientation.inverse.act(direction)
    let time: Double
    let localNormal: Vec
    switch body.collider {
    case let .box(e):
        var entry = 0.0, exit = maxDistance, n = -d
        for i in 0..<3 {
            if abs(d[i]) < 1e-14 {
                if abs(p[i]) > e[i] { return nil }
                continue
            }
            let a = (-e[i] - p[i]) / d[i], b = (e[i] - p[i]) / d[i]
            if min(a, b) > entry {
                entry = min(a, b)
                n = .zero
                n[i] = d[i] < 0 ? 1 : -1
            }
            exit = min(exit, max(a, b))
            if exit < entry { return nil }
        }
        time = entry
        localNormal = n
    case .sphere, .capsule:
        let r: Double, h: Double
        if case let .capsule(radius, length) = body.collider {
            r = radius; h = length
        } else {
            r = body.collider.dimensions.x; h = 0
        }
        let q = Vec(p.x, p.y - min(h, max(-h, p.y)), p.z)
        if dot(q, q) <= r * r { return RayHit(body: id, distance: 0, point: origin, normal: -direction) }
        var t: Double?
        if h > 0, let cylinder = root(Vec(p.x, 0, p.z), Vec(d.x, 0, d.z), r, 0, maxDistance),
            abs(p.y + d.y * cylinder) <= h
        {
            t = cylinder
        }
        for y in [-h, h] {
            if let sphere = root(p - Vec(0, y, 0), d, r, 0, maxDistance) { t = min(t ?? sphere, sphere) }
        }
        guard let t else { return nil }
        time = t
        var hit = p + t * d
        hit.y -= min(h, max(-h, hit.y))
        localNormal = normalized(hit)
    }
    return RayHit(
        body: id, distance: time, point: origin + time * direction, normal: body.orientation.act(localNormal))
}
