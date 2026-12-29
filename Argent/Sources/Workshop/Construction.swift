import Argent
import Foundation
import simd

typealias V = Point
typealias UV = Pair
typealias ID = SurfaceID
let π = Float.pi
func rad(_ d: Float) -> Float { d * (π / 180) }
func polar(_ t: Float) -> Pair { [cos(t), sin(t)] }
func direction(_ t: Float) -> V { [cos(t), sin(t), 0] }

/// Machining coordinates. The positive local Z axis points out of a dial or plate.
struct Frame {
    var o, x, y, z: V

    init(_ center: V = .zero, x: V = [1, 0, 0], y: V = [0, 1, 0], z: V = [0, 0, 1]) {
        o = center; self.x = x; self.y = y; self.z = z
    }
    static func top(_ p: V) -> Self { Self(p, x: [1, 0, 0], y: [0, 0, -1], z: [0, 1, 0]) }
    static func right(_ p: V) -> Self { Self(p, x: [0, 0, -1], y: [0, 1, 0], z: [1, 0, 0]) }
    static func left(_ p: V) -> Self { Self(p, x: [0, 0, 1], y: [0, 1, 0], z: [-1, 0, 0]) }
    static func back(_ p: V) -> Self { Self(p, x: [-1, 0, 0], y: [0, 1, 0], z: [0, 0, -1]) }
    func vector(_ v: V) -> V { (v.x * x + v.y * y) + v.z * z }
    func point(_ v: V) -> V { o + vector(v) }
    func local(_ c: Frame) -> Frame { Frame(point(c.o), x: vector(c.x), y: vector(c.y), z: vector(c.z)) }
    func at(_ dx: Float = 0, _ dy: Float = 0, _ dz: Float = 0) -> Frame {
        var a = self; a.o = point([dx, dy, dz]); return a
    }
    func lift(_ d: Float) -> Frame { at(0, 0, d) }
    func spin(_ degrees: Float) -> Frame {
        let t = rad(degrees)
        return Frame(o, x: cos(t) * x + sin(t) * y, y: cos(t) * y - sin(t) * x, z: z)
    }
    func turn(_ degrees: Float, around axis: V) -> Frame {
        let q = simd_quatf(angle: rad(degrees), axis: normalize(vector(axis)))
        return Frame(o, x: q.act(x), y: q.act(y), z: q.act(z))
    }
    func tilted(_ degrees: Float) -> Frame { turn(degrees, around: [1, 0, 0]) }
    func yawed(_ degrees: Float) -> Frame { turn(degrees, around: [0, 1, 0]) }
    func circle(radius r: Float, angle: Float, height: Float) -> Frame {
        let a = spin(angle).at(r, 0, height)
        return Frame(a.o, x: -a.y, y: a.x, z: a.z)
    }
    func barrel(radius r: Float, angle: Float, height: Float) -> Frame {
        let a = spin(angle).at(r, 0, height)
        return Frame(a.o, x: a.y, y: a.z, z: a.x)
    }
}

struct Dice {
    var n: UInt64
    init(_ seed: UInt64) { n = seed == 0 ? 1 : seed }
    mutating func value(_ lo: Float = 0, _ hi: Float = 1) -> Float {
        n ^= n << 13
        n ^= n >> 7
        n ^= n << 17
        return lo + (hi - lo) * Float(n >> 40) / 16777216
    }
}

struct Patch {
    var points = [Corner]()
    var triangles = [UInt32]()
    var index: Int { points.count }
    mutating func face(_ a: Int, _ b: Int, _ c: Int) {
        let ab = points[b].point - points[a].point
        let ac = points[c].point - points[a].point
        guard length_squared(cross(ab, ac)) > 1e-17 else { return }
        triangles += [UInt32(a), UInt32(b), UInt32(c)]
    }
    mutating func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        face(a, b, c); face(a, c, d)
    }
    mutating func sample(_ basis: Frame, _ p: V, _ n: V, _ uv: UV, _ e: Float = 0) {
        points.append(Corner(basis.point(p), basis.vector(n), uv, edge: e))
    }
    mutating func add(to stage: inout Stage, as surface: ID) {
        guard !triangles.isEmpty else { return }
        stage.append(points, indices: triangles, surface: surface)
    }
}

final class Fabricator {
    var stage = Stage()
    let lite: Bool
    let origin: Frame
    init(lite: Bool = false, origin: Frame = Frame()) {
        self.lite = lite
        self.origin = origin
        stage.reserve(vertices: 100_000, triangles: 145_000)
    }
    func material(
        _ kind: Finish, _ color: Color, _ roughness: Float = 0.52, _ metal: Float = 0,
        a: Float = 0, wear: Float = 0, relief: Float = 1, scale: Float = 1, spec: Float = 0.04
    ) -> ID {
        stage.register(
            Substance(
                kind, color, roughness: roughness, metal: metal, anisotropy: a, relief: relief,
                patina: wear, scale: scale, specular: spec))
    }
    func glass(_ tint: Color = [0.988, 0.994, 0.996], ior: Float = 1.53, coating: Float = 0) -> ID {
        stage.register(Substance(.glass, tint, roughness: 0, refractiveIndex: ior, coatingNM: coating))
    }

