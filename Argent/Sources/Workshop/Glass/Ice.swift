import Argent
import Foundation
import simd

private struct Pockets {
    private var occupied = [(Point, Float)]()
    private var state: UInt64 = 721115
    mutating func draw() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return (Float(state >> 40) + 0.5) / 16777216
    }

    mutating func free(at point: Point, radius: Float) -> Bool {
        for (center, r) in occupied where distance(center, point) < (r + radius) + 0.012 { return false }
        occupied.append((point, radius))
        return true
    }
}

/// Air remains a distinct medium surrounded by liquid. Place small clusters
/// against the inner contour, leaving a film of water between bubble and wall.
func bubbleFilm(in stage: inout Stage, liquid: SurfaceID, lite: Bool) throws {
    let air = stage.register(Substance(.glass, .one, refractiveIndex: 1.00027, exterior: liquid))
    let mesh = try Mesh.sphere(radius: 1, segments: lite ? 8 : 16)
    var random = Pockets()
    for _ in 0..<135 {
        let seed = random.draw() * 2 * Float.pi
        let rise = 18 + 45 * random.draw()
        for _ in 0..<Int(2 + random.draw() * 6) {
            let r = 0.042 + 0.37 * pow(random.draw(), 3)
            let a = seed + 0.09 * (random.draw() - 0.5)
            let y = rise + 2.72 * (random.draw() - 0.5)
            if y + r >= 63.6 { continue }
            let drift = 0.026 * sin(a * 7 + y * 0.051) + 0.031 * cos(a * 4 - y * 0.092)
            let radial = 38.18 - (93 - y) * 0.088 + drift - (r * 1.007 + 0.013)
            let p = Point(radial * cos(a), y, radial * sin(a))
            if random.free(at: p, radius: r) {
                try stage.place(mesh, surface: air, at: p, scale: Point(repeating: r))
            }
        }
    }
}

/// Height of the waterline in a rounded cube at static equilibrium. Cross
/// section area scales as (1 - |h|^n)^(2/n) in the ideal superellipsoid.
private func floatingLevel(power: Float, ratio: Float) -> Float {
    let count = 4096
    var area = [Float]()
    for j in 0..<count {
        let t = (Float(j) + 0.5) * 2 / Float(count) - 1
        area.append(pow(1 - pow(abs(t), power), 2 / power))
    }
    var left = area.reduce(0, +) * ratio
    for (i, a) in area.enumerated() {
        if left <= a { return (Float(i) + left / a) * 2 / Float(count) - 1 }
        left -= a
    }
    return 1
}

func freeze(in stage: inout Stage, liquid: SurfaceID, count: Int, spectral: Bool, lite: Bool) throws -> [Point] {
    let n: Float = 7.1
    let level = floatingLevel(power: n, ratio: 0.917)
    let origin = 64.12 - 19 * level
    let ice = Substance(.glass, [0.987, 0.994, 0.997], refractiveIndex: 1.31, abbeNumber: spectral ? 64 : nil)
    let dry = stage.register(ice)
    var submerged = ice
    submerged.exterior = liquid
    let wet = stage.register(submerged)

    // A single contour is shared by the drink, the wet ice and the exposed crest.
    var sections = [[Point]](), join = 0
    let divisions = lite ? 64 : 116
    var levels = (0...divisions).map { j in sin(0.998 * Float.pi * (Float(j) / Float(divisions) - 0.5)) }
    levels.removeAll { abs($0 - level) < 0.003 }
    levels.append(level)
    levels.sort()
    var angles = [(Pair, Float)]()
    for i in 0..<count {
        let a = (2 * Float.pi * Float(i)) / Float(count)
        let side = pow(abs(cos(a + 0.459)), n) + pow(abs(sin(a + 0.459)), n)
        angles.append((Pair(cos(a), sin(a)) * pow(side, -1 / n), a))
    }
    for h in levels {
        let outer = 19 * pow(1 - pow(abs(h), n), 1 / n)
        var row = [Point]()
        for (v, a) in angles {
            let r =
                outer + 0.281 * sin(7 * a + 2.6 * h) + 0.137 * cos(11 * a - h * 8.34) + 0.036
                * sin(33 * a + 17.4 * h)
            let xz = v * r
            let base = origin + 19 * h
            let tilt = 0.013 * xz.x + 0.018 * xz.y + 0.08 * cos(9 * a)
            let deformed = base + (h - level) * 0.65 * tilt
            row.append([xz.x, h == level ? 64.12 : deformed, xz.y])
        }
        if h == level { join = sections.count }
        sections.append(row)
    }
    try stage.place(solid(sections, through: join), surface: wet)
    try stage.place(solid(sections, first: join), surface: dry)
    let air = stage.register(Substance(.glass, .one, refractiveIndex: 1.00027, exterior: dry))
    let bubble = try Mesh.sphere(radius: 1, segments: lite ? 6 : 10)
    var random = Pockets()
    for _ in 0..<690 {
        let a = 2 * Float.pi * random.draw(), r = 11 * pow(random.draw(), 1.6)
        let point = Point(r * cos(a), origin + 26 * (random.draw() - 0.5), r * sin(a))
        let scale: Float = 0.04 + 0.25 * pow(random.draw(), 4)
        let height = scale * (1 + 2.4 * random.draw())
        if random.free(at: point, radius: height) {
            try stage.place(bubble, surface: air, at: point, scale: [scale, height, scale])
        }
    }
    return sections[join]
}
