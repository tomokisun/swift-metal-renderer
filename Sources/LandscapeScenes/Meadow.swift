import Foundation
import MetalRenderer
import simd

private func hills(_ x: Float, _ z: Float) -> Float {
    let p = V2(x, z)
    let range = smooth(12, 130, length(p))
    let near = sin(x * 0.059 + 0.85) * 2.4 + sin(z * 0.058 + x * 0.031 + 1.1) * 2.68
    let far = 8.2 * sin(0.019 * x - 0.025 * z) + 3.5 * cos(0.061 * z + x * 0.045)
    let drainage = abs(Noise.fractal(p * V2(0.048, 0.024) + 12.83, octaves: 4))
    let ridges = 4.7 * Noise.fractal(p * 0.017 + 44, octaves: 5)
    let folds = smooth(8, 34, length(p)) * (ridges - 2.15 * drainage)
    return near + far * range + 1.38 * Noise.fractal(p * 0.031 + 14.7, octaves: 4) + folds
}

func makeMeadow(_ renderer: MeshLoader, fast: Bool) throws -> World {
    let resolution = fast ? 320 : 576
    var mesh = Mesh.heightField(
        center: [0, -30], size: [860, 860], columns: resolution,
        rows: resolution, concentration: 3.4, height: hills)
    for i in mesh.vertices.indices {
        let p = mesh.vertices[i].position
        mesh.vertices[i].uv = V2(p.x, -p.z) / 3.6
    }
    let cover = try renderer.loadTexture(at: surfaceFile("grass_ground_diff_1k"), sRGB: true)
    var models = try [renderer.makeModel(mesh: mesh, material: Material(.meadow, roughness: 0.93, texture: cover))]
    models += try trees(renderer, fast: fast)
    models += try grass(renderer, fast: fast)
    let sun = Sun(azimuth: 258, elevation: 21, shadowCenter: [0, 0, -37], shadowRadius: 82)
    let scene = Scene(
        models: models, sun: sun,
        clouds: CloudLayer(
            base: 1150, thickness: 1350, coverage: 0.404, density: 0.94, wind: [13, 5], offset: [4600, 1300],
            seed: 102),
        haze: 0.00118, exposure: -0.085)
    let y = hills(0, 6) + 1.06
    return World(
        scene: scene,
        camera: Camera(
            position: [0, y, 6], target: [0, y + 5.4, -27],
            fieldOfView: 51, near: 0.035))
}

private func trees(_ renderer: MeshLoader, fast: Bool) throws -> [Model] {
    var seed = Seed(517)
    var limbs = [Instance]()
    var clusters = [Instance]()
    let up = V3(0, 1, 0)
    func branch(_ start: V3, _ end: V3, _ width: Float) {
        let v = end - start
        limbs.append(
            Instance(
                position: (end + start) * 0.5, rotation: simd_quatf(from: up, to: normalize(v)),
                scale: [width, length(v), width]))
    }
    func oak(_ x: Float, _ z: Float, _ height: Float) {
        let base = V3(x, hills(x, z) - 0.4, z)
        let fork = base + V3(seed.sample(-0.08, 0.08), seed.sample(0.22, 0.4), seed.sample(-0.1, 0.1)) * height
        branch(base, fork, 0.027 * height)
        let green = V3(seed.sample(0.035, 0.089), seed.sample(0.078, 0.154), 0.021) * seed.sample(0.62, 1.22)
        let width = seed.sample(0.62, 1.36)
        for j in 0..<9 {
            let a = Float(j) * 2.39996 + seed.sample(-0.28, 0.28)
            let r = seed.sample(0.2, 0.396) * width * (j >= 6 ? 0.41 : 1)
            let y = j >= 6 ? seed.sample(0.69, 0.95) : seed.sample(0.39, 0.68)
            let apex = base + V3(sin(a) * r, y, cos(a) * r) * height
            branch(fork, apex, 0.014 * height)
            for _ in 0..<(fast ? 3 : 5) {
                let offset = V3(seed.sample(-0.13, 0.13), seed.sample(-0.086, 0.097), seed.sample(-0.13, 0.13))
                let pos = apex + height * offset
                let tint = green * (0.26 + y + offset.y) * seed.sample(0.62, 1.17)
                let scale = V3(1.34, seed.sample(0.9, 1.32), 1.28) * height * seed.sample(0.066, 0.145)
                clusters.append(
                    Instance(
                        position: pos, rotation: simd_quatf(angle: seed.sample(0, 6.28), axis: up),
                        scale: scale, tint: tint))
            }
        }
    }
    oak(-24, -58, 6.9)
    oak(28, -66, 6.1)
    oak(33, -68, 4.3)
    for _ in 0..<(fast ? 17 : 29) {
        let center = V2(seed.sample(-156, 156), seed.sample(-212, -87))
        for _ in 0..<Int(seed.sample(2, 7)) {
            oak(center.x + seed.sample(-16, 16), center.y + seed.sample(-8, 8), seed.sample(3.5, 8.3))
        }
    }
    // Small woody plants collect along an irregular drainage line. Their
    // overlap and irregular silhouettes carry scale into the middle distance.
    for i in 0..<(fast ? 21 : 39) {
        let x = Float(i) * (fast ? 6.8 : 3.63) + seed.sample(-2.4, 2.4) - 72
        let z = -57 + 12 * sin(0.081 * x) + 5 * Noise.value([x * 0.13, 5.4])
        if Noise.value([x * 0.072, 2.3]) > -0.4 { oak(x, z, seed.sample(1.2, 4.8)) }
    }
    let wood = try renderer.makeModel(
        mesh: .box(), material: Material(color: [0.109, 0.068, 0.035]), instances: limbs)
    var clump = try makeStone(seed: 12487, subdivisions: 1)
    for _ in 0..<(fast ? 34 : 100) {
        let p = normalize(V3(seed.sample(-1, 1), seed.sample(-1, 1), seed.sample(-1, 1)))
        let right = cross(p, up) * seed.sample(0.087, 0.21)
        let delta = V3(seed.sample(-0.22, 0.22), seed.sample(-0.24, 0.24), seed.sample(-0.22, 0.22))
        let origin = p * seed.sample(0.84, 1.19)
        let i = UInt32(clump.vertices.count)
        clump.vertices += [
            Vertex(origin - right, normal: p), Vertex(origin + right, normal: p), Vertex(origin + delta, normal: p),
        ]
        clump.indices += [i, i + 1, i + 2]
    }
    var canopy = try renderer.makeModel(
        mesh: clump, material: Material(.leaves, roughness: 0.9), instances: clusters)
    canopy.isDoubleSided = true
    return [wood, canopy]
}

