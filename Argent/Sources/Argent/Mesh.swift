import Foundation
import simd

/// A checked, reusable group of counterclockwise triangles in local millimeters.
/// Normals may be smooth. Chart units are millimeters for the built-in finishes.
public struct Mesh: Sendable {
    public let vertices: [Corner]
    public let indices: [UInt32]
    public var triangleCount: Int { indices.count / 3 }

    public init(vertices: [Corner], indices: [UInt32]) throws {
        guard vertices.count <= Int(UInt32.max), !indices.isEmpty,
            indices.count.isMultiple(of: 3), indices.allSatisfy({ Int($0) < vertices.count })
        else {
            throw ArgentError.invalid("メッシュの頂点番号")
        }
        for v in vertices {
            let l = length_squared(v.normal)
            guard length_squared(v.point).isFinite, l.isFinite, l > 1e-12,
                length_squared(v.chart).isFinite, v.edge.isFinite
            else {
                throw ArgentError.invalid("メッシュの位置、法線、座標または摩耗量")
            }
        }
        for k in stride(from: 0, to: indices.count, by: 3) {
            let p = vertices[Int(indices[k])].point
            let q = vertices[Int(indices[k + 1])].point
            let r = vertices[Int(indices[k + 2])].point
            let area = length_squared(cross(q - p, r - p))
            guard area.isFinite, area > 1e-19 else { throw ArgentError.invalid("メッシュの三角形 \(k/3)") }
        }
        self.vertices = vertices
        self.indices = indices
    }

    /// A centered XZ rectangle with its normal along +Y.
    public static func plane(width: Float, depth: Float) throws -> Mesh {
        guard width > 0, depth > 0 else { throw ArgentError.invalid("平面の幅または奥行き") }
        let x = width * 0.5, z = depth * 0.5
        let n: Point = [0, 1, 0]
        let points = [
            Corner([-x, 0, z], n, [-x, -z]), Corner([x, 0, z], n, [x, -z]),
            Corner([x, 0, -z], n, [x, z]), Corner([-x, 0, -z], n, [-x, z]),
        ]
        return try Mesh(vertices: points, indices: [0, 1, 2, 0, 2, 3])
    }

    /// A UV sphere with an explicit longitude seam and no collapsed faces at the poles.
    public static func sphere(radius: Float, segments: Int = 96) throws -> Mesh {
        guard radius.isFinite, radius > 0, (4...1024).contains(segments) else {
            throw ArgentError.invalid("球の半径または分割数")
        }
        let bands = max(2, segments / 2)
        var points = [Corner](), triangles = [UInt32]()
        points.reserveCapacity((segments + 1) * (bands + 1))
        triangles.reserveCapacity(6 * segments * (bands - 1))
        for j in 0...bands {
            let b = (Float(j) / Float(bands) - 0.5) * Float.pi
            for i in 0...segments {
                let longitude = 2 * Float.pi * Float(i) / Float(segments)
                let a = i == segments ? 0 : longitude
                let normal: Point
                if j == 0 {
                    normal = [0, -1, 0]
                } else if j == bands {
                    normal = [0, 1, 0]
                } else {
                    normal = [cos(b) * cos(a), sin(b), -cos(b) * sin(a)]
                }
                let index = UInt32(points.count)
                points.append(Corner(normal * radius, normal, [longitude * radius, b * radius]))
                if i == segments || j == bands { continue }
                let above = index + UInt32(segments + 1)
                if j > 0 { triangles += [index, index + 1, above + 1] }
                if j < bands - 1 { triangles += [index, above + 1, above] }
            }
        }
        return try Mesh(vertices: points, indices: triangles)
    }

    /// A centered box. The bevel is a true radius on the edges and corners,
    /// leaving the six axial planes flat. Each face carries its own chart.
    public static func box(size: Point, bevel: Float = 0, steps: Int = 5) throws -> Mesh {
        let half = size * 0.5
        guard length_squared(size).isFinite, half.min() > 0, bevel >= 0, bevel < half.min(),
            (1...80).contains(steps)
        else {
            throw ArgentError.invalid("箱の大きさ、面取りまたは分割数")
        }
        func axis(_ extent: Float) -> [Float] {
            if bevel == 0 { return [-extent, extent] }
            let values = (0...steps).map { i -> Float in
                if i == steps { return extent }
                return extent - bevel + bevel * tan(0.25 * Float.pi * Float(i) / Float(steps))
            }
            return values.reversed().map { -$0 } + values
        }
        let x: Point = [1, 0, 0], y: Point = [0, 1, 0], z: Point = [0, 0, 1]
        let core = half - bevel
        let faces: [(Point, Point)] = [(x, y), (-x, y), (-z, y), (z, y), (x, -z), (x, z)]
        var points = [Corner](), triangles = [UInt32]()
        for (u, v) in faces {
            let n = cross(u, v)
            let xs = axis(abs(dot(half, u))), ys = axis(abs(dot(half, v)))
            let middle = n * abs(dot(half, n))
            for (j, t) in ys.enumerated() {
                for (i, s) in xs.enumerated() {
                    let flat = middle + u * s + v * t
                    let nearest = simd_clamp(flat, -core, core)
                    let normal = bevel == 0 ? n : normalize(flat - nearest)
                    let p = nearest + normal * bevel
                    let corner: Float = 1 - pow(abs(dot(n, normal)), 4)
                    let k = UInt32(points.count)
                    points.append(Corner(p, normal, [s, t], edge: corner))
                    if i > 0 && j > 0 {
                        let a = k - UInt32(xs.count)
                        triangles += [a - 1, a, k, a - 1, k, k - 1]
                    }
                }
            }
        }
        return try Mesh(vertices: points, indices: triangles)
    }
}

extension Stage {
    /// Inserts a checked copy, applying local scale, rotation and translation in
    /// that order. Normals use the inverse transpose. Mirrors reverse winding.
    /// The original stage stays unchanged if the new geometry is invalid.
    public mutating func place(
        _ mesh: Mesh, surface: SurfaceID, at center: Point = .zero,
        rotation: simd_quatf = simd_quatf(real: 1, imag: .zero), scale: Point = .one
    ) throws {
        let axis = rotation.vector
        let l = length_squared(axis)
        guard l > 1e-12, l.isFinite, length_squared(center).isFinite, length_squared(scale).isFinite,
            simd_abs(scale).min() > 1e-9, Int(surface.value) < substances.count,
            vertices.count <= Int(UInt32.max) - mesh.vertices.count
        else {
            throw ArgentError.invalid("材質番号またはメッシュの変換")
        }
        let q = rotation.normalized
        let points = mesh.vertices.map { v in
            Corner(center + q.act(v.point * scale), normalize(q.act(v.normal / scale)), v.chart, edge: v.edge)
        }
        var indices = mesh.indices
        if (scale.x < 0) != ((scale.y < 0) != (scale.z < 0)) {
            for i in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(i + 1, i + 2) }
        }
        let transformed = try Mesh(vertices: points, indices: indices)
        append(transformed.vertices, indices: transformed.indices, surface: surface)
    }
}
