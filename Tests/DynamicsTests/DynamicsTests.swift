import Foundation
import simd
import Testing
@testable import RigidDynamics

private let cube = Collider.box(halfExtents: [0.5, 0.5, 0.5])
private let ground = RigidBody(.box(halfExtents: [20, 0.1, 20]), motion: .fixed, position: [0, -0.1, 0])

struct DynamicsTests {
    @Test func fixedStepAndFreeFall() {
        var whole = PhysicsWorld()
        whole.add(RigidBody(cube, position: [1, 10, 3], velocity: [2, 0, 1]))
        var split = whole
        #expect(whole.advance(by: 1) == 120)
        for _ in 0..<144 { split.advance(by: 1 / 144.0) }
        #expect(whole.tick == split.tick)
        #expect(whole.bodies[0].position == split.bodies[0].position)
        #expect(distance(whole.bodies[0].position, [3, 5.095, 4]) < 1e-11)
    }

    @Test func elasticImpactAndResidualTime() {
        var w = PhysicsWorld(gravity: .zero, timeStep: 1 / 60)
        w.add(RigidBody(.box(halfExtents: [5, 0.01, 5]), motion: .fixed, position: [0, -0.01, 0]))
        w.add(
            RigidBody(
                .sphere(radius: 0.1), position: [0, 1.2, 0], velocity: [0, -180, 0],
                restitution: 0.9, continuous: true))
        w.step()
        #expect(abs(w.bodies[1].position.y - 1.81) < 1e-10)
        #expect(abs(w.bodies[1].velocity.y - 162) < 1e-10)
        #expect(w.contacts.count == 1)
    }

    @Test func roundedCornerSweep() {
        let wall = RigidBody(cube, motion: .fixed)
        let miss = RigidBody(
            .sphere(radius: 0.1), position: [-1, 0.58, 0.58], velocity: [2, 0, 0], continuous: true)
        let hit = RigidBody(
            .sphere(radius: 0.1), position: [-1, 0.56, 0.56], velocity: [2, 0, 0], continuous: true)
        #expect(firstContact(miss, wall, 1) == nil)
        let fraction = firstContact(hit, wall, 1)
        #expect(abs((fraction ?? 0) - (0.5 - sqrt(0.0028)) / 2) < 1e-10)
    }

    @Test func movingSpheresConserveMomentumAndEnergy() {
        var w = PhysicsWorld(gravity: .zero, timeStep: 1 / 60)
        w.add(
            RigidBody(
                .sphere(radius: 0.25), motion: .dynamic(mass: 3), position: [-1, 0, 0],
                velocity: [90, 0, 0], friction: 0, restitution: 1, continuous: true))
        w.add(
            RigidBody(
                .sphere(radius: 0.25), position: [1, 0, 0], velocity: [-30, 0, 0], friction: 0, restitution: 1))
        let before = w.bodies.map(\.kineticEnergy).reduce(0, +)
        w.step()
        let p = 3 * w.bodies[0].velocity + w.bodies[1].velocity
        #expect(distance(p, [240, 0, 0]) < 1e-8)
        #expect(abs(w.bodies.map(\.kineticEnergy).reduce(0, +) - before) < 1e-8)
        #expect(w.bodies[0].velocity.x < w.bodies[1].velocity.x)
    }

    @Test func offCenterImpulseSpinsAndRayCastFindsNearest() throws {
        var w = PhysicsWorld(gravity: .zero)
        let box = w.add(RigidBody(cube, position: [0, 0, -4], category: 2))
        let cap = w.add(RigidBody(.capsule(radius: 0.24, halfLength: 0.7), position: [0, 0, -2], category: 1))
        let first = try #require(w.castRay(origin: .zero, direction: [0, 0, -3]))
        #expect(first.body == cap)
        #expect(abs(first.distance - 1.76) < 1e-10)
        #expect(w.castRay(origin: .zero, direction: [0, 0, -1], mask: 2)?.body == box)
        w.applyImpulse([2, 0, 0], to: box, at: [0, 0.5, -4])
        #expect(abs(w.bodies[box].angularVelocity.z + 6) < 1e-9)
        w.step()
        #expect(w.bodies[box].orientation.angle > 0)
    }

