import Argent
import Foundation
import ImageIO
import Workshop

/// Frame numbers refer to the complete sequence, even when a single cut is selected.
struct Plan {
    let output: URL
    let proof: Bool
    let interactive: Bool
    let sequence: [Move]
    let evening: Bool
    let resolution: RenderSize
    let spp: Int?
    let first, last: Int
    let only: Int?
    let seed: UInt32
    let stop: Float

    init(_ args: [String]) throws {
        guard let directory = args.first, !directory.hasPrefix("--"), !directory.isEmpty else {
            throw ArgentError.invalid("出力フォルダを指定してください。")
        }
        output = URL(filePath: directory, directoryHint: .isDirectory)
        var options = [String: String]()
        var flags = Set<String>()
        var args = args.dropFirst().makeIterator()
        while let name = args.next() {
            switch name {
            case "--lite", "--proof", "--night":
                guard flags.insert(name).inserted else { throw ArgentError.invalid(name) }
            case "--width", "--spp", "--first", "--last", "--take", "--seed", "--shutter":
                guard options[name] == nil, let value = args.next() else { throw ArgentError.invalid(name) }
                options[name] = value
            default: throw ArgentError.invalid(name)
            }
        }
        proof = flags.contains("--proof")
        interactive = flags.contains("--lite")
        evening = flags.contains("--night")
        sequence = evening ? Move.evening : Move.story
        func argument<T: LosslessStringConvertible>(_ name: String) throws -> T? {
            guard let s = options[name] else { return nil }
            guard let v = T(s) else { throw ArgentError.invalid(name) }
            return v
        }
        let width: Int = try argument("--width") ?? (proof ? 960 : 3840)
        guard (1...16384).contains(width) else { throw ArgentError.invalid("画像サイズ") }
        resolution = RenderSize(width, Int((Double(width) * 9 / 16).rounded()))
        try resolution.validate()
        spp = try argument("--spp") ?? (proof ? 24 : nil)
        let total = sequence.reduce(0) { $0 + $1.frames }
        first = try argument("--first") ?? 0
        last = try argument("--last") ?? total - 1
        only = try argument("--take")
        seed = try argument("--seed") ?? 8623
        stop = try argument("--shutter") ?? 180
        guard first >= 0, last >= first, last < total, (0...360).contains(stop),
            (1...4_000_000).contains(spp ?? 1), (1...sequence.count).contains(only ?? 1)
        else {
            throw ArgentError.invalid("フレーム範囲、サンプル数またはシャッター開角")
        }
        if let only {
            let start = sequence.prefix(only - 1).reduce(0) { $0 + $1.frames }
            let end = start + sequence[only - 1].frames
            guard last >= start, first < end else { throw ArgentError.invalid("指定カット外のフレームです。") }
        }
    }
}

// Refuse to mix image dimensions, sample budgets, seeds or shutter settings
// in a resumed render. A range only controls which frames are materialized.
struct Recipe: Codable, Equatable {
    var version = 1
    var width, height: Int
    var paths: [Int]
    var shutter: Float
    var seed: UInt32
    var lite: Bool
    var fps = 24
    var frames: [Int]

