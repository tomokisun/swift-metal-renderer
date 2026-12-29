import Argent
import Foundation
import simd

/// A sensor in the air gap looks at concentrated light under a spherical lens.
/// Oversample the reference on a separate grid; never use the light map as truth.
func checkCaustics(_ folder: URL) throws {
    let engine = try Engine()
    var bench = Stage()
    let paper = bench.register(Substance(.plain, [0.56, 0.55, 0.52], relief: 0, specular: 0))
    let glass = bench.register(Substance(.glass, [0.954, 0.972, 0.995], refractiveIndex: 1.52))
    try bench.place(.plane(width: 420, depth: 420), surface: paper)
    try bench.place(.sphere(radius: 15, segments: 256), surface: glass, at: [0, 28, 0])
    bench.panels = [
        Panel(center: [0, 308, 0], horizontal: [25, 0, 0], vertical: [0, 0, 20], radiance: [95, 95, 95])
    ]
    var pose = Camera(eye: [0, 8, 0], aim: .zero, focalMM: 4, fStop: 0)
    pose.up = [0, 0, -1]
    pose.distortion = 0
    pose.aberration = 0
    let width = 128, height = 96
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func sample(
        _ model: Model, _ name: String, seed: UInt32, spp: Int, scale: Int = 1
    ) throws -> [Color] {
        let shot = try model.camera(
            pose, size: RenderSize(width * scale, height * scale), maxBounces: 10, seed: seed)
        shot.radianceLimit = 0
        shot.denoise = false
        shot.printSettings = Exposure(ev: -1, iso: 0, halo: 0, naturalFalloff: 0)
        try shot.expose(samples: spp)
        try shot.writeEXR(folder.appending(path: name + ".exr"), fullPrecision: true)
        try shot.savePNG(folder.appending(path: name + ".png"))
        let rgb = try shot.linearRGB()
        var result = [Color](repeating: .zero, count: width * height)
        for y in 0..<(height * scale) {
            for x in 0..<(width * scale) {
                let linear = rgb[y * width * scale + x]
                result[(y / scale) * width + x / scale] += linear / Float(scale * scale)
            }
        }
        return result
    }
    let cameraOnly = try engine.prepare(bench)
    let reference = try sample(cameraOnly, "Reference", seed: 11997, spp: 4096, scale: 4)
    let referenceMean = reference.reduce(.zero, +) / Float(reference.count)
    var output = ["method,seed,width,height,cameraSPP,photons,starts,gridBytes,rmse,mae,relativeMeanError"]
    func record(_ name: String, _ seed: UInt32, _ spp: Int, _ photons: Int, _ bytes: Int, _ values: [Color]) throws
    {
        var square = 0.0, absolute = 0.0
        for (x, y) in zip(values, reference) {
            let error = x - y
            square += Double(length_squared(error))
            absolute += Double(simd_abs(error).sum())
        }
        let count = Double(3 * reference.count)
        let mean = values.reduce(.zero, +) / Float(reference.count)
        let bias = Double((mean.sum() - referenceMean.sum()) / referenceMean.sum())
        let numbers = [sqrt(square / count), absolute / count, bias]
        let starts = spp * width * height + photons
        let text =
            "\(name),\(seed),\(width),\(height),\(spp),\(photons),\(starts),\(bytes),"
            + numbers.map { String(format: "%.8f", $0) }.joined(separator: ",")
        output.append(text)
        print(text)
        try (output.joined(separator: "\n") + "\n").write(
            to: folder.appending(path: "Caustics.csv"), atomically: true, encoding: .utf8)
    }
    // Equal numbers of path origins; camera and light paths need different
    // numbers of intersections, and the latter also build a reconstruction grid.
    let photons = 480 * width * height
    for seed: UInt32 in [911, 1597, 2197, 2731, 3191, 4073, 4591, 5003, 6361, 6829, 7951, 8111] {
        let a = try sample(cameraOnly, "Traced-\(seed)", seed: seed, spp: 512)
        try record("backward", seed, 512, 0, 0, a)
        bench.caustics = CausticPlane(
            surface: paper, center: .zero, horizontal: [21, 0, 0],
            vertical: [0, 0, -15.75], size: RenderSize(384, 288),
            photons: photons, seed: seed ^ 0x8ad30001, extendIndirect: false)
        let model = try engine.prepare(bench)
        let b = try sample(model, "Mapped-\(seed)", seed: seed, spp: 32)
        try record("both", seed, 32, photons, model.causticBytes, b)
        bench.caustics?.extendIndirect = true
        let joined = try engine.prepare(bench)
        let d = try sample(joined, "Apron-\(seed)", seed: seed, spp: 32)
        try record("apron", seed, 32, photons, joined.causticBytes, d)
        bench.caustics?.extendIndirect = false
        // Keep the spatial footprint fixed but catch long indirect returns
        // far outside the original frame.
        bench.caustics?.horizontal = [84, 0, 0]
        bench.caustics?.vertical = [0, 0, -63]
        bench.caustics?.size = RenderSize(1536, 1152)
        let wide = try engine.prepare(bench)
        let c = try sample(wide, "Extended-\(seed)", seed: seed, spp: 32)
        try record("extended", seed, 32, photons, wide.causticBytes, c)
    }
}
