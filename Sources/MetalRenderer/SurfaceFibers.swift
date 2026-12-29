import Foundation
import simd

extension Mesh {
    /// Distributes tapered, curved fibers in proportion to triangle area. Roots
    /// follow the interpolated normals. Use a double-sided material for the result.
    public func fibers(count: Int, length: Float, rootWidth: Float, seed: UInt32 = 1) throws -> Mesh {
        try validateIndices()
        guard (1...1_000_000).contains(count), length.isFinite, length > 0,
            rootWidth.isFinite, rootWidth > 0, rootWidth < length
        else { throw RenderError.invalidMesh }
        var areas = [Double]()
        areas.reserveCapacity(indices.count / 3)
        var total = 0.0
        for i in stride(from: 0, to: indices.count, by: 3) {
            let p = vertices[Int(indices[i])].position
            let x = vertices[Int(indices[i + 1])].position - p
            let y = vertices[Int(indices[i + 2])].position - p
            total += Double(simd_length(cross(x, y)))
            areas.append(total)
        }
        guard total > 0, total.isFinite else { throw RenderError.invalidMesh }
        var rng = seed
        func random() -> Float {
            rng = rng &* 1_664_525 &+ 1_013_904_223
            return Float(rng >> 8) * (1 / 16_777_216)
        }
        var coat = Mesh()
        coat.vertices.reserveCapacity(count * 5)
        coat.indices.reserveCapacity(count * 9)
        for _ in 0..<count {
            let point = Double(random()) * total
            var lower = 0, upper = areas.count
            while lower < upper {
                let middle = (upper + lower) / 2
                if areas[middle] <= point { lower = middle + 1 } else { upper = middle }
            }
            let offset = 3 * lower
            let a = vertices[Int(indices[offset])]
            let b = vertices[Int(indices[offset + 1])]
            let c = vertices[Int(indices[offset + 2])]
            let x = sqrt(random()), y = random()
            let weights = V3(1 - x, x * (1 - y), x * y)
            func interpolate(_ a: V3, _ b: V3, _ c: V3) -> V3 {
                a * weights.x + b * weights.y + c * weights.z
            }
            let p = interpolate(a.position, b.position, c.position)
            let n = unit(interpolate(a.normal, b.normal, c.normal))
            let tangent = unit(cross(n, abs(n.y) > 0.91 ? [1, 0, 0] : [0, 1, 0]))
            let angle = random() * 2 * Float.pi
            let side = tangent * cos(angle) + cross(n, tangent) * sin(angle)
            let bend = cross(side, n) * (0.25 + random() * 0.61)
            let size = length * (0.62 + 0.56 * random())
            let delta = side * (rootWidth * 0.5)
            let mid = p + (0.53 * n + 0.23 * bend) * size
            let tip = p + (0.86 * n + bend) * size
            let i = UInt32(coat.vertices.count)
            let normal = unit(n - bend)
            coat.vertices += [
                Vertex(p - delta, normal: normal, uv: [0, 0]), Vertex(p + delta, normal: normal, uv: [1, 0]),
                Vertex(mid - delta * 0.53, normal: normal, uv: [0, 0.55]),
                Vertex(mid + delta * 0.53, normal: normal, uv: [1, 0.55]),
                Vertex(tip, normal: n, uv: [0.5, 1]),
            ]
            coat.indices += [i, i + 1, i + 2, i + 2, i + 1, i + 3, i + 2, i + 3, i + 4]
        }
        return coat
    }
}
