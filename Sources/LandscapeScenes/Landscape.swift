import Foundation
import MetalRenderer
import simd

/// A sample world's geometry and initial camera.
public struct World {
    /// Reusable GPU batches and environment.
    public var scene: Scene
    /// The initial framing of the scene.
    public var camera: Camera

    var spins = [Spin]()
    var physics: PhysicsPlayback?

    /// Returns a frame with animated parent transforms, sharing the original geometry.
    public mutating func scene(at time: Float) -> Scene {
        var frame = scene
        for spin in spins where frame.models.indices.contains(spin.index) {
            let rotation = simd_quatf(angle: time * spin.speed, axis: spin.axis)
            frame.models[spin.index].transform.rotation = rotation * frame.models[spin.index].transform.rotation
        }
        physics?.update(&frame, at: time)
        return frame
    }

    /// Creates a navigable sample from a scene and camera.
    public init(scene: Scene, camera: Camera) {
        self.scene = scene
        self.camera = camera
    }
}

/// Procedural scenes demonstrating the renderer.
public enum Landscape: String, CaseIterable, Sendable {
    /// Glaciated ridges emerging from a cloud deck.
    case alpine
    /// Sunlight through shallow surf.
    case lagoon
    /// A view from within the cloud layer.
    case cumulus
    /// A windswept meadow beneath cumulus clouds.
    case meadow
    /// Wind-scoured soil and instanced stones.
    case gravel
    /// An animated brass armillary with an enamel globe.
    case armillary
    /// A rigid-body collision with a stack of beveled blocks.
    case impact

    /// The display name in the viewer.
    public var title: String {
        switch self {
        case .alpine: "雲海の稜線"
        case .lagoon: "珊瑚の浅瀬"
        case .cumulus: "積雲の光"
        case .meadow: "風渡る草原"
        case .gravel: "礫の大地"
        case .armillary: "星の天球儀"
        case .impact: "積み木の衝突"
        }
    }

    /// Generates the example's meshes and uploads each batch once.
    public func makeWorld(using renderer: MeshLoader, quality: RenderQuality = .balanced) throws -> World {
        switch self {
        case .alpine: try makeAlpine(renderer, fast: quality == .fast)
        case .lagoon: try makeLagoon(renderer)
        case .cumulus: try makeCumulus(renderer)
        case .meadow: try makeMeadow(renderer, fast: quality == .fast)
        case .gravel: try makeGravel(renderer, fast: quality == .fast)
        case .armillary: try makeArmillary(renderer)
        case .impact: try makeImpact(renderer)
        }
    }
}

private func makeCumulus(_ renderer: MeshLoader) throws -> World {
    let bottom = Mesh.heightField(size: [140000, 140000], columns: 2, rows: 2) { _, _ in -70 }
    let ground = try renderer.makeModel(mesh: bottom, material: Material(color: [0.23, 0.29, 0.36]))
    let bank = CloudLayer(base: 1350, thickness: 930, coverage: 0.43, density: 1.05, wind: [13.5, 3.5], seed: 111)
    let scene = Scene(
        models: [ground], sun: Sun(azimuth: 158, elevation: 22, shadowRadius: 4000),
        clouds: bank, ocean: Ocean(), haze: 0.000066, exposure: -0.5)
    return World(
        scene: scene,
        camera: Camera(
            position: [100, 1570, 130], target: [-1150, 1820, -740], fieldOfView: 43,
            near: 0.5, far: 100000))
}

private func makeLagoon(_ renderer: MeshLoader) throws -> World {
    let mesh = Mesh.heightField(size: [330, 330], columns: 384, rows: 384, concentration: 3) { x, z in
        let p = V2(x, z)
        let sand = Noise.fractal(p * 0.164 + 2.1)
        let shelf = smooth(14, 77, length(p + V2(3, -4)))
        return -1.32 + 0.92 * sand - 6.9 * shelf + 0.09 * Noise.value(p * 2)
    }
    let floor = try renderer.makeModel(mesh: mesh, material: Material(.seabed))
    let scene = Scene(
        models: [floor], sun: Sun(azimuth: 110, elevation: 46, shadowRadius: 25),
        clouds: CloudLayer(base: 1350, thickness: 930, coverage: 0.245, density: 0.82),
        ocean: Ocean(waves: 1.12), haze: 0.001, exposure: -0.15)
    return World(scene: scene, camera: Camera(position: [0, 2.95, 6], target: [0, 0, -2.1], fieldOfView: 55))
}