    func plane(_ frame: Frame, _ w: Float, _ h: Float, _ s: ID) {
        // Keep small triangles under the subject for contact shadows. Enlarge
        // the outer rings progressively instead of pushing a whole table surface.
        func coordinates(_ length: Float) -> [Float] {
            var edges = [Float]()
            var distance: Float = 48
            while distance < length * 0.48 {
                edges.append(distance)
                distance *= 2
            }
            edges.append(length / 2)
            return edges.reversed().map { -$0 } + edges
        }
        let u = coordinates(w), v = coordinates(h)
        var m = Patch()
        for (j, y) in v.enumerated() {
            for (i, x) in u.enumerated() {
                m.sample(frame, V(x, y, 0), [0, 0, 1], [x, y])
                if i > 0 && j > 0 {
                    let k = m.index - 1
                    m.quad(k - u.count - 1, k - u.count, k, k - 1)
                }
            }
        }
        m.add(to: &stage, as: s)
    }

    /// Rounded XY outline plus rolled front and rear edges. Charts on
    /// the sidewall follow perimeter distance; the caps use planar mapping.
    func plate(
        _ frame: Frame, _ width: Float, _ height: Float, _ thickness: Float,
        _ radius: Float, _ bevel: Float, _ s: ID, steps: Int = 0
    ) {
        precondition(min(width, min(height, thickness)) > 0)
        let half = UV(width, height) * 0.5
        let r = max(0.003, min(radius, half.min() * 0.999))
        let b = min(max(0, bevel), min(thickness * 0.49, r * 0.97))
        let count = steps > 0 ? steps : max(2, min(lite ? 9 : 20, Int(2 + r * 1.7)))
        let turns = (lite ? 2 : 4)
        let top = thickness * 0.5
        var contour = [(UV, UV, Float)]()
        var arc: Float = 0
        let quadrants: [UV] = [[1, 1], [-1, 1], [-1, -1], [1, -1]]
        let cardinal: [UV] = [[1, 0], [0, 1], [-1, 0], [0, -1]]
        for i in 0..<4 {
            let angle = Float(i) * π * 0.5
            let center = quadrants[i] * (half - r)
            for k in 0...count {
                let normal: UV
                if k == 0 {
                    normal = cardinal[i]
                } else if k == count {
                    normal = cardinal[(i + 1) % 4]
                } else {
                    normal = polar(angle + Float(k) * π * 0.5 / Float(count))
                }
                let p = center + r * normal
                if let last = contour.last { arc += distance(last.0, p) }
                contour.append((p, normal, arc))
            }
        }
        let edgeCount = contour.count
        let first = contour[0]
        arc += distance(first.0, contour.last!.0)
        contour.append((first.0, first.1, arc))
        var m = Patch()
        // Separate the four rounded corners from the broad center. A
        // triangle fan covering the entire face creates long, overlapping
        // AABBs that slow traversal when a plate is close to the lens.
        for sign: Float in [-1, 1] {
            let hub = m.index
            for q in quadrants {
                let xy = q * (half - r)
                m.sample(frame, V(xy, top * sign), [0, 0, sign], xy)
            }
            func quad(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
                if sign > 0 { m.quad(a, b, c, d) } else { m.quad(a, d, c, b) }
            }
            quad(hub, hub + 1, hub + 2, hub + 3)
            let start = m.index
            for (point, n, _) in contour.dropLast() {
                let xy = point - n * b
                m.sample(frame, V(xy, top * sign), [0, 0, sign], xy)
            }
            for i in 0..<4 {
                let here = start + i * (count + 1)
                let next = (i + 1) % 4
                for k in 0..<count {
                    if sign > 0 {
                        m.face(hub + i, here + k, here + k + 1)
                    } else {
                        m.face(hub + i, here + k + 1, here + k)
                    }
                }
                quad(hub + i, here + count, start + next * (count + 1), hub + next)
            }
        }
        var strips = [(Float, Float, Float, Float)]()
        for sign: Float in [-1, 1] {
            for k in 0...(b > 0 ? turns : 0) {
                let index = sign > 0 ? k : turns - k
                let a: Float = b > 0 ? Float(index) * π * 0.5 / Float(turns) : 0
                strips.append((b * (1 - cos(a)), sign * (top - b + b * sin(a)), cos(a), sign * sin(a)))
            }
        }
        for (i, item) in strips.enumerated() {
            let start = m.index
            let (cut, z, rho, up) = item
            for (point, n, distance) in contour {
                let wear = min(1, 2 * abs(up) * rho)
                m.sample(frame, V(point - n * cut, z), V(n * rho, up), [distance, z], wear)
            }
            if i > 0 {
                for j in 0..<edgeCount {
                    let a = start + j, b = a - contour.count
                    m.quad(b, b + 1, a + 1, a)
                }
            }
        }
        m.add(to: &stage, as: s)
    }

