import Foundation
import MetalRenderer
import RigidDynamics
import simd

/// A replayable fixed-step clock. Seeking backwards restarts from the same initial state.
struct PhysicsPlayback {
    let start: PhysicsWorld
    let modelOffset: Int
    let projectile: Int
    var state: PhysicsWorld

    var upcoming: PhysicsWorld?

    private func nextStep() -> PhysicsWorld {
        var next = state
        if next.tick == 0 {
            next.setVelocity([-0.31, 4.71, -10.1], angular: [-13, 0.7, 0], for: projectile)
        }
        next.step()
        return next
    }

    mutating func update(_ scene: inout Scene, at time: Float) {
        let phase = max(0, Double(time)).truncatingRemainder(dividingBy: 9)
        let instant = max(0, phase - 0.85) / state.timeStep
        let tick = UInt64(instant.rounded(.down))
        let fraction = instant - Double(tick)
        if tick < state.tick { state = start; upcoming = nil }
        while state.tick < tick {
            state = upcoming ?? nextStep()
            upcoming = nil
        }
        // The shutter can sample faster than the fixed clock. Interpolate
        // display poses only, never feed these estimates back to the solver.
        if fraction > 0 && upcoming == nil { upcoming = nextStep() }
        for i in 1..<state.bodies.count {
            let b = state.bodies[i]
            let model = modelOffset + (i - 1)
            guard scene.models.indices.contains(model) else { continue }
            let next = upcoming?.bodies[i] ?? b
            let q = simd_slerp(b.orientation, next.orientation, fraction)
            scene.models[model].transform.position = V3(b.position + fraction * (next.position - b.position))
            scene.models[model].transform.rotation = simd_quatf(vector: SIMD4<Float>(q.vector))
        }
    }
}

func makeImpact(_ loader: MeshLoader) throws -> World {
    var sim = PhysicsWorld(timeStep: 1 / 120, iterations: 18)
    sim.add(
        RigidBody(
            .box(halfExtents: [45, 0.25, 45]), motion: .fixed, position: [0, -0.25, 0],
            friction: 0.55, restitution: 0.13))
    var models = try [backdrop(loader, radius: 28, color: [0.038, 0.053, 0.079])]
    let offset = models.count
    let block = try loader.makeModel(mesh: .roundedBox(size: [0.785, 0.56, 0.72], radius: 0.037, subdivisions: 4))
    let ivory = Material(color: [0.84, 0.72, 0.54], roughness: 0.31, metallic: 0.05)
    let blue = Material(.satin, color: [0.017, 0.17, 0.23], roughness: 0.22, metallic: 0.38)
    let gold = Material(.satin, color: [0.85, 0.44, 0.1], roughness: 0.25, metallic: 0.89)
    for level in 0..<7 {
        let count = 7 - level
        for i in 0..<count {
            let x = (Double(i) - Double(count - 1) / 2) * 0.82
            let p = SIMD3<Double>(x, 0.28 + Double(level) * 0.56, 0)
            sim.add(
                RigidBody(
                    .box(halfExtents: [0.3925, 0.28, 0.36]), motion: .dynamic(mass: 0.72),
                    position: p, friction: 0.48, restitution: 0.19))
            var part = block
            part.material = level == 6 || level == 2 ? gold : ((i + level).isMultiple(of: 2) ? ivory : blue)
            part.transform.position = V3(p)
            models.append(part)
        }
    }
    let start = SIMD3<Double>(0.55, 0.465, 4.9)
    let projectile = sim.add(
        RigidBody(
            .sphere(radius: 0.465), motion: .dynamic(mass: 4.7), position: start,
            friction: 0.18, restitution: 0.38, continuous: true))
    var ball = try loader.makeModel(
        mesh: .sphere(radius: 0.465, segments: 80, rings: 52),
        material: Material(color: [0.79, 0.083, 0.027], roughness: 0.155, metallic: 0.74))
    ball.transform.position = V3(start)
    models.append(ball)
    // A tall left-hand window, a cool edge light and a narrow reflected strip.
    var scene = Scene(
        models: models,
        sun: Sun(
            azimuth: 306, elevation: 43,
            shadowCenter: [0, 1, 0], shadowRadius: 10, intensity: 0.12), haze: 0, exposure: 0.26)
    scene.environment = [0.15, 0.162, 0.184]
    scene.areaLights = [
        AreaLight(
            center: [-4.6, 5.5, 3.4], halfU: [1.15, 0, 1.45], halfV: [0, -2.35, 0],
            radiance: [6.8, 5.92, 4.89]),
        AreaLight(
            center: [3.4, 4.7, -3.2], halfU: [0.84, 0, 0.93], halfV: [0, 1.72, 0],
            radiance: [3.8, 5.3, 7.1]),
        AreaLight(
            center: [3.8, 2.25, 4.4], halfU: [0.23, 0, -0.18], halfV: [0, -1.54, 0],
            radiance: [2.8, 2.58, 2.28]),
    ]
    for i in scene.areaLights.indices { scene.areaLights[i].isVisibleToCamera = false }
    let camera = Camera(position: [5.6, 4.64, 11.2], target: [0, 1.53, 0.33], fieldOfView: 35, far: 160)
    var world = World(scene: scene, camera: camera)
    world.physics = PhysicsPlayback(start: sim, modelOffset: offset, projectile: projectile, state: sim)
    return world
}

// A seamless studio cove, wound inward and open to the light.
func backdrop(_ loader: MeshLoader, radius: Float, color: V3) throws -> Model {
    var profile: [V2] = [[radius, radius * 2], [radius, radius * 0.4]]
    for i in 0...16 {
        let a = Float(i) * .pi / 32
        profile.append([radius * (0.75 + 0.25 * cos(a)), radius * 0.25 * (1 - sin(a))])
    }
    profile += [[radius * 0.68, 0], [0, 0]]
    var model = try loader.makeModel(
        mesh: .revolution(profile: profile, segments: 128),
        material: Material(color: color, roughness: 0.64))
    model.castsShadow = false
    return model
}
