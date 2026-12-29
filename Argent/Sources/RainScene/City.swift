import Argent
import Foundation
import simd

public enum Weather: String, CaseIterable, Sendable {
    case midnight, blue, sunset, daylight

    var clouds: (Color, Color) {
        switch self {
        case .midnight: ([0.091, 0.079, 0.113], [0.007, 0.015, 0.034])
        case .blue: ([0.36, 0.573, 0.812], [0.045, 0.092, 0.241])
        case .sunset: ([1.33, 0.573, 0.26], [0.063, 0.081, 0.262])
        case .daylight: ([1.97, 2.08, 2.12], [0.62, 0.853, 1.098])
        }
    }
    var evening: Float {
        switch self {
        case .midnight: 1
        case .blue: 0.67
        case .sunset: 0.47
        case .daylight: 0.035
        }
    }
}

struct City {
    var scene: Stage
    let weather: Weather
    var random: Generator
    private let cube: Mesh, bulb: Mesh
    private let roadLevel: Float = -1470

    init(pane: Stage, weather: Weather, seed: UInt64) throws {
        scene = pane
        self.weather = weather
        random = Generator(seed: seed)
        cube = try .box(size: .one)
        bulb = try .sphere(radius: 1, segments: 12)
    }

    private mutating func draw() -> Float { Float(random.uniform()) }

    private mutating func material(_ color: Color, rough: Float = 0.63, metal: Float = 0) -> SurfaceID {
        scene.register(Substance(.plain, color, roughness: rough, metal: metal))
    }

    private mutating func glow(_ color: Color) -> SurfaceID {
        scene.register(Substance(.emitter, color))
    }

    private mutating func box(_ p: Point, _ extent: Point, _ m: SurfaceID) throws {
        try scene.place(cube, surface: m, at: p, scale: extent)
    }

    private mutating func lamp(_ p: Point, radius: Float, _ m: SurfaceID) throws {
        try scene.place(bulb, surface: m, at: p, scale: Point(repeating: radius))
    }

    private mutating func horizon() throws {
        let (base, top) = weather.clouds
        let fog = 0.084 + 0.114 * (1 - weather.evening)
        scene.ambient = base * fog
        let distance: Float = 94000
        let width: Float = 134000
        for j in 0..<140 {
            let y = Float(j) * 600 - 3300
            let color = top + (base - top) * exp(-max(0, y) / 11600)
            let m = glow(color)
            let a = Point(-width, y, -distance), b = Point(width, y, -distance)
            let up = Point(0, 600, 0)
            scene.triangle(a, b, b + up, surface: m)
            scene.triangle(a, b + up, a + up, surface: m)
        }
        let paint = scene.register(
            Substance(
                .plain, [0.071, 0.078, 0.085], roughness: 0.26,
                anisotropy: 0.65, specular: 0.106))
        try scene.place(.plane(width: 95000, depth: 107000), surface: paint, at: [0, roadLevel, -53000])
        let sky = Panel(
            center: [2000, 28000, -23000], horizontal: [24000, 0, 0], vertical: [0, 0, 26000],
            radiance: 1.45 * base, feather: 0.55, grid: .zero)
        scene.panels.append(sky)
        let lamp = material([0.052, 0.061, 0.069], rough: 0.33, metal: 0.76)
        let curb = material([0.28, 0.25, 0.206])
        for sign: Float in [-1, 1] {
            try box([sign * 5800, roadLevel + 79, -42000], [1900, 158, 83000], curb)
            try box([sign * 5020, roadLevel + 382, -31000], [80, 65, 58500], lamp)
            for i in 0..<19 {
                try box([sign * 5020, roadLevel + 261, -Float(i) * 3100 - 1800], [69, 394, 69], lamp)
            }
        }
    }

    private mutating func buildings() throws {
        let ratio = weather.evening
        let black = material([0.053, 0.063, 0.078])
        let timber = material([0.18, 0.081, 0.042])
        let slate = material([0.258, 0.285, 0.31])
        let concrete = material([0.428, 0.44, 0.446])
        let navy = material([0.043, 0.084, 0.123], rough: 0.24, metal: 0.51)
        let walls = [black, timber, slate, concrete, navy]
        let room: [Color] = [
            [1, 0.328, 0.073], [0.704, 0.879, 1], [1, 0.672, 0.274], [0.152, 0.604, 0.661], [1, 0.894, 0.714],
        ]
        let windows = room.map { glow($0 * (0.31 * ratio + 0.027)) }
        let bright = room.map { glow($0 * (1.7 * ratio + 0.064)) }
        let atmos = weather.clouds.0
        for j in -6...6 {
            let width: Float = 5900
            let col = Float(j) * width
            let h = 4980 + draw() * 21200
            let z = -62000 - 12000 * draw()
            let shade = glow(atmos * (0.062 + 0.35 * draw()) * (1 - 0.48 * ratio))
            try box([col, roadLevel + h / 2, z], [width - 85, h, 5300], shade)
            let floors = Int(h / 2900)
            for level in 0..<floors {
                for k in -1...1 {
                    let light = windows[Int(draw() * 4.99)]
                    if draw() < 0.38 {
                        try box(
                            [col + 1480 * Float(k), 1080 + 2900 * Float(level), z + 2663], [1113, 1278, 48], light)
                    }
                }
            }
        }
        let bars = [
            glow([7.7, 0.171, 0.091] * ratio), glow([0.07, 1.24, 2.94] * ratio),
            glow([2.017, 0.863, 0.31] * ratio), glow([1.5, 1.9, 1.4] * ratio),
        ]
        for sign: Float in [-1, 1] {
            var z: Float = -3000
            for j in 0..<12 {
                let depth = 3900 + draw() * 4300
                let h = 6900 + 3020 * floor(6 * draw())
                let near = 6810 + draw() * 1820
                let x = sign * (near + 3600)
                let style = walls[Int(draw() * 4.999)]
                try box([x, roadLevel + h / 2, z - depth / 2], [7200, h, depth - 300], style)
                for k in 0..<Int(h / 3180) {
                    let y = 450 + Float(k) * 3180
                    if draw() < 0.22 { continue }
                    let type = Int(draw() * 4.99)
                    let color = k == 0 && draw() > 0.42 ? bright[type] : windows[type]
                    let face = sign * (near - 75)
                    for b in 0..<3 {
                        let length = depth / 3
                        let center = z - length * (Float(b) + 0.5)
                        if draw() < 0.33 { continue }
                        try box([face, y, center], [141, 1580, length * 0.68], color)
                    }
                }
                if j > 0 && j < 8 && draw() < 0.71 {
                    let y = 1700 + draw() * 2250
                    let center = Point(sign * (near - 635), y, z - 1810)
                    let m = bars[Int(draw() * 3.99)]
                    try box(center, [1140, 2780, 315], black)
                    try box(center + [0, 0, 167], [1040, 2669, 28], m)
                    for band in 0..<5 {
                        try box(center + Point(0, Float(band - 2) * 435, 193), [776, 125, 22], black)
                    }
                }
                z -= depth
                if z < -58000 { break }
            }
        }
    }