    /// Rotates a radius-height profile about local +Z. Positive traversal
    /// runs along the underside, up the outside wall, then toward the axis.
    func lathe(
        _ frame: Frame, _ profile: [UV], _ s: ID, facets: Int = 0, smooth: Bool = false, planarChart: Bool = false
    ) {
        let radius = profile.map(\.x).max() ?? 1
        let n = facets > 0 ? facets : max(24, min(lite ? 110 : 256, Int(22 + radius * 8)))
        let curve = (0..<(profile.count - 1)).map { i -> UV in
            let dp = normalize(profile[i + 1] - profile[i])
            return [dp.y, -dp.x]
        }
        let directions = (0...n).map { direction($0 == n ? 0 : Float($0) * 2 * π / Float(n)) }
        var m = Patch()
        var running: Float = 0
        for i in curve.indices {
            let a = profile[i], b = profile[i + 1]
            let start = m.index
            var ns = curve[i], ne = curve[i]
            if i > 0 && dot(ns, curve[i - 1]) > (smooth ? 0 : 0.53) { ns = normalize(ns + curve[i - 1]) }
            if i + 1 < curve.count && dot(ne, curve[i + 1]) > (smooth ? 0 : 0.53) {
                ne = normalize(ne + curve[i + 1])
            }
            if a.x == 0 { ns = [0, ns.y < 0 ? -1 : 1] }
            if b.x == 0 { ne = [0, ne.y < 0 ? -1 : 1] }
            let planar = planarChart || abs(curve[i].y) > 0.92
            let next = running + distance(a, b)
            for j in 0...n {
                let r = directions[j]
                let arc = Float(j) * 2 * π / Float(n) * radius
                for q in 0..<2 {
                    let v = q == 0 ? a : b, normal = q == 0 ? ns : ne
                    let p = r * v.x + V(0, 0, v.y)
                    let uv: UV = planar ? UV(p.x, p.y) : UV(arc, q == 0 ? running : next)
                    m.sample(frame, p, r * normal.x + V(0, 0, normal.y), uv, abs(curve[i].x * curve[i].y) * 2)
                }
            }
            for j in 0..<n {
                let k = start + j * 2
                m.quad(k, k + 2, k + 3, k + 1)
            }
            running = next
        }
        m.add(to: &stage, as: s)
    }

    func ring(_ f: Frame, _ outer: Float, _ bore: Float, _ h: Float, _ s: ID, bevel: Float = 0.08, facets: Int = 0)
    {
        precondition(outer > bore && bore >= 0 && h > 0)
        let r = min(bevel, min((outer - bore) * 0.42, h * 0.36))
        var points = [UV(bore, 0)]
        if r > 0 {
            points += [[outer - r, 0], [outer, r], [outer, h - r], [outer - r, h], [bore, h]]
        } else {
            points += [[outer, 0], [outer, h], [bore, h]]
        }
        if bore > 0 { points.append([bore, 0]) }
        lathe(f, points, s, facets: facets)
    }

    func disc(_ f: Frame, _ r: Float, _ h: Float, _ s: ID, bevel: Float = 0.08, facets: Int = 0) {
        ring(f, r, 0, h, s, bevel: bevel, facets: facets)
    }

    func ball(_ f: Frame, _ radius: Float, _ s: ID, facets: Int = 48) {
        let n = facets / 2
        var profile = [UV]()
        for i in 0...n {
            let theta = π * Float(i) / Float(n)
            profile.append([i == 0 || i == n ? 0 : sin(theta) * radius, -cos(theta) * radius])
        }
        lathe(f, profile, s, facets: facets, smooth: true)
    }

    func torus(_ f: Frame, _ radius: Float, _ tube: Float, _ s: ID, facets: Int = 0) {
        var p = [UV]()
        let steps = lite ? 8 : 16
        for i in 0...steps { p.append(UV(radius, 0) + tube * polar(2 * π * Float(i) / Float(steps))) }
        lathe(f, p, s, facets: facets, smooth: true)
    }

    func rod(from p: V, to q: V, radius: Float, material: ID, facets: Int = 16) {
        let z = normalize(q - p)
        let x = normalize(cross(abs(z.y) > 0.98 ? V(1, 0, 0) : V(0, 1, 0), z))
        disc(Frame(p, x: x, y: cross(z, x), z: z), radius, distance(p, q), material, bevel: 0, facets: facets)
    }
}
