import Argent
import Foundation
import Workshop

struct Options {
    var subject = "desk"
    var light: Lighting?
    var width = 1440, height = 960, samples = 96, depth = 16
    var path = "frame.png"
    var low = false, raw = false, fullPrecision = false, filter = true
    var focal, stop, focus, ev, temp, iso, halo, roll, saturation: Float?
    var iris: Float = 0.48
    var limit: Float = 60
    var time: Float = 0, duration: Float = 0
    var blades: Int?
    var eye, aim, endEye, endAim: Point?
    var endFocus: Float?
    var mode = Channel.photo
    var development: Development?
    var objective: Objective?
    var selectObjective = false
    var seed: UInt32 = 211
    var adaptive: Int?
    var tileSide: Int?
    var compare = false, milk = true, steam = true, paired = false
    var pour: Pour?

    init(_ arguments: [String]) throws {
        let positional = arguments.first.map { !$0.hasPrefix("-") } ?? false
        if positional { subject = arguments[0] }
        var stream = arguments.dropFirst(positional ? 1 : 0).makeIterator()
        var seen = Set<String>()
        func value() throws -> String {
            guard let v = stream.next(), !v.isEmpty else { throw ArgentError.invalid("値がありません") }
            return v
        }
        func number<T: LosslessStringConvertible>() throws -> T {
            let a = try value()
            guard let f = T(a) else { throw ArgentError.invalid(a) }
            return f
        }
        func list(_ n: Int) throws -> [Float] {
            let components = try value().components(separatedBy: ",")
            let values = components.compactMap(Float.init)
            guard components.count == n, values.count == n, values.allSatisfy(\.isFinite) else {
                throw ArgentError.invalid("\(n)個の数値をカンマで区切ってください。")
            }
            return values
        }
        while let name = stream.next() {
            guard seen.insert(name).inserted else { throw ArgentError.invalid("重複した引数 " + name) }
            switch name {
            case "--spp": samples = try number()
            case "--pilot": adaptive = try number()
            case "--tile": tileSide = try number()
            case "--width": width = try number()
            case "--height": height = try number()
            case "--depth": depth = try number()
            case "--out": path = try value()
            case "--seed": seed = try number()
            case "--light":
                guard let mode = Lighting(rawValue: try value()) else { throw ArgentError.invalid("光源") }
                light = mode
            case "--focal": focal = try number()
            case "--stop": stop = try number()
            case "--focus": focus = try number()
            case "--ev": ev = try number()
            case "--iso": iso = try number()
            case "--temp": temp = try number()
            case "--halo": halo = try number()
            case "--roll": roll = try number()
            case "--saturation": saturation = try number()
            case "--limit": limit = try number()
            case "--time": time = try number()
            case "--duration": duration = try number()
            case "--blades": blades = try number()
            case "--iris": iris = try number()
            case "--pour":
                let v = try list(4)
                pour = Pour(oscillations: v[0], width: v[1], rate: v[2], blend: v[3])
            case "--eye": eye = Point(try list(3))
            case "--aim": aim = Point(try list(3))
            case "--end-eye": endEye = Point(try list(3))
            case "--end-aim": endAim = Point(try list(3))
            case "--end-focus": endFocus = try number()
            case "--objective":
                selectObjective = true
                switch try value() {
                case "thin": objective = nil
                case "standard": objective = .standard
                case "macro": objective = .macro
                case "wide": objective = .wide
                default: throw ArgentError.invalid("撮影レンズ")
                }
            case "--process":
                guard let v = Development(rawValue: try value()) else { throw ArgentError.invalid("現像") }
                development = v
            case "--channel":
                let v = try value()
                guard let c = Channel.allCases.first(where: { String(describing: $0) == v }) else {
                    throw ArgentError.invalid(v)
                }
                mode = c
            case "--lite": low = true
            case "--exr": raw = true
            case "--float-exr": raw = true; fullPrecision = true
            case "--no-filter": filter = false
            case "--espresso": milk = false
            case "--no-steam": steam = false
            case "--inspect": compare = true
            case "--paired": paired = true
            default: throw ArgentError.invalid(name)
            }
        }
        try RenderSize(width, height).validate()
        guard (0...1).contains(iris), (1...40).contains(depth), (1...4_000_000).contains(samples),
            limit.isFinite, limit >= 0, time.isFinite, duration.isFinite, duration >= 0
        else {
            throw ArgentError.invalid("絞り、光路長、光量、時刻またはサンプル数")
        }
        if let tileSide {
            guard (8...4096).contains(tileSide), adaptive == nil else {
                throw ArgentError.invalid("--tile は 8...4096 の均一サンプリング専用です。")
            }
        }
        if let pilot = adaptive {
            guard (4...512).contains(pilot), samples >= pilot + 16, samples <= 250_000 else {
                throw ArgentError.invalid("--pilot 4...512 と --spp が予備露光より16以上多いことを確認してください。")
            }
        }
        guard URL(filePath: path).pathExtension.lowercased() == "png" else {
            throw ArgentError.invalid("--out には .png のパスを指定してください。")
        }
        guard milk || pour == nil else { throw ArgentError.invalid("--espresso と --pour は併用できません。") }
    }

