import Foundation
import MetalRenderer
import simd

// Each moving part gets one parent rotation. Individual tick marks, inlaid stars and
// beads remain in immutable instance buffers and require no per-frame upload.
struct Spin {
    let index: Int
    let axis: SIMD3<Float>
    let speed: Float
}

func makeArmillary(_ loader: MeshLoader) throws -> World {
    let brass = Material(.satin, color: [0.90, 0.48, 0.14], roughness: 0.26, metallic: 0.94)
    let gilt = Material(.satin, color: [0.98, 0.74, 0.31], roughness: 0.22, metallic: 0.85)
    let enamel = Material(color: [0.013, 0.089, 0.128], roughness: 0.18, metallic: 0.46)
    let stand = Material(.satin, color: [0.022, 0.037, 0.042], roughness: 0.24, metallic: 0.43)
    let ivory = Material(color: [0.91, 0.76, 0.49], roughness: 0.26, metallic: 0.18)
    let copper = Material(.satin, color: [0.66, 0.18, 0.06], roughness: 0.24, metallic: 0.81)
    let center = V3(0, 1.91, 0)
    let up = V3(0, 1, 0)
    let right = V3(1, 0, 0)
    let forward = V3(0, 0, 1)
    var models: [Model] = []
    var spins: [Spin] = []

    func part(
        _ mesh: Mesh, _ material: Material, at position: V3 = .zero,
        tilt: simd_quatf = simd_quatf(angle: 0, axis: [0, 1, 0]), instances: [Instance] = [Instance()],
        speed: Float = 0, axis: V3 = [0, 1, 0]
    ) throws {
        var model = try loader.makeModel(mesh: mesh, material: material, instances: instances)
        model.transform = Instance(position: position, rotation: tilt)
        if speed != 0 { spins.append(Spin(index: models.count, axis: axis, speed: speed)) }
        models.append(model)
    }

    models.append(try backdrop(loader, radius: 10, color: [0.016, 0.029, 0.043]))
    let foot: [V2] = [
        [0, 0], [0.79, 0], [0.85, 0.01], [0.88, 0.042], [0.88, 0.084], [0.853, 0.12],
        [0.73, 0.13], [0.72, 0.15], [0.69, 0.205], [0.645, 0.217], [0, 0.217],
    ]
    try part(.revolution(profile: foot, segments: 128), stand)
    for pair: V2 in [[0.88, 0.071], [0.715, 0.17], [0.57, 0.219], [0.395, 0.219]] {
        try part(.torus(radius: pair.x, tubeRadius: 0.012), brass, at: [0, pair.y, 0])
    }
    let pillar: [V2] = [
        [0, 0.214], [0.32, 0.214], [0.32, 0.245], [0.29, 0.263], [0.24, 0.278],
        [0.17, 0.301], [0.148, 0.356], [0.14, 0.424], [0.17, 0.435], [0.16, 0.475], [0.11, 0.51], [0, 0.51],
    ]
    try part(.revolution(profile: pillar), brass)

    let outer = simd_quatf(angle: .pi / 2, axis: right)
    try part(.torus(radius: 1.423, tubeRadius: 0.047, segments: 160, sides: 20), brass, at: center, tilt: outer)
    try part(.torus(radius: 1.344, tubeRadius: 0.012), gilt, at: center, tilt: outer)
    let marks = (0..<144).map { i -> Instance in
        let a = Float(i) * 2 * .pi / 144
        let major = i.isMultiple(of: 12)
        return Instance(
            position: [sin(a) * 1.379, 0, cos(a) * 1.379],
            rotation: simd_quatf(angle: a, axis: up),
            scale: [major ? 0.026 : 0.008, 0.025, major ? 0.086 : 0.043])
    }
    try part(.box(), gilt, at: center, tilt: outer, instances: marks)
    let spindle = Mesh.revolution(profile: [
        [0, -1.47], [0.032, -1.47], [0.032, -1.44], [0.034, 1.44], [0.034, 1.47], [0, 1.47],
    ])
    try part(spindle, brass, at: center)
    let axisKnobs = [-1, 1].map { sign in Instance(position: [0, 1.424 * Float(sign), 0]) }
    try part(.sphere(radius: 0.105), gilt, at: center, instances: axisKnobs)
    try part(.sphere(radius: 0.059), brass, at: center + up * 1.564)

    // Fine gilded latitude and longitude circles on a blue enamel globe.
    let tilt = simd_quatf(angle: 0.37, axis: forward)
    let radius: Float = 0.555
    try part(.sphere(radius: radius, segments: 128, rings: 72), enamel, at: center)
    var latitude: [Instance] = [], longitude: [Instance] = []
    for j in -3...3 {
        let a = Float(j) * .pi / 8
        latitude.append(Instance(position: [0, radius * sin(a), 0], scale: [cos(a), 1, cos(a)]))
    }
    for j in 0..<8 {
        let orientation = simd_quatf(angle: Float(j) * .pi / 8, axis: up) * outer
        longitude.append(Instance(rotation: orientation))
    }
    try part(.torus(radius: radius, tubeRadius: 0.003), brass, at: center, tilt: tilt, instances: latitude)
    try part(
        .torus(radius: radius, tubeRadius: 0.003), brass, at: center, tilt: tilt, instances: longitude,
        speed: 0.15, axis: tilt.act(up))
    var seed = Seed(76321)
    var stars = [Instance]()
    for _ in 0..<215 {
        let n = normalize(V3(seed.sample(-1, 1), seed.sample(-1, 1), seed.sample(-1, 1)))
        let size = seed.sample(0.003, 0.014)
        stars.append(Instance(position: n * radius, scale: V3(repeating: size)))
    }
    try part(
        .sphere(segments: 8, rings: 5), gilt, at: center, tilt: tilt, instances: stars, speed: 0.15,
        axis: tilt.act(up))

    let paths: [(Float, Float, Float, Float, Float, Material)] = [
        (0.742, 0.64, -0.42, 0.73, 0.081, ivory),
        (0.971, -0.43, 0.67, -1.20, 0.132, copper),
        (1.208, 0.22, 0.18, 1.74, 0.118, enamel),
    ]
    for (i, path) in paths.enumerated() {
        let (r, ax, az, phase, size, material) = path
        let plane = simd_quatf(angle: az, axis: forward) * simd_quatf(angle: ax, axis: right)
        let axis = plane.act(up)
        try part(.torus(radius: r, tubeRadius: 0.015, segments: 144), brass, at: center, tilt: plane)
        let satellites = [Instance(position: [r * sin(phase), 0, r * cos(phase)])]
        let speed: Float = [0.48, -0.28, 0.19][i]
        try part(
            .sphere(radius: size), material, at: center, tilt: plane, instances: satellites, speed: speed,
            axis: axis)
        try part(
            .torus(radius: size + 0.002, tubeRadius: 0.007), gilt, at: center, tilt: plane,
            instances: satellites, speed: speed, axis: axis)
    }
    let sun = Sun(azimuth: 318, elevation: 42, shadowCenter: center, shadowRadius: 4.1, intensity: 0.18)
    var scene = Scene(models: models, sun: sun, haze: 0, exposure: -0.28)
    scene.areaLights = [
        AreaLight(
            center: [-2.7, 3.7, 2.55], halfU: [1.04, 0, 1.10], halfV: [0, -1.26, 0], radiance: [5.9, 5, 3.78]),
        AreaLight(
            center: [2.8, 2.1, -2.1], halfU: [0.68, 0, 0.92], halfV: [0, 1.85, 0], radiance: [2.55, 4.12, 6.28]),
        AreaLight(
            center: [1.65, 3.25, 3.8], halfU: [0.18, 0, -0.08], halfV: [0, -1.55, 0], radiance: [6.5, 5.9, 4.82]),
        AreaLight(
            center: [0, 5.6, -0.5], halfU: [1.86, 0, 0], halfV: [0, 0, 0.48], radiance: [2.94, 3.12, 3.46]),
    ]
    for i in scene.areaLights.indices { scene.areaLights[i].isVisibleToCamera = false }
    var world = World(
        scene: scene,
        camera: Camera(
            position: [2.45, 3.34, 6.45], target: [0, 1.72, 0],
            fieldOfView: 33, near: 0.04, far: 300))
    world.spins = spins
    return world
}