    @Test func orientedFacesAndSphereInsideBox() throws {
        let angle = simd_quatd(angle: 0.24, axis: [0, 1, 0])
        let box = RigidBody(cube, position: [0, 0.45, 0], orientation: angle)
        let face = contacts(ground, box)
        #expect(face.count == 4)
        #expect(face.allSatisfy { abs($0.depth - 0.05) < 1e-8 })
        let sphere = RigidBody(.sphere(radius: 0.1), position: [0, 0.72, 0])
        let interior = try #require(contacts(box, sphere).first)
        #expect(interior.normal.y > 0.99)
        #expect(abs(interior.depth - 0.33) < 1e-9)
    }

    @Test func capsuleCanRestAndFilterContacts() {
        var w = PhysicsWorld()
        w.add(ground)
        w.add(
            RigidBody(
                .capsule(radius: 0.31, halfLength: 0.52), position: [0, 2, 0],
                orientation: simd_quatd(angle: .pi / 2, axis: [0, 0, 1])))
        w.add(RigidBody(.sphere(radius: 0.1), position: [2, 3, 0], category: 2, mask: 0))
        w.advance(by: 2)
        #expect(abs(w.bodies[1].position.y - 0.31) < 0.01)
        #expect(w.bodies[2].position.y < -10)
    }

    @Test func aStackSleepsAndWakesWhenHit() {
        var w = PhysicsWorld()
        w.add(ground)
        for i in 0..<7 {
            let p = Vec(i.isMultiple(of: 2) ? 0.05 : -0.05, Double(i) + 0.5, 0)
            let rot = simd_quatd(angle: Double(i) * 0.13, axis: [0, 1, 0])
            w.add(RigidBody(cube, position: p, orientation: rot))
        }
        w.advance(by: 1)
        #expect(w.bodies.dropFirst().allSatisfy { $0.isSleeping })
        w.applyImpulse([5, 0, 0], to: 7)
        w.step()
        #expect(w.bodies[7].position.x > 0.07)
        #expect(w.bodies[6].isSleeping == false)
    }

    @Test func overhangingLoadMustTopple() {
        var w = PhysicsWorld()
        w.add(ground)
        w.add(RigidBody(cube, motion: .fixed, position: [0, 0.5, 0]))
        w.add(RigidBody(cube, position: [0.82, 1.5, 0]))
        w.advance(by: 1.2)
        #expect(w.bodies[2].position.y < 1)
        #expect(w.bodies[2].orientation.angle > 0.4)
    }

    @Test func anchoredPendulumMaintainsDistance() {
        var w = PhysicsWorld()
        w.add(RigidBody(cube, motion: .fixed, position: [0, 2, 0]))
        w.add(RigidBody(.sphere(radius: 0.12), position: [1, 2, 0]))
        w.add(Joint(0, 1, length: 1))
        var maxError = 0.0
        for _ in 0..<720 {
            w.step()
            maxError = max(maxError, abs(distance(w.bodies[0].position, w.bodies[1].position) - 1))
        }
        #expect(maxError < 0.005)
        #expect(w.bodies[1].position.y < 2.01)
    }

    @Test func yawedFallingBoxesSettleWithoutSinking() {
        var w = PhysicsWorld()
        w.add(ground)
        for i in 0..<5 {
            let p = Vec(0, Double(i) * 1.045 + 0.73, 0)
            let rot = simd_quatd(angle: 0.17 * Double(i), axis: [0, 1, 0])
            w.add(RigidBody(cube, position: p, orientation: rot))
        }
        w.advance(by: 4)
        #expect(abs(w.bodies[5].position.y - 4.5) < 0.025)
        #expect(w.bodies[5].kineticEnergy < 0.001)
    }
}
