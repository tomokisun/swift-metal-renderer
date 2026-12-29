import Argent
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Workshop

/// Compare identical one-sample camera paths with and without reprojection.
/// Each reference is an independent, many-sample exposure at the same pose.
private struct ErrorTotals {
    var square: Double = 0
    var absolute: Double = 0
    var count = 0

    mutating func compare(_ candidate: CGImage, to reference: CGImage) throws {
        guard let a = candidate.dataProvider?.data, let b = reference.dataProvider?.data,
            candidate.bytesPerRow == reference.bytesPerRow, candidate.width == reference.width,
            candidate.height == reference.height, candidate.bitsPerPixel == 32,
            let raw = CFDataGetBytePtr(a), let target = CFDataGetBytePtr(b)
        else {
            throw ArgentError.invalid("比較画像の形式")
        }
        for row in 0..<candidate.height {
            for x in 0..<candidate.width {
                let offset = row * candidate.bytesPerRow + x * 4
                for byte in offset..<(offset + 3) {
                    let d = Double(raw[byte]) - Double(target[byte])
                    absolute += abs(d)
                    square += d * d
                    count += 1
                }
            }
        }
    }

    var rms: Double { sqrt(square / Double(count)) }
    var meanAbsolute: Double { absolute / Double(count) }
}

private func write(_ image: CGImage, to url: URL) throws {
    guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else {
        throw ArgentError.resource(url.lastPathComponent)
    }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw ArgentError.resource(url.lastPathComponent) }
}

func run(_ args: [String]) throws {
    if args.first == "--box" {
        try reflectanceBench(Array(args.dropFirst()))
        return
    }
    if args.first == "--caustics", args.count == 2 {
        try checkCaustics(URL(filePath: args[1], directoryHint: .isDirectory))
        return
    }
    if args.first == "--spots", args.count == 2 {
        try opticalSpots(URL(filePath: args[1], directoryHint: .isDirectory)); return
    }
    if args.first == "--optics", args.count == 2 {
        try checkField(URL(filePath: args[1], directoryHint: .isDirectory))
        return
    }
    guard args.count >= 1, args.count <= 4, args[0] != "--help" else {
        print("argent-lab --optics|--spots|--caustics 出力フォルダ")
        print("argent-lab --box matte|mirror|paint 分光CSV 出力フォルダ spp")
        print("argent-lab 出力フォルダ [desk|front|crema|...|all] [比較用spp、既定256] [移動フレーム数、既定96]")
        return
    }
    let root = URL(filePath: args[0], directoryHint: .isDirectory)
    let referenceSPP = args.count > 2 ? Int(args[2]) ?? 0 : 256
    let steps = args.count > 3 ? Int(args[3]) ?? 0 : 96
    guard (16...32768).contains(referenceSPP), (16...2048).contains(steps) else {
        throw ArgentError.invalid("sppまたはフレーム数")
    }
    let group = args.count > 1 ? args[1] : "desk"
    let shots = Shoot.allCases.filter { group == "all" || $0.rawValue == group }
    guard !shots.isEmpty else { throw ArgentError.invalid("シーン") }
    let engine = try Engine(splitGlass: false)
    let size = RenderSize(291, 445)
    var lines = ["shot,frames,checks,width,height,referenceSPP,untrackedRMSE,trackedRMSE,untrackedMAE,trackedMAE"]
    for shot in shots {
        let output = root.appending(path: shot.rawValue, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let view = shot.compose(lite: true)
        let pose = view.camera.fitting(aspect: 896 / 1371)
        let model = try engine.prepare(view.stage)
        let single = try model.camera(pose, size: size, maxBounces: 9)
        let tracked = try model.camera(pose, size: size, maxBounces: 9)
        let reference = try model.camera(pose, size: size, maxBounces: 9)
        for sensor in [single, tracked, reference] {
            sensor.printSettings = view.exposure
            sensor.printSettings.iso = 0
            sensor.printSettings.halo = 0
            sensor.radianceLimit = 12
        }
        var original = ErrorTotals(), corrected = ErrorTotals()
        var checks = 0
        for frame in 0..<steps {
            try autoreleasepool {
                let lens = pose.inspectionOrbit(frame: frame, count: steps).viewfinder()
                let seed = UInt32(211 + frame)
                try tracked.track(lens, seed: seed)
                try tracked.expose(samples: 1)
                let image = try tracked.snapshot()
                let number = String(format: "%04d", frame)
                try write(image, to: output.appending(path: "view-" + number + ".png"))
                if frame % (steps / 8) == steps / 8 - 1 {
                    try single.reset(lens, seed: seed)
                    try single.expose(samples: 1)
                    let baseline = try single.snapshot()
                    try reference.reset(lens, seed: 71731 &+ seed)
                    try reference.expose(samples: referenceSPP)
                    let truth = try reference.snapshot()
                    try write(baseline, to: output.appending(path: "single-" + number + ".png"))
                    try write(truth, to: output.appending(path: "reference-" + number + ".png"))
                    try original.compare(baseline, to: truth)
                    try corrected.compare(image, to: truth)
                    checks += 1
                }
            }
        }
        let errors = [original.rms, corrected.rms, original.meanAbsolute, corrected.meanAbsolute]
        let row =
            "\(shot.rawValue),\(steps),\(checks),\(size.width),\(size.height),\(referenceSPP),"
            + errors.map { String(format: "%.6f", $0) }.joined(separator: ",")
        print(row)
        lines.append(row)
        try (lines.joined(separator: "\n") + "\n").write(
            to: root.appending(path: "Tracking.csv"), atomically: true, encoding: .utf8)
    }
}

do { try run(Array(CommandLine.arguments.dropFirst())) } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
