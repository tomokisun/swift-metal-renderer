import Foundation
import simd

/// A deterministic fixed-step rigid-body simulation using SI units.
public struct PhysicsWorld: Sendable {
    /// Gravity in meters per second squared.
    public var gravity: SIMD3<Double> {
        didSet {
            if gravity != oldValue {
                for i in bodies.indices where bodies[i].isSleeping { bodies[i].wake() }
                cached.removeAll(keepingCapacity: true)
            }
        }
    }
    /// The time interval for a single integration step.
    public let timeStep: Double
    /// The number of velocity solver sweeps per step.
    public let iterations: Int
    /// Whether stationary bodies are eligible for sleeping.
    public var allowsSleeping: Bool
    /// The current body states, indexed by the IDs returned by add.
    public private(set) var bodies = [RigidBody]()
    /// The joints in insertion order.
    public private(set) var joints = [Joint]()
    /// The contacts produced by the most recent step, including swept impacts.
    public private(set) var contacts = [Contact]()
    /// The count of completed fixed steps.
    public private(set) var tick: UInt64 = 0
    /// The unsimulated fraction of a step after advancing the display clock.
    public private(set) var remainder: Double = 0
    /// The minimum speed needed to bounce instead of settling.
    public var bounceThreshold: Double = 0.3
    /// Penetration tolerance in meters before the position solver applies a correction.
    public var slop: Double = 0.00005

    private var cached = [Contact]()
    private var excluded = Set<Pair>()
    private var usesCCD = false

    /// Creates a fixed-step world. Use the same parameters and insertion order for repeatable runs.
    public init(
        gravity: SIMD3<Double> = [0, -9.81, 0], timeStep: Double = 1.0 / 120, iterations: Int = 24,
        allowsSleeping: Bool = true
    ) {
        precondition(timeStep.isFinite && timeStep > 0 && iterations > 0)
        self.gravity = gravity
        self.timeStep = timeStep
        self.iterations = iterations
        self.allowsSleeping = allowsSleeping
    }

    /// Inserts a body and returns its stable index.
    @discardableResult
    public mutating func add(_ body: RigidBody) -> Int {
        let id = bodies.count
        bodies.append(body)
        usesCCD = usesCCD || body.continuous
        return id
    }

    /// Connects two existing bodies.
    public mutating func add(_ joint: Joint) {
        precondition(bodies.indices.contains(joint.a) && bodies.indices.contains(joint.b))
        joints.append(joint)
        if !joint.allowsCollision { excluded.insert(Pair(joint.a, joint.b)) }
        bodies[joint.a].wake()
        bodies[joint.b].wake()
    }

    /// Applies an impulse in newton seconds, optionally at a world-space point.
    public mutating func applyImpulse(_ impulse: SIMD3<Double>, to id: Int, at point: SIMD3<Double>? = nil) {
        guard bodies[id].movable else { return }
        var b = bodies[id]
        b.wake()
        b.velocity += impulse * b.inverseMass
        if let point { b.angularVelocity += b.tensor * cross(point - b.position, impulse) }
        bodies[id] = b
    }

    /// Sets the world velocity of a moving body and wakes it.
    public mutating func setVelocity(_ velocity: SIMD3<Double>, angular: SIMD3<Double> = .zero, for id: Int) {
        guard bodies[id].motion != .fixed else { return }
        bodies[id].wake()
        bodies[id].velocity = velocity
        bodies[id].angularVelocity = angular
    }

    /// Casts a ray and returns the nearest entry point on a matching layer.
    public func castRay(
        origin: SIMD3<Double>, direction: SIMD3<Double>, maxDistance: Double = .infinity,
        mask: UInt32 = .max
    ) -> RayHit? {
        guard length_squared(direction) > 1e-24, maxDistance >= 0 else { return nil }
        let d = normalize(direction)
        var nearest: RayHit?
        for i in bodies.indices where bodies[i].category & mask != 0 {
            if let hit = rayHit(bodies[i], i, origin, d, nearest?.distance ?? maxDistance) { nearest = hit }
        }
        return nearest
    }

    /// Advances the fixed clock, retaining any fractional step for the next call.
    @discardableResult
    public mutating func advance(by seconds: Double) -> Int {
        guard seconds.isFinite && seconds >= 0 else { return 0 }
        remainder += seconds
        let count = Int((remainder / timeStep + 1e-10).rounded(.down))
        remainder = max(0, remainder - Double(count) * timeStep)
        for _ in 0..<count { step() }
        return count
    }

