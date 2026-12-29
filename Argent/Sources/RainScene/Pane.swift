import Argent
import Foundation
import simd

private struct Patch {
    var vertices = [Corner]()
    var indices = [UInt32]()
    mutating func append(_ v: Point, _ n: Point) -> UInt32 {
        let i = UInt32(vertices.count)
        vertices.append(Corner(v, n))
        return i
    }

    mutating func face(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        let p = vertices[Int(a)].point
        let area = cross(vertices[Int(b)].point - p, vertices[Int(c)].point - p)
        if length_squared(area) > 1e-18 { indices += [a, b, c] }
    }

    /// The cap is a height field above the pane. Its volume equals the sum
    /// of the projected area times mean height on each triangle. Adjust its
    /// thickness while leaving the shared contact contour exactly fixed.
    mutating func conserve(volume: Double, vertex: Int, index: Int, plane: Float) -> Double {
        func measure() -> Double {
            var sum = 0.0
            for k in stride(from: index, to: indices.count, by: 3) {
                let p = vertices[Int(indices[k])].point
                let q = vertices[Int(indices[k + 1])].point
                let r = vertices[Int(indices[k + 2])].point
                let twice = cross(q - p, r - p).z
                let heights = (plane - p.z) + (plane - q.z) + (plane - r.z)
                sum -= Double(twice) * Double(heights) / 6
            }
            return sum
        }
        let factor = Float(volume / measure())
        for k in vertex..<vertices.count {
            let p = vertices[k].point
            let normal = vertices[k].normal
            vertices[k].point.z = plane + (p.z - plane) * factor
            vertices[k].normal = normalize([normal.x * factor, normal.y * factor, normal.z])
        }
        return measure()
    }

    mutating func square(_ lo: Point, _ hi: Point, facing: Float) {
        let n = Point(0, 0, facing)
        let a = append(lo, n), b = append([hi.x, lo.y, lo.z], n)
        let c = append(hi, n), d = append([lo.x, hi.y, lo.z], n)
        if facing > 0 { face(a, b, c); face(a, c, d) } else { face(a, c, b); face(a, d, c) }
    }
}

private struct Column {
    var surface: XY
    var tangent: XY
    var outside: XY
    var edge: Int = -1
}

func cross2(_ a: XY, _ b: XY) -> Double { a.x * b.y - a.y * b.x }

/// Lock the vertices around a contact line over time. A neighbour moving
/// changes only the *flat* triangles outside a stationary drop.
private func fixedSectors(_ d: Bead, polygon: [XY], count: Int) -> [Column] {
    var output = [Column]()
    output.reserveCapacity(count)
    for j in 0..<count {
        let v = d.footprint(Double(j) * 2 * Double.pi / Double(count))
        var t = Double.infinity, edge = 0
        for i in polygon.indices {
            let p = polygon[i], q = polygon[(i + 1) % polygon.count]
            let den = cross2(v.p, q - p)
            if den <= 1e-11 { continue }
            let limit = cross2(p, q) / den
            if limit < t { t = limit; edge = i }
        }
        output.append(Column(surface: v.p, tangent: v.tangent, outside: v.p * t, edge: edge))
    }
    return output
}

private func sectors(_ d: Bead, polygon: [XY], count: Int) -> [Column] {
    var output = [Column]()
    output.reserveCapacity(count + polygon.count)
    // Direction is resolved from each 2D ray, not assumed to be equal to
    // the contour parameter after shearing. Every cell corner gets a sector.
    let increment = Double.pi * 2 / Double(count)
    func angle(_ p: XY) -> Double {
        let direction = atan2(p.y, p.x)
        var a = direction
        for _ in 0..<5 {
            let f = d.footprint(a)
            let turn = atan2(cross2(f.p, p), dot(f.p, p))
            a += turn * length_squared(f.p) / cross2(f.p, f.tangent)
        }
        return a
    }
    var a = angle(polygon[0])
    for j in polygon.indices {
        let current = polygon[j]
        let next = polygon[(j + 1) % polygon.count]
        guard length_squared(next - current) > 1e-16 else { continue }
        var end = angle(next)
        if end < a - 1e-8 { end += Double.pi * 2 }
        let segments = max(1, Int(ceil((end - a) / increment)))
        for k in 0..<segments {
            let t = a + (end - a) * Double(k) / Double(segments)
            let f = d.footprint(t)
            let boundary = k == 0 ? current : f.p * (cross2(current, next) / cross2(f.p, next - current))
            output.append(Column(surface: f.p, tangent: f.tangent, outside: boundary))
        }
        a = end
    }
    return output
}

