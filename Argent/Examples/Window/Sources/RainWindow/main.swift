import Argent
import Foundation
import RainScene
import simd

func run() throws {
    var args = CommandLine.arguments.dropFirst()
    if args.first == "--movie" { try recordMotion(args.dropFirst()); return }
    guard !args.isEmpty, args.first != "--help" else {
        print(
            """
            RainWindow --movie DIR [--width 3840] [--slices 11] [--spp 704] [--first 0 --last 95] [--proof]
            RainWindow OUT.png [--weather midnight|sunset|blue|daylight] [--seed 121]
                       [--width 1200] [--height 800] [--spp 384] [--density 1]
                       [--ev 0] [--iso 235] [--yaw 0] [--pitch 0] [--roll 0]
                       [--focus 316.1] [--stop 3.5] [--focal 56] [--distance 314]
                       [--lite] [--disperse] [--exr] [--thin] [--adaptive-filter]
            """)
        return
    }
    let file = URL(filePath: args.removeFirst())
    guard file.pathExtension.lowercased() == "png" else { throw ArgentError.invalid("PNG") }
    var settings = [String: String]()
    var flags = Set<String>()
    let fields: Set<String> = [
        "--weather", "--seed", "--width", "--height", "--spp", "--density", "--ev", "--iso",
        "--yaw", "--pitch", "--roll", "--focus", "--stop", "--focal", "--distance",
    ]
    while let flag = args.popFirst() {
        if ["--lite", "--disperse", "--exr", "--thin", "--adaptive-filter"].contains(flag) {
            flags.insert(flag)
        } else {
            guard fields.contains(flag), let value = args.popFirst(), settings[flag] == nil else {
                throw ArgentError.invalid(flag)
            }
            settings[flag] = value
        }
    }
    func field<T: LosslessStringConvertible>(_ name: String, _ fallback: T) throws -> T {
        guard let text = settings[name] else { return fallback }
        guard let value = T(text) else { throw ArgentError.invalid(name) }
        return value
    }
    guard let weather = Weather(rawValue: settings["--weather"] ?? "midnight") else {
        throw ArgentError.invalid("天候")
    }
    let w = try field("--width", 1200), n = try field("--spp", 384)
    guard (16...8192).contains(w), (1...250000).contains(n) else { throw ArgentError.invalid("寸法・spp") }
    let size = try RenderSize(w, field("--height", (w * 2 + 1) / 3))
    try size.validate()
    let start = Date(), lite = flags.contains("--lite")
    var rain = try RainScene(
        weather: weather, seed: field("--seed", UInt64(121)), density: field("--density", Double(1)),
        lite: lite, disperse: flags.contains("--disperse"))
    var pose = rain.camera
    let d = try field("--distance", pose.eye.z)
    let yaw = try field("--yaw", Float(0))
    let tilt = try field("--pitch", Float(0))
    guard (84...1200).contains(d), abs(yaw) < 50, abs(tilt) < 50 else { throw ArgentError.invalid("視点") }
    pose.eye = [d * tan(yaw * .pi / 180), d * tan(tilt * .pi / 180), d]
    pose.aim = [0, 0, -3.8]
    pose.rollDegrees = try field("--roll", Float(0))
    pose.focalMM = try field("--focal", pose.focalMM)
    pose.focusMM = try field("--focus", distance(pose.eye, pose.aim) - 1.35)
    pose.fStop = try field("--stop", pose.fStop)
    if flags.contains("--thin") {
        pose.objective = nil
    } else {
        pose.objective = pose.focalMM < 45 ? .wide : (pose.focus / pose.focalMM < 4.9 ? .macro : .standard)
    }
    rain.development.ev = try field("--ev", rain.development.ev)
    rain.development.iso = try field("--iso", rain.development.iso)
    try pose.validate()
    let model = try Engine(splitGlass: !lite).prepare(rain.scene)
    print("\(rain.drops) drops, \(model.triangleCount) triangles, \(Date().timeIntervalSince(start))s to prepare")
    let sensor = try model.camera(pose, size: size, maxBounces: lite ? 11 : 16, seed: 8351)
    sensor.printSettings = rain.development
    sensor.adaptiveDenoising = flags.contains("--adaptive-filter")
    sensor.radianceLimit = 116
    if n >= 128 {
        print(try sensor.exposeAdaptively(budget: n, pilot: min(n / 8, 128)))
    } else {
        try sensor.expose(samples: n)
    }
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    if flags.contains("--exr") { try sensor.writeEXR(file.deletingPathExtension().appendingPathExtension("exr")) }
    try sensor.savePNG(file)
    print("\(weather.rawValue) \(file.lastPathComponent) \(sensor.gpuSeconds) GPU s")
}

do { try run() } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
