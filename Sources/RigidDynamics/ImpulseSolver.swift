import Foundation
import simd

typealias VelocityBuffer = UnsafeMutableBufferPointer<Velocity>

struct Velocity {
    var linear = Vec.zero
    var angular = Vec.zero
    @inline(__always)
    func at(_ r: Vec) -> Vec { linear + cross(angular, r) }
}

struct Mass {
    let inverse: Double
    let tensor: Mat
    init(_ body: RigidBody) {
        inverse = body.inverseMass
        tensor = body.tensor
    }
}

struct Jacobian {
    let pair: Pair
    let ra, rb, normal: Vec
    let angularA, angularB: Vec
    let inverseA, inverseB: Double
    let effectiveMass: Double

    init(pair: Pair, ra: Vec, rb: Vec, normal: Vec, a: Mass, b: Mass, softness: Double = 0) {
        self.pair = pair
        self.ra = ra
        self.rb = rb
        self.normal = normal
        inverseA = a.inverse
        inverseB = b.inverse
        let wa = cross(ra, normal), wb = cross(rb, normal)
        angularA = a.tensor * wa
        angularB = b.tensor * wb
        let k = a.inverse + b.inverse + dot(angularA, wa) + dot(angularB, wb)
        effectiveMass = k > 1e-20 ? 1 / (k + softness) : 0
    }

    @inline(__always)
    func speed(_ v: VelocityBuffer) -> Double {
        let relative = v[pair.b].at(rb) - v[pair.a].at(ra)
        return dot(relative, normal)
    }

    @inline(__always)
    func apply(_ amount: Double, to v: VelocityBuffer) {
        if amount == 0 { return }
        if inverseA > 0 {
            v[pair.a].linear -= normal * (inverseA * amount)
            v[pair.a].angular -= angularA * amount
        }
        if inverseB > 0 {
            v[pair.b].linear += normal * (inverseB * amount)
            v[pair.b].angular += angularB * amount
        }
    }
}

struct ContactConstraint {
    let hit: Hit
    let axis, tangent, bitangent: Jacobian
    let friction, rebound: Double
    let correction: Double
    var lambda = 0.0
    var push = 0.0
    var frictionImpulse = SIMD2<Double>.zero
    let tangentInverse: simd_double2x2

    init(
        pair: Pair, hit: Hit, bodies: [RigidBody], masses: [Mass], dt: Double,
        slop: Double, threshold: Double
    ) {
        self.hit = hit
        let a = bodies[pair.a], b = bodies[pair.b]
        let n = hit.normal, t = perpendicular(n), u = cross(n, t)
        let ra = hit.point - a.position, rb = hit.point - b.position
        func row(_ direction: Vec) -> Jacobian {
            Jacobian(pair: pair, ra: ra, rb: rb, normal: direction, a: masses[pair.a], b: masses[pair.b])
        }
        axis = row(n)
        tangent = row(t)
        bitangent = row(u)
        let k = dot(tangent.angularA, cross(ra, u)) + dot(tangent.angularB, cross(rb, u))
        let x = 1 / tangent.effectiveMass, y = 1 / bitangent.effectiveMass
        let r = 1 / max(x * y - k * k, 1e-24)
        tangentInverse = simd_double2x2(columns: ([y * r, -k * r], [-k * r, x * r]))
        friction = sqrt(a.friction * b.friction)
        let rel = b.velocity + cross(b.angularVelocity, rb) - a.velocity - cross(a.angularVelocity, ra)
        let speed = dot(rel, n)
        rebound =
            hit.depth < 0 ? hit.depth / dt : (speed < -threshold ? -max(a.restitution, b.restitution) * speed : 0)
        correction = min(4.0, max(0, hit.depth - slop) * 0.82 / dt)
    }

    @inline(__always)
    mutating func warmStart(_ cached: Contact, velocity: VelocityBuffer) {
        lambda = cached.impulse
        frictionImpulse = [
            dot(cached.frictionVector, tangent.normal), dot(cached.frictionVector, bitangent.normal),
        ]
        axis.apply(lambda, to: velocity)
        tangent.apply(frictionImpulse.x, to: velocity)
        bitangent.apply(frictionImpulse.y, to: velocity)
    }