    /// Integrates exactly one time step.
    public mutating func step() {
        contacts.removeAll(keepingCapacity: true)
        tick &+= 1
        let kick = gravity * timeStep
        if !allowsSleeping {
            for i in bodies.indices where bodies[i].isSleeping { bodies[i].wake() }
        }
        guard bodies.contains(where: { $0.active || $0.motion == .kinematic }) else { return }
        if joints.isEmpty && !usesCCD,
            let solution = solveSupports(bodies, gravity: gravity, dt: timeStep, slop: slop)
        {
            contacts = solution.contacts
            cached.removeAll(keepingCapacity: true)
            let up = -normalize(gravity)
            for i in bodies.indices where bodies[i].active {
                let shift = solution.shifts[i]
                if shift.isFinite {
                    bodies[i].position += up * shift
                    bodies[i].velocity = .zero
                    if allowsSleeping {
                        bodies[i].idleTime += timeStep
                        bodies[i].isSleeping = bodies[i].idleTime >= 0.65
                    }
                } else {
                    bodies[i].position += (bodies[i].velocity + kick * 0.5) * timeStep
                    bodies[i].velocity += kick
                }
            }
            return
        }
        // Resolve resting contacts before drift. Trapezoidal integration cancels
        // acceleration on supported bodies and is exact for ballistic flight.
        var halfChange = bodies.map(\.velocity)
        for i in bodies.indices where bodies[i].active { bodies[i].velocity += kick }
        solve()
        let limit = 4 * length_squared(kick)
        for i in bodies.indices {
            guard bodies[i].active else { halfChange[i] = .zero; continue }
            let dv = bodies[i].velocity - halfChange[i]
            // Impacts act instantaneously, unlike gravity or the resting reaction.
            let half = (length_squared(dv) > limit ? kick : dv) * 0.5
            bodies[i].velocity -= half
            halfChange[i] = half
        }
        if usesCCD { sweepAndAdvance() } else { drift(timeStep) }
        for i in bodies.indices where bodies[i].active { bodies[i].velocity += halfChange[i] }
    }

    private mutating func drift(_ dt: Double) {
        for i in bodies.indices { bodies[i].integrate(dt) }
    }

    private mutating func sweepAndAdvance() {
        var remaining = timeStep
        var ignored = Set<Pair>()
        // Resolve impacts at their time of entry, then integrate the residual time.
        // A cap protects the real-time loop from zero-time cycles in confined spaces.
        for _ in 0..<32 {
            var chosen: Pair?, fraction = Double.infinity
            for pair in candidates(bodies, sweptFor: remaining)
            where !excluded.contains(pair) && !ignored.contains(pair) {
                let a = bodies[pair.a], b = bodies[pair.b]
                let t = firstContact(a, b, remaining) ?? firstContact(b, a, remaining)
                if let t, t < fraction { fraction = t; chosen = pair }
            }
            guard let pair = chosen else { break }
            let dt = remaining * fraction
            if dt > 0 { drift(dt); remaining -= dt; ignored.removeAll(keepingCapacity: true) }
            ignored.insert(pair)
            let a = pair.a, b = pair.b
            guard let hit = RigidDynamics.contacts(bodies[a], bodies[b]).first else { continue }
            let n = hit.normal
            let ra = hit.point - bodies[a].position, rb = hit.point - bodies[b].position
            let v =
                bodies[b].velocity + cross(bodies[b].angularVelocity, rb)
                - bodies[a].velocity - cross(bodies[a].angularVelocity, ra)
            let speed = dot(n, v)
            guard speed < -1e-9 else { continue }
            let axis = Jacobian(pair: pair, ra: ra, rb: rb, normal: n, a: Mass(bodies[a]), b: Mass(bodies[b]))
            let restitution = -speed > bounceThreshold ? max(bodies[a].restitution, bodies[b].restitution) : 0
            let magnitude = -(1 + restitution) * speed * axis.effectiveMass
            var impulse = n * magnitude
            let slip = v - n * speed
            if length_squared(slip) > 1e-15 {
                let t = normalize(slip)
                let tangent = Jacobian(
                    pair: pair, ra: ra, rb: rb, normal: t, a: Mass(bodies[a]), b: Mass(bodies[b]))
                let friction = sqrt(bodies[a].friction * bodies[b].friction)
                impulse -= min(friction * magnitude, length(slip) * tangent.effectiveMass) * t
            }
            applyImpulse(-impulse, to: a, at: hit.point)
            applyImpulse(impulse, to: b, at: hit.point)
            contacts.append(
                Contact(
                    a: a, b: b, point: hit.point, normal: n, penetration: hit.depth,
                    impulse: magnitude, frictionVector: impulse - n * magnitude))
            if remaining <= 1e-14 { break }
        }
        drift(remaining)
    }

    private mutating func wakePair(_ pair: Pair) {
        let i = pair.a, j = pair.b
        let a = bodies[i].active || bodies[i].motion == .kinematic
        let b = bodies[j].active || bodies[j].motion == .kinematic
        if a && bodies[j].isSleeping { bodies[j].wake() }
        if b && bodies[i].isSleeping { bodies[i].wake() }
    }

