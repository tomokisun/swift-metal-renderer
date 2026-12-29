import Argent
import Foundation
import Workshop

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    if args.contains("--help") || args.contains("-h") { print(Options.usage); return }
    let opt = try Options(args)
    let start = Date()
    let scene = try opt.compose()
    let lens = scene.camera
    var end = lens
    if let eye = opt.endEye { end.eye = eye }
    if let aim = opt.endAim { end.aim = aim }
    if let distance = opt.endFocus { end.focusMM = distance }
    let dest = URL(filePath: opt.path)
    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    let engine = try Engine(splitGlass: !opt.low)
    let model = try engine.prepare(scene.stage)
    print(
        "\(engine.device.name)  \(model.triangleCount) triangles, \(opt.width) × \(opt.height), \(lens.focalMM) mm f/\(lens.fStop), focus \(lens.focus) mm"
    )
    if let side = opt.tileSide {
        var plan = CaptureOptions(size: RenderSize(opt.width, opt.height), samples: opt.samples, tileSide: side)
        plan.exposure = scene.exposure
        plan.seed = opt.seed
        plan.maxBounces = opt.depth
        plan.time = opt.time
        plan.duration = opt.duration
        plan.shutterEnd = end
        plan.radianceLimit = opt.limit
        plan.denoise = opt.filter
        let exr = opt.raw ? dest.deletingPathExtension().appendingPathExtension("exr") : nil
        var milestone = 0
        let photo = try model.photograph(lens, options: plan, exr: exr, fullPrecision: opt.fullPrecision) {
            progress in
            let step = Int(progress * 20)
            if step > milestone {
                milestone = step
                FileHandle.standardError.write(Data("\(step*5)%\n".utf8))
            }
        }
        try photo.savePNG(dest)
        if opt.paired {
            plan.exposure.development = scene.exposure.development == .film ? .bayer : .film
            plan.exposure.channel = .photo
            let next = dest.deletingPathExtension().appendingPathExtension(
                plan.exposure.development.rawValue + ".png")
            try model.photograph(lens, options: plan).savePNG(next)
        }
        if opt.compare {
            plan.samples = 1
            for ch in Channel.allCases where ch != .photo {
                plan.exposure.channel = ch
                let url = dest.deletingPathExtension().appendingPathExtension("\(ch).png")
                try model.photograph(lens, options: plan).savePNG(url)
            }
        }
        print(
            String(
                format: "%d paths/px, %d tiles, GPU %.3f s, total %.3f s", opt.samples, photo.tileCount,
                photo.gpuSeconds, Date().timeIntervalSince(start)))
        print(dest.path)
        return
    }
    let plate = try model.camera(
        lens, size: RenderSize(opt.width, opt.height), maxBounces: opt.depth, seed: opt.seed)
    try plate.reset(lens, shutterEnd: end, time: opt.time, duration: opt.duration)
    plate.printSettings = scene.exposure
    plate.radianceLimit = opt.limit
    plate.denoise = opt.filter
    if let pilot = opt.adaptive {
        let report = try plate.exposeAdaptively(budget: opt.samples, pilot: pilot)
        print(report)
    } else {
        try plate.expose(samples: opt.samples)
    }
    try plate.savePNG(dest)
    if opt.raw {
        try plate.writeEXR(
            dest.deletingPathExtension().appendingPathExtension("exr"), fullPrecision: opt.fullPrecision)
    }
    if opt.paired {
        plate.printSettings.channel = .photo
        let alternate: Development = scene.exposure.development == .film ? .bayer : .film
        plate.printSettings.development = alternate
        try plate.savePNG(dest.deletingPathExtension().appendingPathExtension(alternate.rawValue + ".png"))
    }
    if opt.compare {
        for ch in Channel.allCases where ch != .photo {
            plate.printSettings.channel = ch
            let url = dest.deletingPathExtension().appendingPathExtension("\(ch).png")
            try plate.savePNG(url)
        }
    }
    print(
        String(
            format: "%d paths/px, GPU %.3f s, total %.3f s", plate.sampleCount, plate.gpuSeconds,
            Date().timeIntervalSince(start)))
    print(dest.path)
}
do { try run() } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