    // Clamp the accumulated impulse. Clamping the increment alone prevents the
    // next iteration from undoing an overestimate, which pumps energy into stacks.
    @inline(__always)
    mutating func resolve(velocity: VelocityBuffer) -> Double {
        let old = lambda
        lambda = max(0, old + (rebound - axis.speed(velocity)) * axis.effectiveMass)
        axis.apply(lambda - old, to: velocity)
        guard friction > 0 else { return abs(lambda - old) }

        let relative = velocity[axis.pair.b].at(axis.rb) - velocity[axis.pair.a].at(axis.ra)
        let slip = SIMD2<Double>(dot(relative, tangent.normal), dot(relative, bitangent.normal))
        let limit = friction * lambda
        var total = frictionImpulse - tangentInverse * slip
        if length_squared(total) > limit * limit { total *= limit / length(total) }
        let difference = total - frictionImpulse
        tangent.apply(difference.x, to: velocity)
        bitangent.apply(difference.y, to: velocity)
        frictionImpulse = total
        return max(abs(lambda - old), abs(difference).max())
    }

    // A separate pseudo velocity repairs penetration without changing kinetic energy.
    @inline(__always)
    mutating func separate(_ bias: VelocityBuffer) -> Double {
        let next = max(0, push + (correction - axis.speed(bias)) * axis.effectiveMass)
        let change = next - push
        axis.apply(change, to: bias)
        push = next
        return abs(change)
    }

    var result: Contact {
        let friction = tangent.normal * frictionImpulse.x + bitangent.normal * frictionImpulse.y
        return Contact(
            a: axis.pair.a, b: axis.pair.b, point: hit.point, normal: hit.normal,
            penetration: max(0, hit.depth), impulse: lambda, frictionVector: friction)
    }
}

/// A distance constraint between two anchors expressed in their bodies' local coordinates.
public struct Joint: Sendable {
    /// The first body index.
    public let a: Int
    /// The second body index.
    public let b: Int
    /// The anchor on the first body.
    public let anchorA: SIMD3<Double>
    /// The anchor on the second body.
    public let anchorB: SIMD3<Double>
    /// The target separation, or zero for a ball-and-socket joint.
    public let length: Double
    /// Whether the two connected shapes can touch.
    public let allowsCollision: Bool

    /// Creates a rod or ball joint. A length of zero keeps both anchors coincident.
    public init(
        _ a: Int, _ b: Int, anchorA: SIMD3<Double> = .zero, anchorB: SIMD3<Double> = .zero,
        length: Double = 0, allowsCollision: Bool = false
    ) {
        precondition(a != b && length >= 0 && length.isFinite)
        self.a = min(a, b)
        self.b = max(a, b)
        self.anchorA = a < b ? anchorA : anchorB
        self.anchorB = a < b ? anchorB : anchorA
        self.length = length
        self.allowsCollision = allowsCollision
    }

    func constraints(_ bodies: [RigidBody], _ masses: [Mass], dt: Double) -> [JointRow] {
        let left = bodies[a], right = bodies[b]
        let ra = left.orientation.act(anchorA), rb = right.orientation.act(anchorB)
        let delta = right.position + rb - left.position - ra
        let dirs: [Vec] = length == 0 ? [[1, 0, 0], [0, 1, 0], [0, 0, 1]] : [normalized(delta)]
        return dirs.map { n in
            let axis = Jacobian(pair: Pair(a, b), ra: ra, rb: rb, normal: n, a: masses[a], b: masses[b])
            return JointRow(axis: axis, correction: 0.8 * (length - dot(delta, n)) / dt)
        }
    }
}

struct JointRow {
    let axis: Jacobian
    let correction: Double

    @inline(__always)
    func resolve(_ velocity: VelocityBuffer, target: Double = 0) {
        axis.apply((target - axis.speed(velocity)) * axis.effectiveMass, to: velocity)
    }
}
