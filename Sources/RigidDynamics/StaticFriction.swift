import simd

// An isolated body in full face contact with a fixed support can be solved in one step.
// Find a normal center of pressure and two tangential impulses whose wrench exactly
// cancels the incoming momentum. Reject the solution unless both points lie on the
// contact patch and both impulses lie inside Coulomb cones. No velocity cutoff or sleep.
struct SupportWrench {
    let first: Contact
    let second: Contact?
}

func staticFriction(
    _ pair: Pair, hits: [Hit], bodies: [RigidBody], slop: Double, dt: Double, threshold: Double
) -> SupportWrench? {
    guard hits.count == 4 else { return nil }
    let i = bodies[pair.a].movable ? pair.a : pair.b
    let j = i == pair.a ? pair.b : pair.a
    let body = bodies[i], base = bodies[j]
    guard case let .box(extents) = body.collider, case let .box(footing) = base.collider,
        base.motion == .fixed, body.active
    else { return nil }
    let sign = i == pair.b ? 1.0 : -1.0
    let n = hits[0].normal * sign
    let face = abs(base.orientation.inverse.act(n))
    let axis = face.x >= face.max() ? 0 : (face.y >= face.z ? 1 : 2)
    guard face[axis] > 1 - 1e-14 else { return nil }
    let height = dot(body.position - base.position, n) - footing[axis]
    guard height > 0 else { return nil }
    // Any separating corner, restitution or unresolved position correction
    // requires the coupled iterative solver. Match its split-impulse tolerance.
    let limit = slop + 1e-7 * dt / 0.82
    let elastic = max(body.restitution, base.restitution) > 0
    var depth = 0.0
    for hit in hits {
        guard hit.depth >= 0, hit.depth <= limit, hit.normal == hits[0].normal else { return nil }
        if elastic {
            let velocity = body.velocity + cross(body.angularVelocity, hit.point - body.position)
            if dot(velocity, n) < -threshold { return nil }
        }
        depth += 0.25 * hit.depth
    }

    let impulse = -body.velocity / body.inverseMass
    let load = dot(impulse, n)
    guard load > 0 else { return nil }
    let friction = impulse - load * n
    let bound = body.friction * base.friction * load * load
    guard length_squared(friction) <= bound else { return nil }
    let angular = -body.orientation.act(body.orientation.inverse.act(body.angularVelocity) / body.inverseInertia)
    // r = offset - height * n. Solve n × (r × impulse) = n × angular.
    let offset = (cross(n, angular) - height * friction) / load
    let r = offset - n * height
    let center = body.position + r
    let spin = dot(n, angular - cross(r, impulse))

    func contained(_ p: Vec) -> Bool {
        all(abs(body.orientation.inverse.act(p - body.position)) .<= extents + 1e-10)
            && all(abs(base.orientation.inverse.act(p - base.position)) .<= footing + 1e-10)
    }
    func reaction(_ p: Vec, _ tangential: Vec, _ fraction: Double) -> Contact {
        Contact(
            a: pair.a, b: pair.b, point: p, normal: hits[0].normal, penetration: depth,
            impulse: load * fraction, frictionVector: tangential * (fraction * sign))
    }
    if spin == 0 {
        guard contained(center) else { return nil }
        return SupportWrench(first: reaction(center, friction, 1), second: nil)
    }

    // A pair of equal and opposite shear forces supplies the remaining torque.
    let radius = extents.min() * 0.75
    let tangent = perpendicular(n)
    let shear = cross(n, tangent) * (spin / radius)
    let a = center + tangent * radius, b = center - tangent * radius
    guard length_squared(friction + shear) <= bound, length_squared(friction - shear) <= bound,
        contained(a), contained(b)
    else { return nil }
    return SupportWrench(first: reaction(a, friction + shear, 0.5), second: reaction(b, friction - shear, 0.5))
}
