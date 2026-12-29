import Argent
import Foundation
import Workshop

func run() throws {
    var args = CommandLine.arguments.dropFirst()
    if args.isEmpty || args.first == "--help" {
        print(
            """
            Glass OUT.png [--shot \(OpticalStudy.allCases.map(\.rawValue).joined(separator: "|"))]
            [--width 1200] [--height 800] [--spp 384] [--photons 67108864] [--resolution 1200]
            [--pt] [--no-dispersion] [--exr] [--lite]
            """)
        return
    }
    let file = URL(filePath: args.removeFirst())
    var height: Int?
    var width = 1200, samples = 384, photons = 1 << 26, grid: Int?
    var spectral = true, light = true, exr = false, lite = false
    var shot = OpticalStudy.prism
    while let option = args.popFirst() {
        func integer() throws -> Int {
            guard let text = args.popFirst(), let n = Int(text), n > 0 else {
                throw ArgentError.invalid(option)
            }
            return n
        }
        switch option {
        case "--shot":
            guard let text = args.popFirst(), let name = OpticalStudy(rawValue: text) else {
                throw ArgentError.invalid(option)
            }
            shot = name
        case "--width": width = try integer()
        case "--height": height = try integer()
        case "--spp": samples = try integer()
        case "--photons": photons = try integer()
        case "--resolution": grid = try integer()
        case "--pt": light = false
        case "--no-dispersion": spectral = false
        case "--exr": exr = true
        case "--lite": lite = true
        default: throw ArgentError.invalid(option)
        }
    }
    guard (16...7000).contains(width), (1...250_000).contains(samples),
        (4...8192).contains(grid ?? width), file.pathExtension.lowercased() == "png"
    else { throw ArgentError.invalid("画像サイズ、予算または出力ファイル名") }
    let size = RenderSize(width, height ?? (width * 2 + 1) / 3)
    let resolution = grid ?? width
    try size.validate()
    var scene = try shot.compose(dispersion: spectral, lite: lite)
    if height != nil { scene.camera = shot.framed(scene.camera, aspect: size.aspect) }
    if light {
        scene.stage.caustics?.photons = photons
        scene.stage.caustics?.size = RenderSize(resolution, (resolution * 2 + 1) / 3)
    } else {
        scene.stage.caustics = nil
    }
    let engine = try Engine(splitGlass: !lite)
    let model = try engine.prepare(scene.stage)
    print("\(model.triangleCount) triangles, \(model.causticGPUSeconds) s on light paths")
    let film = try model.camera(scene.camera, size: size, maxBounces: 24, seed: 701)
    film.printSettings = scene.exposure
    film.radianceLimit = 110
    if samples < 128 {
        try film.expose(samples: samples)
    } else {
        let survey = try film.exposeAdaptively(budget: samples, pilot: min(160, samples / 8))
        print(survey)
    }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    if exr { try film.writeEXR(file.deletingPathExtension().appendingPathExtension("exr")) }
    try film.savePNG(file)
    print("\(film.gpuSeconds) s, \(file.lastPathComponent)")
}

do { try run() } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