    private mutating func solve() {
        let masses = bodies.map(Mass.init)
        var velocity = bodies.map { Velocity(linear: $0.velocity, angular: $0.angularVelocity) }
        var rows = [ContactConstraint]()
        rows.reserveCapacity(cached.count)
        var cursor = 0
        var jointRows = [JointRow]()
        for joint in joints {
            wakePair(Pair(joint.a, joint.b))
            if bodies[joint.a].active || bodies[joint.b].active {
                jointRows += joint.constraints(bodies, masses, dt: timeStep)
            }
        }
        let pairs = candidates(bodies)
        var connections = Array(repeating: 0, count: bodies.count)
        for pair in pairs {
            connections[pair.a] += 1
            connections[pair.b] += 1
        }
        for joint in joints {
            connections[joint.a] += 1
            connections[joint.b] += 1
        }
        for pair in pairs where !excluded.contains(pair) {
            let patch = RigidDynamics.contacts(bodies[pair.a], bodies[pair.b])
            guard !patch.isEmpty else { continue }
            wakePair(pair)
            let moving = bodies[pair.a].movable ? pair.a : pair.b
            if connections[moving] == 1,
                let solution = staticFriction(
                    pair, hits: patch, bodies: bodies, slop: slop, dt: timeStep, threshold: bounceThreshold)
            {
                velocity[moving] = Velocity()
                bodies[moving].velocity = .zero
                bodies[moving].angularVelocity = .zero
                contacts.append(solution.first)
                if let other = solution.second { contacts.append(other) }
                continue
            }
            let hits = pressureContacts(bodies[pair.a], bodies[pair.b], hits: patch)
            while cursor < cached.count && Pair(cached[cursor].a, cached[cursor].b) < pair { cursor += 1 }
            let start = cursor
            while cursor < cached.count && cached[cursor].a == pair.a && cached[cursor].b == pair.b { cursor += 1 }
            var used: UInt = 0
            let size = min(bodies[pair.a].collider.dimensions.max(), bodies[pair.b].collider.dimensions.max())
            for hit in hits {
                var c = ContactConstraint(
                    pair: pair, hit: hit, bodies: bodies, masses: masses, dt: timeStep,
                    slop: slop, threshold: bounceThreshold)
                var best = 0.0225 * size * size, match: Int?
                for i in start..<cursor where used & (1 << (i - start)) == 0 {
                    let old = cached[i]
                    let distance = length_squared(old.point - hit.point)
                    if dot(old.normal, hit.normal) > 0.95 && distance < best {
                        match = i; best = distance
                    }
                }
                if let match, c.rebound <= 0 {
                    used |= 1 << (match - start)
                    velocity.withUnsafeMutableBufferPointer { c.warmStart(cached[match], velocity: $0) }
                }
                rows.append(c)
            }
        }
        cached.removeAll(keepingCapacity: true)
        guard !rows.isEmpty || !jointRows.isEmpty else {
            if allowsSleeping && !contacts.isEmpty { settle() }
            return
        }
        var bias = Array(repeating: Velocity(), count: bodies.count)
        let needsSeparation = rows.contains { $0.correction > 1e-7 } || !jointRows.isEmpty
        rows.withUnsafeMutableBufferPointer { constraints in
            velocity.withUnsafeMutableBufferPointer { v in
                for _ in 0..<iterations {
                    var residual = 0.0
                    for row in jointRows { row.resolve(v) }
                    for i in constraints.indices {
                        residual = max(residual, constraints[i].resolve(velocity: v))
                    }
                    if jointRows.isEmpty && residual < 1e-8 { break }
                }
            }
            if needsSeparation {
                bias.withUnsafeMutableBufferPointer { v in
                    for _ in 0..<max(3, iterations / 2) {
                        for row in jointRows { row.resolve(v, target: row.correction) }
                        var residual = 0.0
                        for i in constraints.indices { residual = max(residual, constraints[i].separate(v)) }
                        if jointRows.isEmpty && residual < 1e-8 { break }
                    }
                }
            }
        }
        for i in bodies.indices where bodies[i].active {
            bodies[i].velocity = velocity[i].linear
            bodies[i].angularVelocity = velocity[i].angular
            bodies[i].position += bias[i].linear * timeStep
            bodies[i].rotate(bias[i].angular * timeStep)
        }
        for row in rows { cached.append(row.result) }
        contacts += cached
        if allowsSleeping { settle() }
    }

    // Sleep whole connected islands. A fixed floor must not join unrelated stacks.
    private mutating func settle() {
        var parent = Array(bodies.indices)
        func root(_ i: Int) -> Int {
            var r = i
            while parent[r] != r { r = parent[r] }
            return r
        }
        func link(_ i: Int, _ j: Int) {
            guard bodies[i].movable && bodies[j].movable else { return }
            let a = root(i), b = root(j)
            parent[max(a, b)] = min(a, b)
        }
        for c in cached { link(c.a, c.b) }
        for j in joints { link(j.a, j.b) }
        var ready = Array(repeating: true, count: bodies.count)
        for i in bodies.indices where bodies[i].active {
            let b = bodies[i]
            let speed2 = length_squared(b.velocity) + length_squared(b.angularVelocity) * b.spinScale * b.spinScale
            bodies[i].idleTime = speed2 < 0.0004 ? b.idleTime + timeStep : 0
            if bodies[i].idleTime < 0.65 { ready[root(i)] = false }
        }
        for i in bodies.indices where bodies[i].active && ready[root(i)] {
            bodies[i].isSleeping = true
            bodies[i].velocity = .zero
            bodies[i].angularVelocity = .zero
        }
    }
}