    private mutating func road(time: Float) throws {
        let power = weather.evening
        let tail: Color = [42.1, 0.67, 0.143] * power
        let head: Color = [34.4, 38.5, 43.4] * power
        let red = glow(tail)
        let white = glow(head)
        let amber = glow([66.32, 24.72, 4.39] * power)
        let orange = glow([19.22, 5.36, 0.81] * power)
        let blue = glow([1.69, 39.63, 29.83] * power)
        let pole = material([0.031, 0.041, 0.045], rough: 0.283, metal: 0.65)
        let steel = material([0.153, 0.157, 0.166], rough: 0.196, metal: 0.87)
        let plaque = material([0.009, 0.017, 0.027], rough: 0.088)
        // Alternating poles on one side, warm and neutral light in the distance.
        let leftContinuous = draw() > 0.5
        let laneOffset: Float = 900 * draw() - 520
        for i in 0..<8 {
            let z = -6400 - Float(i) * 6300 - draw() * 2260
            for sign: Float in [-1, 1] {
                if (sign < 0) != leftContinuous && i % 3 != 1 { continue }
                let post = Point(sign * 5310, 1250, z - (sign < 0 ? 3860 : 0))
                let y: Float = 3180 + draw() * 775
                try box(post, [144, 5330, 144], steel)
                let arm = Point(sign * 4120, y, post.z)
                try box(arm, [2750, 118, 154], steel)
                let offset = sign * (2720 + draw() * 784)
                try box([offset, y - 147, post.z], [541, 235, 338], pole)
                try lamp([offset, y - 257, post.z], radius: 82 + 43 * draw(), i % 4 == 3 ? white : amber)
            }
        }
        let signal = draw()
        for sign: Float in [-1, 1] {
            if sign > 0 && signal < 0.57 { continue }
            let z: Float = -18820 + sign * 1455 - draw() * 5089
            try box([sign * 3640, 2510, z], [3330, 82, 84], pole)
            try box([sign * 2210, 2500, z], [1220, 450, 222], plaque)
            for i in -1...1 {
                let x = sign * 2210 + Float(i) * 386
                let lit = i == (signal < 0.76 ? -1 : 1)
                try lamp([x, 2500, z + 109], radius: 141, lit ? (signal < 0.76 ? blue : red) : pole)
            }
        }
        for lane in -1...1 {
            let count = lane == 0 ? 3 : 6
            var z: Float = -6930 - 10500 * draw()
            if lane == 0 { z -= 15900 * draw() }
            // Moving traffic. Reserve the gaps chosen at time zero, so no
            // vehicle appears just because the far culling plane was crossed.
            let elapsed = max(0, time)
            let shift: Float = lane < 0 ? (elapsed - 0.39 * (1 - exp(-elapsed / 0.39))) * 1120 : -790 * elapsed
            for j in 0..<count {
                let x = Float(lane) * 2430 + (draw() - 0.5) * 865 + laneOffset
                let paint = draw() > 0.5 ? steel : plaque
                let front = z + shift
                try box([x, -892, front - 1450], [1810, 915, 3700], paint)
                try box([x, -324, front - 1870], [1604, 481, 1914], plaque)
                let line = -885 + 342 * draw()
                let side = 484 + 281 * draw()
                let intensity = 0.32 + 0.75 * draw()
                for sign: Float in [-1, 1] {
                    let point = Point(x + side * sign, line + 27 * draw(), front + 435)
                    let beam = lane < 0 ? white : red
                    if j == 0 || (j == 1 && lane < 0) {
                        // Sample the closest lights explicitly to resolve reflections
                        // in the damp road without a high-variance specular search.
                        let axis: Float = lane < 0 ? 142 : 166
                        let color = intensity * (lane < 0 ? head : tail)
                        scene.panels.append(
                            Panel(
                                center: point, horizontal: [axis, 0, 0], vertical: [0, 65, 0],
                                radiance: color, feather: 0.15))
                        try box(point - [0, 0, 17], [axis * 2 + 31, 174, 19], pole)
                    } else {
                        try box(point, [258, 121, 72], beam)
                    }
                    if j % 3 == 1 { try lamp(point + Point(sign * 161, -95, 0), radius: 58, orange) }
                }
                z -= 7270 + 5600 * draw()
                if z < -58000 { break }
            }
        }
    }

    mutating func populate(time: Float) throws {
        try horizon()
        try buildings()
        try road(time: time)
    }
}
