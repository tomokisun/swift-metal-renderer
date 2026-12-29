import Testing
import simd
@testable import RigidDynamics

private let slab = Collider.box(halfExtents: [12, 0.1, 12])
private let block = Collider.box(halfExtents: [0.8, 0.4, 0.35])
private let base = RigidBody(slab, motion: .fixed, position: [0, -0.1, 0])

private func wrench(_ a: RigidBody, _ b: RigidBody) -> SupportWrench? {
    staticFriction(
        Pair(0, 1), hits: contacts(a, b), bodies: [a, b],
        slop: 0.00005, dt: 1 / 120, threshold: 0.3)
}

struct StaticFrictionTests {
    @Test(arguments: [0.0, 0.37, -1.7, 2.4])
    func exactLinearAndAngularBalance(angle: Double) throws {
        let rotation = simd_quatd(angle: angle, axis: normalize(Vec(0.2, 1, 3)))
        let floor = RigidBody(slab, motion: .fixed, position: rotation.act([0, -0.1, 0]), orientation: rotation)
        let body = RigidBody(
            block, motion: .dynamic(mass: 3.1), position: rotation.act([1, 0.39998, 0.6]),
            orientation: rotation * simd_quatd(angle: 0.31, axis: [0, 1, 0]),
            velocity: rotation.act([0.007, -0.095, -0.003]),
            angularVelocity: rotation.act([0.006, 0.01, 0.002]))
        for reversed in [false, true] {
            let solution = try #require(reversed ? wrench(body, floor) : wrench(floor, body))
            let other = try #require(solution.second)
            var linear = body.velocity / body.inverseMass
            var angular = body.orientation.act(
                body.orientation.inverse.act(body.angularVelocity) / body.inverseInertia)
            for contact in [solution.first, other] {
                let j = (contact.normal * contact.impulse + contact.frictionVector) * (reversed ? -1 : 1)
                #expect(contact.impulse > 0)
                #expect(length(contact.frictionVector) <= 0.6 * contact.impulse)
                #expect(abs(rotation.inverse.act(contact.point).y) < 1e-10)
                #expect(
                    all(
                        abs(body.orientation.inverse.act(contact.point - body.position)) .<= block.dimensions + 1e-9
                    ))
                linear += j
                angular += cross(contact.point - body.position, j)
            }
            #expect(length(linear) < 1e-11)
            #expect(length(angular) < 1e-11)
        }
    }

    @Test func onlyPhysicalPatchesCanStick() {
        let p = Vec(0, 0.39999, 0)
        let v = Vec(0, -0.1, 0)
        #expect(wrench(base, RigidBody(block, position: p, velocity: v)) != nil)
        #expect(wrench(base, RigidBody(block, position: p, velocity: -v)) == nil)
        #expect(wrench(base, RigidBody(block, position: p, velocity: [0.062, -0.1, 0])) == nil)
        #expect(wrench(base, RigidBody(block, position: p, velocity: v, angularVelocity: [0, 3, 0])) == nil)
        #expect(wrench(base, RigidBody(block, position: p, velocity: v, angularVelocity: [6, 0, 0])) == nil)
        #expect(wrench(base, RigidBody(block, position: p, velocity: 4 * v, restitution: 0.7)) == nil)
        #expect(wrench(base, RigidBody(block, position: [0, 0.398, 0], velocity: v)) == nil)
        #expect(wrench(base, RigidBody(block, position: [0, 0.4001, 0], velocity: v)) == nil)
        #expect(wrench(base, RigidBody(block, position: [12.3, 0.39999, 0], velocity: v)) == nil)
    }

    @Test func stationaryBodyStillRespondsToTorqueAndGravityChanges() {
        var world = PhysicsWorld(allowsSleeping: false)
        world.add(base)
        let id = world.add(RigidBody(block, position: [0, 0.39999, 0], angularVelocity: [0, 0.001, 0]))
        for _ in 0..<200 { world.step() }
        #expect(!world.bodies[id].isSleeping)
        #expect(world.bodies[id].kineticEnergy < 1e-15)
        #expect(abs(world.contacts.map(\.impulse).reduce(0, +) - 9.81 / 120) < 1e-11)
        world.applyImpulse([1, 0, 0], to: id, at: [0, 0.74, 0.3])
        world.step()
        // The off-center impulse also drives a corner into the support. Bound
        // tangential losses by the measured normal response, not just mg * dt.
        let reactions = world.contacts.reduce(Vec.zero) { $0 + $1.impulse * $1.normal + $1.frictionVector }
        let expected = Vec(1, -9.81 / 120, 0) + reactions
        #expect(distance(world.bodies[id].velocity, expected) < 1e-10)
        #expect(world.bodies[id].velocity.x > 0)
        #expect(abs(reactions.x) <= 0.6 * reactions.y + 1e-10)
        #expect(length(world.bodies[id].angularVelocity) > 0.5)
        world.gravity = [0, 9.81, 0]
        for _ in 0..<120 { world.step() }
        #expect(world.bodies[id].position.y > 4)
    }

    @Test func aSlidingContactCannotFreezeOrLoseRestitution() {
        var world = PhysicsWorld(gravity: .zero, allowsSleeping: false)
        world.add(base)
        let slider = world.add(RigidBody(block, position: [0, 0.39999, 0], velocity: [2, -0.1, 0]))
        let bouncing = world.add(
            RigidBody(block, position: [2, 0.39999, 0], velocity: [0, -2, 0], restitution: 0.8))
        world.step()
        #expect(world.bodies[slider].velocity.x >= 1.93999)
        #expect(world.bodies[bouncing].velocity.y > 1.59)
    }
}