/// Construct three interfaces with common perimeter vertices and no hidden
/// parallel pane inside the footprint of a drop.
@discardableResult
func glaze(_ field: RainField, scene: inout Stage, lite: Bool, disperse: Bool) -> Double {
    var movingVolume: Double = 0
    let water = scene.register(
        Substance(.glass, [0.996, 0.999, 0.9998], refractiveIndex: 1.333, abbeNumber: disperse ? 55 : nil))
    var substrate = Substance(
        .glass, [0.966, 0.984, 0.978], refractiveIndex: 1.518, abbeNumber: disperse ? 61 : nil)
    let dry = scene.register(substrate)
    substrate.exterior = water
    let wet = scene.register(substrate)
    var clear = Patch(), bond = Patch(), beads = Patch()
    let back: Float = -3.8
    clear.square([-2300, -1800, 0], [2300, 1800, 0], facing: 1)
    if field.drops.isEmpty {
        clear.square([-2300, -1800, back], [2300, 1800, back], facing: -1)
        scene.append(clear.vertices, indices: clear.indices, surface: dry)
        return 0
    }
    let x = Float(RainField.edge.x), y = Float(RainField.edge.y)
    clear.square([-2300, -1800, back], [-x, 1800, back], facing: -1)
    clear.square([x, -1800, back], [2300, 1800, back], facing: -1)
    clear.square([-x, -1800, back], [x, -y, back], facing: -1)
    clear.square([-x, y, back], [x, 1800, back], facing: -1)
    let profiles = (0..<36).map { Meniscus(degrees: 36 + Double($0)) }
    let flat = Point(0, 0, -1)
    for (id, d) in field.drops.enumerated() {
        let dynamic = d.volume != nil
        let subdivisions =
            dynamic ? (d.radius > 0.9 ? 68 : 22) : (lite ? 7 + Int(9 * d.radius) : 10 + Int(19 * d.radius))
        let bands = dynamic ? (d.radius > 0.9 ? 18 : 6) : (lite ? 2 + Int(3 * d.radius) : 3 + Int(6 * d.radius))
        let polygon = field.polygon(for: id)
        let ring =
            field.moving
            ? fixedSectors(d, polygon: polygon, count: subdivisions + 4)
            : sectors(d, polygon: polygon, count: subdivisions)
        let firstFace = beads.indices.count
        let profile = profiles[d.contact]
        let base = d.center
        let scale = d.radius
        let bo = d.bond
        func vertex(_ offset: XY, _ height: Double = 0) -> Point {
            Point(Float(base.x + offset.x), Float(base.y + offset.y), back - Float(height * scale))
        }
        let tip = beads.append(
            vertex(.zero, profile.cap(0).height), normalize([0, Float(-bo * profile.correction(0).slope), -1]))
        let anchor = bond.append(vertex(.zero), flat)
        var prior = [UInt32]()
        for row in 1...bands {
            let q = Double(row) / Double(bands)
            var rim = [UInt32]()
            rim.reserveCapacity(ring.count)
            for v in ring {
                let height = profile.surface(q, vertical: v.surface.y, bond: bo)
                let along = SIMD3(v.surface.x, v.surface.y, -height.radial)
                let around = SIMD3(v.tangent.x, v.tangent.y, -height.transverse * v.tangent.y)
                let n = Point(-normalize(cross(along, around)))
                let p = vertex(v.surface * (q * scale), height.height)
                rim.append(beads.append(p, n))
            }
            for j in ring.indices {
                let k = (j + 1) % ring.count
                if row == 1 {
                    beads.face(tip, rim[k], rim[j])
                } else {
                    beads.face(prior[j], rim[k], rim[j])
                    beads.face(prior[j], prior[k], rim[k])
                }
            }
            prior = rim
        }
        if let volume = d.volume {
            movingVolume += beads.conserve(volume: volume, vertex: Int(tip), index: firstFace, plane: back)
        }
        var outer = [UInt32](), inner = [UInt32](), contact = [UInt32]()
        for (k, v) in ring.enumerated() {
            let p = beads.vertices[Int(prior[k])].point
            outer.append(clear.append(vertex(v.outside), flat))
            inner.append(clear.append(p, flat))
            contact.append(bond.append(p, flat))
        }
        for j in ring.indices {
            let k = (j + 1) % ring.count
            var edge = ring[j].edge
            var last = outer[j]
            while edge != ring[k].edge {
                edge = (edge + 1) % polygon.count
                let corner = clear.append(vertex(polygon[edge]), flat)
                clear.face(inner[j], corner, last)
                last = corner
            }
            clear.face(inner[j], outer[k], last)
            clear.face(inner[j], inner[k], outer[k])
            bond.face(anchor, contact[k], contact[j])
        }
    }
    let n = clear.vertices.count + bond.vertices.count + beads.vertices.count
    let t = clear.indices.count + bond.indices.count + beads.indices.count
    scene.reserve(vertices: n, triangles: t / 3)
    scene.append(clear.vertices, indices: clear.indices, surface: dry)
    scene.append(bond.vertices, indices: bond.indices, surface: wet)
    scene.append(beads.vertices, indices: beads.indices, surface: water)
    return movingVolume
}
