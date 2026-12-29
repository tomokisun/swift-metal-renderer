import Argent
import Foundation
import simd

// The independent test replicates the measured Cornell apparatus with planes
// and upright quadrilateral blocks. No mesh, photographic pixels or mapped
// appearance enter this program. Coordinates follow the measurement sheet
// at https://bowers.cornell.edu/computer-graphics/data (millimeters).
private struct PlaneSample {
    let nm: Int
    let white, green, red, light: Float

    init(_ line: Substring) throws {
        let items = line.split(separator: ",", omittingEmptySubsequences: false)
        guard items.count == 5, let nm = Int(items[0]),
            let w = Float(items[1]), let g = Float(items[2]), let r = Float(items[3]), let e = Float(items[4]),
            [w, g, r].allSatisfy({ (0...1).contains($0) }), e > 0, e.isFinite
        else {
            throw ArgentError.invalid("分光反射率表")
        }
        self.nm = nm
        white = w
        green = g
        red = r
        light = e
    }
}

private func testRoom(_ samples: [PlaneSample], treatment: String) -> Stage {
    func value(_ field: KeyPath<PlaneSample, Float>) -> Color {
        [samples[0][keyPath: field], samples[1][keyPath: field], samples[2][keyPath: field]]
    }
    var room = Stage()
    // Sensitivity check only. "paint" uses the ordinary material default
    // at all painted surfaces, without optimizing reflectance for the photos.
    let specular: Float = treatment == "paint" ? 0.04 : 0
    let plaster = room.register(Substance(.plain, value(\.white), specular: specular))
    let green = room.register(Substance(.plain, value(\.green), specular: specular))
    let red = room.register(Substance(.plain, value(\.red), specular: specular))
    let tall =
        treatment != "matte"
        ? room.register(Substance(.plain, Color(repeating: 0.90), roughness: 0.045, metal: 1)) : plaster
    func sheet(_ a: Point, _ b: Point, _ c: Point, _ d: Point, _ surface: SurfaceID) {
        room.triangle(a, b, c, surface: surface)
        room.triangle(c, d, a, surface: surface)
    }
    let z: Float = 559.2, h: Float = 548.8
    sheet([552.8, 0, 0], .zero, [0, 0, z], [549.6, 0, z], plaster)
    sheet([556, h, 0], [556, h, z], [0, h, z], [0, h, 0], plaster)
    sheet([549.6, 0, z], [0, 0, z], [0, h, z], [556, h, z], plaster)
    sheet([0, 0, z], .zero, [0, h, 0], [0, h, z], green)
    sheet([552.8, 0, 0], [549.6, 0, z], [556, h, z], [556, h, 0], red)
    func block(_ corners: [Pair], height: Float, finish: SurfaceID) {
        let top = corners.map { Point($0.x, height, $0.y) }
        let down = Point(0, height, 0)
        sheet(top[0], top[1], top[2], top[3], finish)
        for i in 0..<4 {
            let j = (i + 1) % 4
            sheet(top[i] - down, top[i], top[j], top[j] - down, finish)
        }
    }
    block([[130, 65], [82, 225], [240, 272], [290, 114]], height: 165, finish: plaster)
    block([[423, 247], [265, 296], [314, 456], [472, 406]], height: 330, finish: tall)
    // Offset the panel 20 micrometers to avoid coincidence with the ceiling.
    room.panels = [
        Panel(
            center: [278, h - 0.02, 279.5], horizontal: [65, 0, 0], vertical: [0, 0, 52.5],
            radiance: value(\.light), reflectance: Color(repeating: 0.78))
    ]
    return room
}

func reflectanceBench(_ args: [String]) throws {
    guard args.count == 4, ["matte", "mirror", "paint"].contains(args[0]),
        let samples = Int(args[3]), (1...100_000).contains(samples)
    else {
        throw ArgentError.invalid("--box matte|mirror|paint 分光CSV 出力先 spp")
    }
    let text = try String(contentsOf: URL(filePath: args[1]), encoding: .utf8)
    let rows = try text.split(whereSeparator: \.isNewline).dropFirst().map(PlaneSample.init)
    guard rows.map(\.nm) == Array(stride(from: 400, through: 700, by: 4)) else {
        throw ArgentError.invalid("400〜700 nmを4 nm刻みで指定してください。")
    }
    let folder = URL(filePath: args[2], directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let settings = "\(args[0]),512,\(samples),\(text)"
    let gate = folder.appending(path: "Exposure.csv")
    if FileManager.default.fileExists(atPath: gate.path) {
        guard try String(contentsOf: gate, encoding: .utf8) == settings else {
            throw ArgentError.invalid("露光条件が異なります。")
        }
    } else {
        try settings.write(to: gate, atomically: true, encoding: .utf8)
    }
    // Nominal physical camera for both treatments. Compensate for the
    // finite-focus extension to keep the exact 25/55 pinhole field.
    var camera = Camera(eye: [278, 273, -1350], aim: [278, 273, 0], focalMM: 55, fStop: 0)
    camera.distortion = 0
    camera.aberration = 0
    camera.filmWidth = 25 * camera.imageDistance / 55
    let engine = try Engine()
    // Each channel transports one wavelength. The box has no fluorescence
    // or material terms that mix channels. Filter integration is offline.
    for index in stride(from: 0, to: rows.count, by: 3) {
        let group = (0..<3).map { rows[min(rows.count - 1, index + $0)] }
        let file = folder.appending(path: "bands-\(group[0].nm).exr")
        if FileManager.default.fileExists(atPath: file.path) { continue }
        let model = try engine.prepare(testRoom(group, treatment: args[0]))
        let film = try model.camera(camera, size: RenderSize(512, 512), maxBounces: 40, seed: UInt32(index) + 4051)
        film.radianceLimit = 0
        film.denoise = false
        try film.expose(samples: samples)
        try film.writeEXR(file, fullPrecision: true)
        print("\(args[0]) \(group[0].nm) nm, \(samples) samples, \(film.gpuSeconds) s")
    }
}