    func compose() throws -> Composition {
        var scene: Composition
        if let shot = Shoot(rawValue: subject) {
            scene = shot.compose(light: light, lite: low, opening: iris, milk: milk)
        } else {
            switch subject {
            case "test":
                guard light == nil else { throw ArgentError.invalid("test は校正用の固定照明です。") }
                scene = Workshop.calibration(lite: low)
            case "emblem": scene = Workshop.emblem(opening: iris, light: light ?? .studio)
            case "body":
                scene = Workshop.rangefinder(lite: low, opening: iris, light: light ?? .window, props: false)
            case "coffee": scene = Workshop.coffee(lite: low, light: light ?? .window, milk: milk)
            default: throw ArgentError.invalid("シーン " + subject)
            }
        }
        if scene.stage.vapor == nil && (!steam || !milk || pour != nil) {
            throw ArgentError.invalid("コーヒーのあるシーンを指定してください。")
        }
        if let pattern = pour { scene.stage.pour = pattern }
        if !steam { scene.stage.vapor = nil }
        if selectObjective { scene.camera.objective = objective }
        if let eye { scene.camera.eye = eye }
        if let aim { scene.camera.aim = aim }
        if let focal { scene.camera.focalMM = focal }
        if let stop { scene.camera.fStop = stop }
        if let focus { scene.camera.focusMM = focus }
        if let roll { scene.camera.rollDegrees = roll }
        if let blades { scene.camera.blades = blades }
        if let ev { scene.exposure.ev = ev }
        if let temp { scene.exposure.temperature = temp }
        if let iso { scene.exposure.iso = iso }
        if let halo { scene.exposure.halo = halo }
        if let saturation { scene.exposure.saturation = saturation }
        scene.exposure.channel = mode
        if let development { scene.exposure.development = development }
        try scene.camera.validate()
        try scene.exposure.validate()
        return scene
    }

    static let usage = """
        argent [シーン] [オプション]
          desk  rangefinder  front  mechanism  porcelain  crema  morning  citrus  catalogue  bistro  night  body  coffee  test  emblem
          --light window|warm|cool|studio|dusk
          --out frame.png  --width 1440  --height 960  --spp 96  --depth 16  --seed 211
          --pilot N         独立した予備露光を含む --spp の平均予算を8×8画素ごとに配分
          --tile N          最大 N × N 画素ずつ均一サンプリング。光学処理は全画素共通
          --eye x,y,z  --aim x,y,z  --focal mm  --stop F  --focus mm  --roll 度  --blades 3...32
          --objective thin|standard|macro|wide   標準 F2.8、接写 F3.5、広角 F4.5 以上
          --end-eye x,y,z  --end-aim x,y,z  --end-focus mm  --time 秒  --duration 秒
          --ev -20...20  --iso 0...6400  --temp -1...1  --halo 0...1  --saturation 0...2
          --iris 0...1      被写体のカメラの絞り羽根
          --espresso  --pour 6.33,0.377,0.026,0.51  --no-steam
          --limit 60        光路ごとの輝度上限、0で解除
          --process film|bayer  --paired   同じ光量から両方を現像
          --channel photo|color|normals|depth|roughness  --inspect  --no-filter  --lite
          --exr             表示変換前の線形RGBを半精度で併記。--float-exr は単精度
        """
}
