import Foundation
import RigidDynamics
import simd

func ball(y: Double, velocity: Double) -> RigidBody {
    RigidBody(
        .sphere(radius: 0.1), position: [0, y, 0], velocity: [0, velocity, 0],
        friction: 0, restitution: 0.9, continuous: true)
}

var fall = PhysicsWorld(allowsSleeping: false)
fall.add(ball(y: 10, velocity: 0))
for _ in 0..<120 { fall.step() }
print(String(format: "freefall_error_m %.12f", abs(fall.bodies[0].position.y - (10 - 4.905))))

var ccd = PhysicsWorld(gravity: .zero, timeStep: 1.0 / 60, allowsSleeping: false)
ccd.add(
    RigidBody(
        .box(halfExtents: [10, 0.01, 10]), motion: .fixed, position: [0, -0.01, 0], friction: 0, restitution: 0.9))
ccd.add(ball(y: 1.2, velocity: -180))
ccd.step()
print(String(format: "ccd_y_vy %.9f %.9f", ccd.bodies[1].position.y, ccd.bodies[1].velocity.y))

for fixture in Fixture.allCases {
    for _ in 0..<5 {
        let sample = fixture.measure()
        print(fixture.name, String(format: "%.9f %.9f %.3f", sample.height, sample.secondary, sample.microseconds))
    }
}
