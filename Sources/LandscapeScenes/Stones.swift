import Foundation
import MetalRenderer
import simd

// A welded icosphere gives small stones even triangle density across the poles.
func makeStone(seed: UInt64, subdivisions: Int) throws -> Mesh {
    let phi: Float = (1 + sqrt(5)) / 2
    var points: [V3] = [
        [-1, phi, 0], [1, phi, 0], [-1, -phi, 0], [1, -phi, 0],
        [0, -1, phi], [0, 1, phi], [0, -1, -phi], [0, 1, -phi],
        [phi, 0, -1], [phi, 0, 1], [-phi, 0, -1], [-phi, 0, 1],
    ].map { normalize($0) }
    var faces: [(Int, Int, Int)] = [
        (0, 11, 5), (0, 5, 1), (0, 1, 7), (0, 7, 10), (0, 10, 11),
        (1, 5, 9), (5, 11, 4), (11, 10, 2), (10, 7, 6), (7, 1, 8),
        (3, 9, 4), (3, 4, 2), (3, 2, 6), (3, 6, 8), (3, 8, 9),
        (4, 9, 5), (2, 4, 11), (6, 2, 10), (8, 6, 7), (9, 8, 1),
    ]
    for _ in 0..<subdivisions {
        var cache = [SIMD2<Int>: Int]()
        func midpoint(_ a: Int, _ b: Int) -> Int {
            let key = SIMD2(min(a, b), max(a, b))
            if let index = cache[key] { return index }
            let index = points.count
            points.append(normalize(points[a] + points[b]))
            cache[key] = index
            return index
        }
        var next = [(Int, Int, Int)]()
        for (a, b, c) in faces {
            let ab = midpoint(a, b), bc = midpoint(b, c), ac = midpoint(a, c)
            next += [(a, ab, ac), (b, bc, ab), (c, ac, bc), (ab, bc, ac)]
        }
        faces = next
    }
    var rng = Seed(seed)
    let offset = V2(rng.sample(-50, 50), rng.sample(-50, 50))
    let tilt = rng.sample(-0.32, 0.32)
    let cap = rng.sample(0.55, 1)
    var mesh = Mesh()
    for n in points {
        let uv = V2(n.x + 0.74 * n.y, n.z - 0.61 * n.y)
        let profile = Noise.fractal(uv * 1.7 + offset, octaves: 4)
        var p = n * (1 + 0.31 * profile + rng.sample(-0.06, 0.06))
        p.y = min(p.y, cap + tilt * p.x + 0.057 * profile)
        p.x += 0.15 * p.z
        mesh.vertices.append(Vertex(p, normal: n))
    }
    for (a, b, c) in faces { mesh.indices += [UInt32(a), UInt32(b), UInt32(c)] }
    try mesh.recalculateNormals()
    for i in points.indices {
        mesh.vertices[i].normal = normalize(mesh.vertices[i].normal + 0.28 * points[i])
    }
    return mesh
}

func surfaceFile(_ name: String) throws -> URL {
    guard let url = Bundle.module.url(forResource: name, withExtension: "jpg", subdirectory: "Surfaces")
    else { throw RenderError.invalidResource }
    return url
}

// The elevation scan and the three reflectance maps share UV coordinates. World scale
// is 2.16 m per repeat. Keep actual relief in the acceleration structure, including
// for secondary and shadow rays, and use the normal map only for sub-triangle detail.
func makeGravel(_ renderer: MeshLoader, fast: Bool) throws -> World {
    let name = "ganges_river_pebbles"
    let relief = try DisplacementMap(contentsOf: surfaceFile(name + "_disp_1k"))
    let center = V2(0, 1.78)
    let resolution = fast ? 386 : 976
    func uv(_ x: Float, _ z: Float) -> V2 {
        (V2(x, z) - center) * V2(1, -1) / 2.16 + V2(0.53, 0.46)
    }
    var mesh = Mesh.heightField(
        center: center, size: [7.2, 7.2], columns: resolution, rows: resolution,
        concentration: 3.6
    ) { _, _ in 0 }
    // Keep the high-resolution core and stretch only the skirt toward the
    // horizon. In portrait the top ray reaches far beyond the original scan.
    for i in mesh.vertices.indices {
        let p = mesh.vertices[i].position
        let q = V2(p.x, p.z) - center
        let t = max(0, (abs(q).max() - 1.74) / 1.86)
        let extended = center + q * (1 + 5.5 * t * t * t)
        let tile = uv(extended.x, extended.y)
        let bed = 0.082 * Noise.fractal(extended * 0.82 + 7.7, octaves: 3)
        let height = bed + 0.089 * (relief.sample(at: tile) - 0.48) * (1 - smooth(0, 0.55, t))
        mesh.vertices[i].position = [extended.x, height, extended.y]
        mesh.vertices[i].uv = tile
    }
    try mesh.recalculateNormals()
    var material = try Material(
        roughness: 0.95,
        texture: renderer.loadTexture(at: surfaceFile(name + "_diff_2k"), sRGB: true),
        normalMap: renderer.loadTexture(at: surfaceFile(name + "_nor_gl_1k"), sRGB: false),
        surfaceMap: renderer.loadTexture(at: surfaceFile(name + "_arm_1k"), sRGB: false))
    material.normalStrength = fast ? 0.55 : 0.28
    let surface = try renderer.makeModel(mesh: mesh, material: material)
    let sun = Sun(azimuth: 105, elevation: 29, shadowCenter: [0, 0, 1.78], shadowRadius: 2.7)
    let scene = Scene(models: [surface], sun: sun, haze: 0.002, exposure: -0.14)
    return World(
        scene: scene,
        camera: Camera(
            position: [0, 0.76, 2.83], target: [0, 0, 1.75],
            fieldOfView: 47, near: 0.008, far: 100))
}
