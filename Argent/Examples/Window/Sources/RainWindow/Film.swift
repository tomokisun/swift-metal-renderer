import Argent
import Foundation
import ImageIO
import RainScene
import simd

/// Four seconds of continuous motion sampled in time, with one physical
/// exposure and one display transform per frame.
struct WetTake: Codable, Equatable {
    let version: Int
    let width, height, fps: Int
    let frames, paths: [Int]
    let slices: Int
    let seed: UInt64
    let pathSeed: UInt32
    let shutter: Double
    let density: Double
    let lite: Bool

    init(_ settings: [String: String], lite: Bool) throws {
        func value<T: LosslessStringConvertible>(_ name: String, _ fallback: T) throws -> T {
            guard let text = settings[name] else { return fallback }
            guard let typed = T(text) else { throw ArgentError.invalid(name) }
            return typed
        }
        version = 2
        pathSeed = try value("--path-seed", UInt32(52771))
        fps = 24
        frames = [96]
        width = try value("--width", 3840)
        guard (32...8192).contains(width) else { throw ArgentError.invalid("幅") }
        height = Int((Double(width) * 9 / 16).rounded())
        try RenderSize(width, height).validate()
        slices = try value("--slices", 11)
        let spp = try value("--spp", 704)
        guard (1...63).contains(slices), !slices.isMultiple(of: 2),
            (1...250000).contains(spp), spp.isMultiple(of: slices)
        else { throw ArgentError.invalid("時分割数は奇数、sppは分割数の倍数です。") }
        paths = [spp]
        seed = try value("--seed", UInt64(52))
        shutter = try value("--shutter", 144.0)
        density = try value("--density", 1.56)
        guard (0...360).contains(shutter), (0...2).contains(density) else { throw ArgentError.invalid("雨量かシャッター") }
        self.lite = lite
    }

    func view(_ t: Float) -> Camera {
        let u = t / 4
        let eased = u * u * u * (10 + u * (-15 + 6 * u))
        let sway = Point(
            0.37 * sin(1.93 * t - 0.31) + 0.043 * sin(10.7 * t),
            0.28 * cos(2.27 * t + 0.35) + 0.058 * sin(12 * t), 0.19 * sin(2.1 * t))
        let eye = Point(-13.8 + 20 * eased, 4.7 - 10 * eased, 298 - 24 * eased) + sway
        let aim = Point(-3 + 7 * eased, 4.4 - 8 * eased, -3.8) + 0.36 * sway
        let focus = distance(eye, aim) - 1.23
        var camera = Camera(eye: eye, aim: aim, focalMM: 56, fStop: 5.6, focusMM: focus)
        camera.rollDegrees = 1.14 - 1.83 * eased + 0.16 * sin(2.8 * t)
        camera.blades = 11
        camera.objective = .standard
        return camera
    }

    func capture(_ number: Int, engine: Engine) throws -> Sensor {
        let span = shutter / (360 * Double(fps))
        let center = (Double(number) + 0.5) / Double(fps)
        let size = RenderSize(width, height)
        let start = center - span / 2, step = span / Double(slices)
        func record(_ k: Int) throws -> Sensor {
            let open = start + Double(k) * step
            let time = open + 0.5 * step
            let rain = try RainScene(weather: .midnight, seed: seed, density: density, lite: lite, time: time)
            let model = try engine.prepare(rain.scene)
            let random = pathSeed &+ UInt32(number * slices + k) &* 0x85ebca6b
            let lens = view(Float(open))
            let sensor = try model.camera(lens, size: size, maxBounces: lite ? 11 : 16, seed: random)
            try sensor.reset(lens, shutterEnd: view(Float(open + step)), time: Float(open), duration: Float(step))
            sensor.printSettings = rain.development
            sensor.printSettings.ev = -1.03
            sensor.printSettings.iso = 143
            sensor.radianceLimit = 116
            sensor.grainFrame = UInt32(number)
            try sensor.expose(samples: paths[0] / slices)
            return sensor
        }
        // The central exposure provides surface guides for denoising. Integrate
        // the other radiance estimates and sample counts before the sensor.
        let frame = try record(slices / 2)
        for i in 0..<slices where i != slices / 2 {
            try autoreleasepool { try frame.integrate(record(i)) }
        }
        guard frame.sampleCount == paths[0] else { throw ArgentError.invalid("積算が完了していません。") }
        return frame
    }

    func check(_ folder: URL) throws {
        let file = folder.appending(path: "Argent.json")
        if FileManager.default.fileExists(atPath: file.path) {
            let other = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
            guard other == self else { throw ArgentError.invalid("撮影条件を変えた場合は別の出力先を指定してください。") }
            return
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard !entries.contains(where: { $0.hasPrefix("frame-") }) else {
            throw ArgentError.invalid("不明な連番が存在します。")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: file, options: .atomic)
    }
}

func recordMotion(_ command: ArraySlice<String>) throws {
    var options = command
    guard let target = options.popFirst(), !target.isEmpty, !target.hasPrefix("-") else {
        throw ArgentError.invalid("連番の保存先が必要です。")
    }
    let folder = URL(filePath: target, directoryHint: .isDirectory)
    var settings = [String: String]()
    var flags = Set<String>()
    while let option = options.popFirst() {
        if ["--proof", "--lite", "--compare-filter"].contains(option) { flags.insert(option); continue }
        guard
            [
                "--first", "--last", "--width", "--spp", "--seed", "--slices", "--shutter", "--density",
                "--path-seed",
            ].contains(
                option),
            let value = options.popFirst(), settings[option] == nil
        else { throw ArgentError.invalid(option) }
        settings[option] = value
    }
    let take = try WetTake(settings, lite: flags.contains("--lite"))
    guard let first = Int(settings["--first"] ?? "0"), let last = Int(settings["--last"] ?? "95"),
        first >= 0, last >= first, last < 96
    else { throw ArgentError.invalid("フレーム範囲") }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try take.check(folder)
    let engine = try Engine(splitGlass: !take.lite)
    let start = Date()
    for i in first...last {
        if flags.contains("--proof") && ![0, 24, 48, 72, 95].contains(i) { continue }
        try autoreleasepool {
            let name = String(format: "frame-%04d.png", i)
            let file = folder.appending(path: name)
            if FileManager.default.fileExists(atPath: file.path) {
                guard let reader = CGImageSourceCreateWithURL(file as CFURL, nil),
                    let p = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [String: Any],
                    p[kCGImagePropertyPixelWidth as String] as? Int == take.width,
                    p[kCGImagePropertyPixelHeight as String] as? Int == take.height,
                    CGImageSourceGetStatus(reader) == .statusComplete
                else { throw ArgentError.invalid(name) }
                return
            }
            let stamp = Date()
            let frame = try take.capture(i, engine: engine)
            let scratch = folder.appending(path: ".writing-" + name)
            if flags.contains("--compare-filter") {
                frame.denoise = false
                try frame.savePNG(folder.appending(path: "raw-" + name))
                frame.denoise = true
                try frame.savePNG(folder.appending(path: "base-" + name))
            }
            frame.adaptiveDenoising = true
            try frame.savePNG(scratch)
            try FileManager.default.moveItem(at: scratch, to: file)
            let now = Date()
            let message = String(
                format: "%04d rain %d spp %.3f GPU s, %.2f wall s, %.1f total s\n",
                i, frame.sampleCount, frame.gpuSeconds, now.timeIntervalSince(stamp), now.timeIntervalSince(start))
            FileHandle.standardError.write(Data(message.utf8))
        }
    }
}
