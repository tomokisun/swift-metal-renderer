import Foundation
import ImageIO
import MetalRenderer
import simd
import UniformTypeIdentifiers

struct Room: Decodable {
    struct Panel: Decodable {
        let center, radiance: SIMD3<Float>
        let width, length: Float
    }
    struct Block: Decodable {
        let p, size, rgb: SIMD3<Float>
        let angle: Float
    }
    struct Sphere: Decodable {
        let center: SIMD3<Float>
        let radius, ior, roughness: Float
        let segments, rings: Int
    }
    struct Sky: Decodable {
        let color: SIMD3<Float>
        let azimuth, elevation, angularRadius, intensity: Float
    }
    let sphere: Sphere
    let sky: Sky
    let size, depth: Int
    let eye, target: SIMD3<Float>
    let fov: Float
    let panel: Panel
    let boxes: [Block]

    func makeScene(_ renderer: Renderer, variant: String) throws -> Scene {
        var scene = Scene(sun: Sun(intensity: 0), haze: 0)
        scene.environment = .zero
        scene.areaLights = [
            AreaLight(
                center: panel.center, halfU: [panel.width / 2, 0, 0], halfV: [0, 0, panel.length / 2],
                radiance: panel.radiance)
        ]
        scene.areaLights[0].isTwoSided = true
        let orb = variant == "metal" || variant == "glass"
        if variant == "outdoor" {
            scene.areaLights.removeAll()
            scene.environment = sky.color
            scene.sun = Sun(
                azimuth: sky.azimuth, elevation: sky.elevation, intensity: sky.intensity,
                angularRadius: sky.angularRadius)
        }
        for (i, b) in boxes.enumerated() {
            if variant == "outdoor" && (1...4).contains(i) { continue }
            if orb && i == boxes.count - 1 { continue }
            let size: SIMD3<Float> = variant == "outdoor" && i == 0 ? [100, 0.1, 100] : b.size
            var m = Material(color: b.rgb, roughness: 1)
            m.specular = 0
            let q = simd_quatf(angle: b.angle, axis: [0, 1, 0])
            let block = try renderer.makeModel(
                mesh: .box(size: size), material: m, instances: [Instance(position: b.p, rotation: q)])
            scene.models.append(block)
        }
        if orb {
            var m = Material(roughness: sphere.roughness, metallic: 1)
            if variant == "glass" { m.refractionIndex = sphere.ior }
            let shape = Mesh.sphere(radius: sphere.radius, segments: sphere.segments, rings: sphere.rings)
            scene.models.append(
                try renderer.makeModel(mesh: shape, material: m, instances: [Instance(position: sphere.center)]))
        }
        return scene
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let output = URL(fileURLWithPath: args.first ?? ".build/lightbox", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let path = URL(fileURLWithPath: "Benchmarks/LightBox/room.json")
let room = try JSONDecoder().decode(Room.self, from: Data(contentsOf: path))
let renderer = try Renderer(quality: .high)
let scene = try room.makeScene(
    renderer, variant: ProcessInfo.processInfo.environment["LIGHTBENCH_VARIANT"] ?? "diffuse")
let camera = Camera(position: room.eye, target: room.target, fieldOfView: room.fov)
let tracer = try renderer.makePathTracer(
    scene, camera: camera, width: room.size, height: room.size,
    settings: TraceSettings(
        maxDepth: room.depth, seed: UInt32(ProcessInfo.processInfo.environment["LIGHTBENCH_SEED"] ?? "47") ?? 47))
tracer.denoise = false
try tracer.refine(samples: 1)
_ = try tracer.snapshot()
let counts = args.dropFirst().compactMap(Int.init)
for count in counts.isEmpty ? [16, 64, 256] : counts {
    tracer.reset(camera: camera)
    let start = DispatchTime.now().uptimeNanoseconds
    try tracer.refine(samples: count)
    let seconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    try tracer.writePFM(to: output.appendingPathComponent("swift-\(count).pfm"))
    let image = try tracer.snapshot()
    let file = output.appendingPathComponent("swift-\(count).png")
    guard let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw RenderError.allocation("Output")
    }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw RenderError.execution("PNG") }
    print(String(format: "SWIFT_FRAME %d wall_s %.6f trace_gpu_s %.6f", count, seconds, tracer.lastGPUTime))
}