// Both geometry passes evaluate the same bend using each vertex's distance from its root.
private func tuft(seed: inout Seed, wheat: Bool) -> Mesh {
    var mesh = Mesh()
    let count = wheat ? 3 : 9
    for _ in 0..<count {
        let angle = seed.sample(0, .pi * 2)
        let side = V3(cos(angle), 0, sin(angle))
        let lean = V3(-side.z, 0, side.x)
        let base = V3(seed.sample(-0.09, 0.09), -0.035, seed.sample(-0.09, 0.09))
        let height = wheat ? seed.sample(0.53, 0.79) : seed.sample(0.19, 0.47)
        let bend = seed.sample(0.04, 0.18)
        let width: Float = wheat ? 0.0022 : seed.sample(0.004, 0.011)
        func stem(_ t: Float) -> V3 { base + V3(0, height * t, 0) + lean * (bend * t * t) }
        for j in 0...3 {
            let t = Float(j) / 3
            let normal = normalize(lean + V3(0, 0.23 + t, 0))
            let delta = side * width * (wheat ? 1 : 1 - 0.97 * t)
            let i = UInt32(mesh.vertices.count)
            mesh.vertices.append(Vertex(stem(t) - delta, normal: normal, uv: [0, t]))
            mesh.vertices.append(Vertex(stem(t) + delta, normal: normal, uv: [1, t]))
            if j > 0 { mesh.indices += [i - 2, i - 1, i, i, i - 1, i + 1] }
        }
        if wheat {
            for j in 0..<12 {
                let t = Float(j) / 12
                let sign: Float = j.isMultiple(of: 2) ? -1 : 1
                let p = stem(0.79 + t * 0.21)
                let ear = side * (sign * seed.sample(0.007, 0.023) * (1 - 0.54 * t))
                let i = UInt32(mesh.vertices.count)
                let tip = p + 1.7 * ear + V3(0, 0.033, 0)
                let n = normalize(lean + V3(0, 1, 0))
                mesh.vertices += [
                    Vertex(p, normal: n, uv: [0, t * 0.21 + 0.79]),
                    Vertex(p + ear + V3(0, 0.004, 0), normal: n, uv: [0.5, t * 0.21 + 0.79]),
                    Vertex(tip, normal: n, uv: [1, t * 0.21 + 0.79]),
                ]
                mesh.indices += [i, i + 1, i + 2]
            }
        }
    }
    return mesh
}

private func grass(_ renderer: MeshLoader, fast: Bool) throws -> [Model] {
    var seed = Seed(29086)
    var grass = [Model]()
    for i in 0...3 {
        let wheat = i == 3
        let mesh = tuft(seed: &seed, wheat: wheat)
        var instances = [Instance]()
        let count = (wheat ? 3200 : 8550) / (fast ? 2 : 1)
        for _ in 0..<count {
            let t = seed.sample()
            let z = 7 - 18 * t * t
            let x = seed.sample(-1, 1) * (4 + (7 - z) * 1.23)
            let patch = Noise.value([x * 0.31, z * 0.38])
            let scale = seed.sample(0.63, 1.17) * (1 + patch * 0.28)
            let green = V3(0.102, 0.172, 0.018)
            let gold = V3(0.45, 0.327, 0.087)
            let dry = wheat ? 1 : max(0, patch * 0.63 + seed.sample(-0.2, 0.38))
            let tint = (green + (gold - green) * dry) * seed.sample(0.68, 1.34)
            let rotation = simd_quatf(angle: seed.sample(0, 6.28), axis: [0, 1, 0])
            let instance = Instance(
                position: [x, hills(x, z), z], rotation: rotation,
                scale: [1, scale, 1], tint: tint)
            instances.append(instance)
        }
        var model = try renderer.makeModel(
            mesh: mesh, material: Material(.grass, roughness: 0.9), instances: instances)
        model.isDoubleSided = true
        model.castsShadow = false
        grass.append(model)
    }
    return grass
}
