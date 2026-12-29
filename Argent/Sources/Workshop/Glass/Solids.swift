import Argent
import Foundation
import simd

/// Ordered circular or polygonal cross sections. At the outside wall, both
/// height and angle increase. Inside a hollow vessel the contour descends.
func solid(
    _ rings: [[Point]], first row0: Int = 0, through row1: Int? = nil, open: Bool = false, hole: Bool = false
) throws -> Mesh {
    let count = rings[0].count
    let last = rings.count - 1
    var vertices = [Corner]()
    var indices = [UInt32]()
    vertices.reserveCapacity(rings.count * count + 2)
    indices.reserveCapacity(rings.count * count * 6)
    let stop = row1 ?? last
    for row in row0...stop {
        let ring = rings[row]
        for (col, p) in ring.enumerated() {
            let next = (col + 1) % count
            let along = normalize(ring[next] - p) + normalize(p - ring[(col + count - 1) % count])
            var before = normalize(Point(p.x, 0, p.z))
            var after = -before
            if row > 0 { before = normalize(p - rings[row - 1][col]) }
            if row < last { after = normalize(rings[row + 1][col] - p) }
            var normal = normalize(cross(before + after, along))
            if row == 0 { normal = open ? normalize(cross(after, along)) : [0, -1, 0] }
            if row == last { normal = hole ? normalize(cross(before, along)) : [0, 1, 0] }
            vertices.append(Corner(p, normal, [Float(col), Float(row)]))
            if row > row0 {
                let a = UInt32((row - row0 - 1) * count + col)
                let b = UInt32((row - row0 - 1) * count + next)
                let stride = UInt32(count)
                indices += [a, a + stride, b + stride, a, b + stride, b]
            }
        }
    }
    if row0 == 0 && !open {
        let base = UInt32(vertices.count)
        vertices.append(Corner([0, rings[0][0].y, 0], [0, -1, 0]))
        for i in 0..<count {
            indices += [base, UInt32(i), UInt32((i + 1) % count)]
        }
    }
    if stop == last && !hole {
        let head = UInt32(count * (last - row0))
        let end = UInt32(vertices.count)
        vertices.append(Corner([0, rings[last][0].y, 0], [0, 1, 0]))
        for i in 0..<count {
            indices += [end, head + UInt32((i + 1) % count), head + UInt32(i)]
        }
    }
    return try Mesh(vertices: vertices, indices: indices)
}

func trianglePrism(width: Float, height: Float) throws -> Mesh {
    let r = width / (2 * sqrt(Float(3)))
    let corner: Float = 0.6, bevel: Float = 0.31
    // Tangent arcs at the corners, straight optical faces in between.
    func outline(_ offset: Float, _ y: Float) -> [Point] {
        var ring = [Point]()
        for index in 0..<3 {
            let angle = -Float.pi / 2 + Float(index) * (2 * Float.pi / 3)
            let center = Pair(cos(angle), sin(angle)) * (2 * (r - corner))
            for j in 0...18 {
                let phi = angle + Float(j - 9) * Float.pi / 27
                let p = center + (corner - offset) * Pair(cos(phi), sin(phi))
                let tangent = Pair(-sin(phi), cos(phi)) * 0.09
                if j == 0 { ring.append([p.x - tangent.x, y, p.y - tangent.y]) }
                ring.append([p.x, y, p.y])
                if j == 18 { ring.append([p.x + tangent.x, y, p.y + tangent.y]) }
            }
        }
        return ring
    }
    var rings = [outline(0.54, 0)]
    for i in 0...8 {
        let theta = Float(i) * Float.pi / 16
        rings.append(outline(bevel * (1 - sin(theta)), bevel * (1 - cos(theta))))
    }
    for i in 0...8 {
        let theta = Float(i) * Float.pi / 16
        rings.append(outline(bevel * (1 - cos(theta)), height - bevel * (1 - sin(theta))))
    }
    rings.append(outline(0.54, height))
    return try solid(rings)
}

