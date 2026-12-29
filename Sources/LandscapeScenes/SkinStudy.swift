import Foundation
import MetalRenderer

extension World {
    /// A palm-sized material sample under a window and a strip light.
    /// Scene units are meters. No photographic portrait or external mesh is required.
    public static func skinStudy(using loader: MeshLoader) throws -> World {
        let radius: Float = 0.042
        let swatch = Mesh.sphere(radius: radius, segments: 220, rings: 110)
        var skin = Material(.skin, color: [0.59, 0.272, 0.164], roughness: 0.42)
        skin.specular = 0.69
        let solid = try loader.makeModel(mesh: swatch, material: skin)
        let strands = try swatch.fibers(count: 18_000, length: 0.00083, rootWidth: 0.000022, seed: 817)
        var fuzz = try loader.makeModel(
            mesh: strands, material: Material(color: [0.51, 0.27, 0.14], roughness: 0.62))
        fuzz.isDoubleSided = true
        var scene = Scene(
            models: [solid, fuzz], sun: Sun(shadowRadius: 0.11, intensity: 0),
            haze: 0, exposure: 0.55)
        scene.environment = [0.074, 0.084, 0.099]
        scene.areaLights = [
            AreaLight(
                center: [-0.12, 0.063, 0.084], halfU: [0.024, 0, 0.036],
                halfV: [0, -0.068, 0], radiance: [6.3, 5.62, 4.92]),
            AreaLight(
                center: [0.076, 0.06, -0.056], halfU: [0.012, 0, 0.024],
                halfV: [0, 0.053, 0], radiance: [9.2, 9.76, 10.8]),
        ]
        for i in scene.areaLights.indices { scene.areaLights[i].isVisibleToCamera = false }
        return World(
            scene: scene,
            camera: Camera(
                position: [0, 0, 0.205],
                target: [0, 0, 0.042], fieldOfView: 29, near: 0.0002, far: 2))
    }
}