    init(_ plan: Plan) {
        width = plan.resolution.width
        height = plan.resolution.height
        frames = plan.sequence.map(\.frames)
        paths = plan.sequence.map { plan.spp ?? $0.paths }
        seed = plan.seed
        shutter = plan.stop
        lite = plan.interactive
    }
    func check(_ directory: URL) throws {
        let url = directory.appending(path: "Argent.json")
        if FileManager.default.fileExists(atPath: url.path) {
            let previous = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            guard previous == self else {
                throw ArgentError.invalid("既存の連番と描画設定が異なります。別の出力先を指定してください。")
            }
        } else {
            let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            guard !files.contains(where: { $0.hasPrefix("frame-") && $0.hasSuffix(".png") }) else {
                throw ArgentError.invalid("描画設定が不明な連番があります。別の出力先を指定してください。")
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(self).write(to: url, options: .atomic)
        }
    }

    func verify(_ url: URL) throws {
        guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [String: Any],
            properties[kCGImagePropertyPixelWidth as String] as? Int == width,
            properties[kCGImagePropertyPixelHeight as String] as? Int == height,
            CGImageSourceGetStatus(image) == .statusComplete
        else {
            throw ArgentError.invalid("既存フレームの形式かサイズが異なります。" + url.lastPathComponent)
        }
    }
}

func render(_ plan: Plan) throws {
    try FileManager.default.createDirectory(at: plan.output, withIntermediateDirectories: true)
    let recipe = Recipe(plan)
    try recipe.check(plan.output)
    let engine = try Engine(splitGlass: !plan.interactive)
    let started = Date()
    var offset = 0
    for (i, move) in plan.sequence.enumerated() {
        let base = offset
        offset += move.frames
        if let only = plan.only, only != i + 1 { continue }
        if offset <= plan.first || base > plan.last { continue }
        let target = plan.spp ?? move.paths
        try autoreleasepool {
            let view = move.take.compose(light: move.lighting, lite: plan.interactive)
            let subject = try engine.prepare(view.stage)
            let back = try subject.camera(move.entry, size: plan.resolution, maxBounces: 16)
            back.printSettings = Exposure(
                ev: move.ev, iso: 90, halo: 0.053, naturalFalloff: 0.76, temperature: 0.037, saturation: 0.95)
            if plan.evening {
                back.printSettings = view.exposure
                back.printSettings.ev = move.ev
                back.printSettings.iso = 180
            }
            let positions = plan.proof ? [0, move.frames / 2, move.frames - 1] : Array(0..<move.frames)
            for frame in positions {
                let number = frame + base
                if number < plan.first || number > plan.last { continue }
                let file = plan.output.appending(path: String(format: "frame-%04d.png", number))
                if FileManager.default.fileExists(atPath: file.path) { try recipe.verify(file); continue }
                let temporary = plan.output.appending(path: ".partial-\(number).png")
                let t = Float(frame) + 0.5
                let radius = plan.stop / 720
                let a = move.camera(frame: t - radius), b = move.camera(frame: t + radius)
                try back.reset(
                    a, shutterEnd: b, seed: plan.seed &+ UInt32(number) &* 353, time: Float(number) / 24,
                    duration: plan.stop / 8640)
                back.grainFrame = UInt32(number)
                if plan.evening && target >= 128 {
                    try back.exposeAdaptively(budget: target, pilot: min(64, target / 8))
                } else {
                    try back.expose(samples: target)
                }
                try back.savePNG(temporary)
                try FileManager.default.moveItem(at: temporary, to: file)
                let line = String(
                    format: "%04d %@ %d spp %.3f GPU s, total %.1f s\n",
                    number, move.take.rawValue, target, back.gpuSeconds, Date().timeIntervalSince(started))
                FileHandle.standardError.write(Data(line.utf8))
            }
        }
    }
}

if CommandLine.arguments.dropFirst().contains("--help") {
    print(
        """
        argent-film 出力フォルダ [--proof] [--night] [--lite] [--width 3840] [--spp N]
                    [--first 0] [--last \(Move.story.reduce(0){$0+$1.frames}-1)] [--take 1...\(Move.story.count)] [--seed 8623] [--shutter 180]
        24 fps。カット番号は1始まり、フレーム番号は0始まりで両端を含みます。
        --night は6枚構成のレンズでピントを送る別の5秒間です（1カット、0〜119）。
        --proof は各カットの先頭・中央・末尾のみ。--shutter はシャッター開角（度）です。
        同じ条件の連番は中断箇所から再開します。描画内容を変更した場合は出力先も変更してください。
        """)
    exit(0)
}
do { try render(Plan(Array(CommandLine.arguments.dropFirst()))) } catch {
    FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
    exit(1)
}