func tumbler(
    in stage: inout Stage, glass: SurfaceID, wet: SurfaceID?, liquid: SurfaceID?, iced: Bool, spectral: Bool,
    lite: Bool
) throws {
    var rings = [[Point]]()
    let count = lite ? 320 : 768
    func ring(_ radius: Float, _ y: Float, flutes: Float = 0) {
        var points = [Point]()
        for i in 0..<count {
            let theta = Float(i) * 2 * Float.pi / Float(count)
            let turn = theta * 32 + 0.015 * sin(7 * theta) + y * 0.003
            let ripple = 0.54 * cos(turn) + 0.085 * cos(2 * turn) - 0.14
            let drift = 0.026 * sin(theta * 7 + y * 0.051) + 0.031 * cos(theta * 4 - y * 0.092)
            let r = radius + flutes * ripple + min(1, radius / 25) * drift
            points.append([r * cos(theta), y, r * sin(theta)])
        }
        rings.append(points)
    }
    // A recessed, substantially thicker base and a short ground contact foot.
    ring(8, 1.9); ring(17, 1.9); ring(23, 1.85); ring(26, 1.63); ring(28, 1.16); ring(28.92, 0.36)
    ring(29.35, 0.075); ring(29.72, 0.025); ring(30.43, 0.025); ring(30.98, 0.055)
    ring(31.76, 0.28); ring(32.31, 0.76); ring(32.65, 1.36); ring(32.77, 2.01); ring(32.84, 3)
    for i in 0...88 {
        let y = Float(i) + 4
        let t = min(1, (y - 4) / 6)
        let gate = min(1, max(0, (91 - y) / 12))
        let fade = t * t * (3 - 2 * t) * gate * gate * (3 - 2 * gate)
        ring(32.84 + (y - 3) * 0.086, y, flutes: fade * 0.285)
    }
    ring(40.68, 94.5)
    for j in 0...32 {
        let a = Float(j) * Float.pi / 32
        ring(39.58 + 1.2 * cos(a), 96 + 1.2 * sin(a))
    }
    ring(38.29, 94.5)
    var join = 0
    for j in 0...38 {
        let y = 93 - Float(j) * 2
        ring(38.18 - (93 - y) * 0.088, y)
        if y == 65 { join = rings.count - 1 }
    }
    ring(31.32, 15.1); ring(31.12, 13.88); ring(30.8, 13.06); ring(30.35, 12.29)
    ring(29.6, 11.65); ring(28.42, 11.19); ring(27.37, 11.07); ring(23, 11.02)
    ring(16, 10.986); ring(8, 10.92)
    if let wet, let liquid {
        try stage.place(solid(rings, through: join), surface: glass)
        try stage.place(solid(rings, first: join), surface: wet)
        // Share the exact same ring where liquid, glass and air meet.
        let contact = rings[join]
        rings = [contact]
        let radius: Float = 38.18 - 28 * 0.088
        for i in 1...20 {
            let t = Float(i) / 20
            let distance = 3.15 * t * t
            let h = 63.68 + 1.32 * exp(-1.99 * pow(distance, 0.69))
            ring(radius - distance, h)
        }
        ring(31, 63.68)
        try bubbleFilm(in: &stage, liquid: liquid, lite: lite)
        if iced {
            let edge = try freeze(in: &stage, liquid: liquid, count: count, spectral: spectral, lite: lite)
            let surface = rings.last!
            for f: Float in [0.44, 0.78, 0.87, 0.92, 0.96, 0.98, 0.992, 0.999, 1] {
                rings.append(
                    zip(surface, edge).map { p, q in
                        if f == 1 { return q }
                        var v = p + f * (q - p)
                        let distance = length(Pair(q.x - v.x, q.z - v.z))
                        v.y = 63.67 + 0.45 * exp(-2.69 * distance)
                        return v
                    })
            }
        } else {
            ring(28, 63.669); ring(22, 63.666); ring(17, 63.664); ring(9, 63.664)
        }
        try stage.place(solid(rings, open: true, hole: iced), surface: liquid)
    } else {
        try stage.place(solid(rings), surface: glass)
    }
}
