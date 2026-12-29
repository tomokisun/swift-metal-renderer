import Foundation
import RigidDynamics
import simd

// The equivalent fixture in Benchmarks/Rapier uses identical SI units, insertion order
// and time intervals. Do not time scene setup, GPU rendering, or terminal output.
typealias V = SIMD3<Double>

struct StepResult: Codable, Sendable {
    let height: Double
    let secondary: Double
    let microseconds: Double
}

enum Fixture: Int32, CaseIterable, Sendable {
    case tower, grid, yawed, drop, obliqueFall

    var name: String {
        switch self {
        case .tower: "stack_10x1_vertical_lateral_us"
        case .grid: "stack_4x64_vertical_lateral_us"
        case .yawed: "stack_6x12_vertical_lateral_us"
        case .drop: "stack_5x12_vertical_lateral_us"
        case .obliqueFall: "oblique_height_speed_us"
        }
    }

    func measure() -> StepResult {
        switch self {
        case .tower: stack(10, columns: 1, frames: 600, offset: false)
        case .grid: stack(4, columns: 64, frames: 240, offset: false)
        case .yawed: stack(6, columns: 12, frames: 600, offset: true)
        case .drop: stack(5, columns: 12, frames: 600, offset: true)
        case .obliqueFall: oblique()
        }
    }
}

private func stack(_ n: Int, columns: Int, frames: Int, offset: Bool) -> StepResult {
    var world = PhysicsWorld(allowsSleeping: false)
    world.add(RigidBody(.box(halfExtents: [100, 0.1, 100]), motion: .fixed, position: [0, -0.1, 0]))
    var starts = [V]()
    for c in 0..<columns {
        for i in 0..<n {
            let dx: Double = !offset ? 0 : (i.isMultiple(of: 2) ? 0.05 : -0.05)
            let angle: Double = offset ? 0.13 * Double(i) : 0
            let p = V(Double(c % 8) * 2 + dx, Double(i) + 0.5, Double(c / 8) * 2 - dx * 0.68)
            let origin = n == 5 ? p + V(0, 0.23 + Double(i) * 0.045, 0) : p
            world.add(
                RigidBody(
                    .box(halfExtents: [0.5, 0.5, 0.5]), position: origin,
                    orientation: simd_quatd(angle: angle, axis: [0, 1, 0])))
            starts.append(p)
        }
    }
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<frames { world.step() }
    let us = Double(DispatchTime.now().uptimeNanoseconds - start) / Double(frames) / 1000
    var vertical = 0.0, lateral = 0.0
    for i in starts.indices {
        let d = world.bodies[i + 1].position - starts[i]
        vertical = max(vertical, abs(d.y))
        lateral = max(lateral, hypot(d.x, d.z))
    }
    return StepResult(height: vertical, secondary: lateral, microseconds: us)
}

// A general, non-axis-aligned control: each object arrives with both spin and slip.
private func oblique() -> StepResult {
    var world = PhysicsWorld(allowsSleeping: false)
    world.add(RigidBody(.box(halfExtents: [100, 0.1, 100]), motion: .fixed, position: [0, -0.1, 0]))
    for i in 0..<64 {
        let p = V(Double(i % 8) * 4, 1.6 + Double(i % 7) * 0.12, Double(i / 8) * 4)
        world.add(
            RigidBody(
                .box(halfExtents: [0.5, 0.5, 0.5]), position: p,
                orientation: simd_quatd(angle: 0.21, axis: [0, 0, 1]),
                velocity: [0.42, 0, -0.22], angularVelocity: [0.17, 0.27, 0.13]))
    }
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<360 { world.step() }
    let us = Double(DispatchTime.now().uptimeNanoseconds - start) / 360000
    let deviation = world.bodies.dropFirst().map { abs($0.position.y - 0.5) }.max() ?? 0
    let speed = world.bodies.dropFirst().map { length($0.velocity) }.max() ?? 0
    return StepResult(height: deviation, secondary: speed, microseconds: us)
}
