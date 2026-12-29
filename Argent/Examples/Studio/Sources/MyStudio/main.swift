import Argent
import Foundation
import simd

// This separate SwiftPM client depends on the rendering library alone.
func studio() throws {
    let folder = URL(filePath: CommandLine.arguments.dropFirst().first ?? "Result", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var scene = Stage()
    let floor = scene.register(Substance(.slate, [0.11, 0.123, 0.131], roughness: 0.58))
    let gold = scene.register(
        Substance(.turned, [0.732, 0.447, 0.156], roughness: 0.26, metal: 0.94, anisotropy: 0.28))
    let ceramic = scene.register(Substance(.glaze, [0.04, 0.218, 0.257], roughness: 0.24, patina: 0.38))
    let water = scene.register(Substance(.glass, [0.943, 0.983, 0.997], roughness: 0, refractiveIndex: 1.52))
    try scene.place(.plane(width: 2400, depth: 2400), surface: floor)
    try scene.place(
        .box(size: [63, 51, 64], bevel: 6), surface: ceramic, at: [-44, 25.5, -21],
        rotation: simd_quatf(angle: 0.47, axis: [0, 1, 0]))
    let sphere = try Mesh.sphere(radius: 27, segments: 172)
    try scene.place(sphere, surface: water, at: [19, 27, 23])
    try scene.place(sphere, surface: gold, at: [52, 16.2, -19], scale: Point(repeating: 0.6))
    scene.ambient = [0.087, 0.092, 0.097]
    scene.panels = [
        Panel(
            center: [-146, 209, 62], horizontal: [116, 0, 0], vertical: [0, 0, 120], radiance: [6.94, 6.57, 6.21],
            feather: 0.14, grid: [2, 2]),
        Panel(
            center: [145, 105, -122], horizontal: [0, 0, 85], vertical: [0, 77, 0], radiance: [3.18, 3.76, 4.52]),
        Panel(
            center: [-6, 115, 276], horizontal: [99, 0, 0], vertical: [0, -77, 0], radiance: [1.43, 1.51, 1.63],
            grid: [3, 1], visibleToCamera: false),
    ]
    let pose = Camera(eye: [137, 117, 284], aim: [-6, 21, 5], focalMM: 53, fStop: 9.5, focusMM: 296)
    var plan = CaptureOptions(size: RenderSize(1440, 960), samples: 192, tileSide: 512)
    plan.exposure = Exposure(ev: 0.32, iso: 100, development: .bayer)
    let studio = try Engine().prepare(scene)
    let result = try studio.photograph(pose, options: plan, exr: folder.appending(path: "Study.exr"))
    try result.savePNG(folder.appending(path: "Study.png"))
    print("Saved \(result.image.width) × \(result.image.height), \(result.tileCount) tiles")
}
try studio()
