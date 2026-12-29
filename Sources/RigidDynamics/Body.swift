import Foundation
import simd

typealias Vec = SIMD3<Double>
typealias Mat = simd_double3x3

func normalized(_ v: Vec, fallback: Vec = [0, 1, 0]) -> Vec {
    let d = length_squared(v)
    return d > 1e-24 && d.isFinite ? v / sqrt(d) : fallback
}

func perpendicular(_ n: Vec) -> Vec {
    let seed: Vec = abs(n.x) < 0.67 ? [1, 0, 0] : [0, 1, 0]
    return normalized(cross(n, seed))
}

/// A centered, convex collision shape. Distances are in meters.
public enum Collider: Sendable, Equatable {
    /// A sphere with positive radius.
    case sphere(radius: Double)
    /// An oriented box with positive half-width, half-height and half-depth.
    case box(halfExtents: SIMD3<Double>)
    /// A spherocylinder along local Y. The half length excludes the hemispheres.
    case capsule(radius: Double, halfLength: Double)

    var dimensions: Vec {
        switch self {
        case .box(let e): return e
        case .sphere(let r): return Vec(repeating: r)
        case .capsule(let r, let h): return Vec(r, r + h, r)
        }
    }

    func inertia(mass: Double) -> Vec {
        switch self {
        case let .sphere(r): return Vec(repeating: 0.4 * mass * r * r)
        case let .box(e):
            let s = e * e
            return Vec(s.y + s.z, s.x + s.z, s.x + s.y) * (mass / 3)
        case let .capsule(r, h):
            // Combine a cylinder and two solid hemispheres around the center of mass.
            let cap = mass * (2 * r) / (3 * h + 2 * r)
            let tube = mass - cap
            let y = (0.5 * tube + 0.4 * cap) * r * r
            let x = tube * (r * r / 4 + h * h / 3) + cap * (0.4 * r * r + h * h + 0.75 * h * r)
            return Vec(x, y, x)
        }
    }
}

/// Whether an object remains fixed, follows a prescribed motion, or responds to forces.
public enum Motion: Sendable, Equatable {
    /// Infinite mass and zero velocity.
    case fixed
    /// Infinite mass and user-specified velocity.
    case kinematic
    /// A body with positive mass in kilograms.
    case dynamic(mass: Double)
}

/// The state of a rigid body. The shape and mass determine its local inertia.
public struct RigidBody: Sendable {
    /// The centered collision primitive.
    public let collider: Collider
    /// The integration policy.
    public let motion: Motion
    /// The center of mass in world coordinates.
    public internal(set) var position: SIMD3<Double>
    /// The local-to-world rotation.
    public internal(set) var orientation: simd_quatd
    /// Linear velocity in meters per second.
    public internal(set) var velocity: SIMD3<Double>
    /// World angular velocity in radians per second.
    public internal(set) var angularVelocity: SIMD3<Double>
    /// The coefficient of friction.
    public let friction: Double
    /// The normal coefficient of restitution.
    public let restitution: Double
    /// The bit field identifying this body for collision filtering.
    public let category: UInt32
    /// Categories this object can collide with.
    public let mask: UInt32
    /// Whether to perform swept collision detection for this sphere.
    public let continuous: Bool
    /// Whether integration is suspended while this body is at rest.
    public internal(set) var isSleeping = false

    let inverseMass: Double
    let inverseInertia: Vec
    var idleTime = 0.0
    var spinScale = 0.0
    var movable: Bool { inverseMass > 0 }
    var active: Bool { movable && !isSleeping }

    /// Creates a rigid body with zero damping. Supply finite positive dimensions and mass.
    public init(
        _ collider: Collider, motion: Motion = .dynamic(mass: 1),
        position: SIMD3<Double> = .zero, orientation: simd_quatd = simd_quatd(angle: 0, axis: [0, 1, 0]),
        velocity: SIMD3<Double> = .zero, angularVelocity: SIMD3<Double> = .zero,
        friction: Double = 0.6, restitution: Double = 0, continuous: Bool = false,
        category: UInt32 = 1, mask: UInt32 = .max
    ) {
        precondition(collider.dimensions.min() > 0 && length_squared(collider.dimensions).isFinite)
        if case let .capsule(_, h) = collider { precondition(h >= 0) }
        precondition(length_squared(position).isFinite && length_squared(velocity).isFinite)
        precondition(
            orientation.length.isFinite && orientation.length > 0 && length_squared(angularVelocity).isFinite)
        precondition(friction.isFinite && restitution.isFinite)
        self.collider = collider
        self.motion = motion
        self.position = position
        self.orientation = orientation.normalized
        self.velocity = motion == .fixed ? .zero : velocity
        self.angularVelocity = motion == .fixed ? .zero : angularVelocity
        self.friction = max(0, friction)
        self.restitution = min(1, max(0, restitution))
        self.category = category
        self.mask = mask
        self.continuous = continuous
        if case let .dynamic(mass) = motion {
            precondition(mass.isFinite && mass > 0)
            inverseMass = 1 / mass
            inverseInertia = 1 / collider.inertia(mass: mass)
        } else {
            inverseMass = 0
            inverseInertia = .zero
        }
        spinScale = collider.dimensions.max()
    }

    /// The translational and rotational kinetic energy in joules, zero for infinite mass.
    public var kineticEnergy: Double {
        guard movable else { return 0 }
        let local = orientation.inverse.act(angularVelocity)
        return 0.5 * (length_squared(velocity) / inverseMass + dot(local, local / inverseInertia))
    }

    /// Converts a local anchor to a world-space point.
    public func point(local: SIMD3<Double>) -> SIMD3<Double> {
        position + orientation.act(local)
    }

    var tensor: Mat {
        let basis = Mat(orientation)
        return basis * Mat(diagonal: inverseInertia) * basis.transpose
    }

    mutating func rotate(_ v: Vec) {
        let angle = length(v)
        if angle > 1e-13 {
            orientation = (simd_quatd(angle: angle, axis: v / angle) * orientation).normalized
        }
    }

    mutating func wake() {
        isSleeping = false
        idleTime = 0
    }

    mutating func integrate(_ dt: Double) {
        if isSleeping || motion == .fixed { return }
        position += velocity * dt
        if length_squared(angularVelocity) > 1e-20 {
            if movable && inverseInertia.max() != inverseInertia.min() {
                // A midpoint estimate conserves world angular momentum during torque-free motion.
                let momentum = orientation.act(orientation.inverse.act(angularVelocity) / inverseInertia)
                let old = orientation
                rotate(angularVelocity * (0.5 * dt))
                let mid = orientation.act(orientation.inverse.act(momentum) * inverseInertia)
                orientation = old
                rotate(mid * dt)
                angularVelocity = orientation.act(orientation.inverse.act(momentum) * inverseInertia)
            } else {
                rotate(angularVelocity * dt)
            }
        }
    }
}

/// A pair of touching shapes. Normals point from the first body toward the second.
public struct Contact: Sendable {
    /// The first body index.
    public let a: Int
    /// The second body index.
    public let b: Int
    /// The contact point in world coordinates.
    public let point: SIMD3<Double>
    /// The contact normal in world coordinates.
    public let normal: SIMD3<Double>
    /// The overlap before positional correction, in meters.
    public let penetration: Double
    /// The nonnegative normal impulse in newton seconds.
    public let impulse: Double
    let frictionVector: Vec
}
