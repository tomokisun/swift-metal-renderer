import simd
import Foundation

/// One vertex in an indexed triangle mesh.
public struct Vertex: Sendable, Equatable {
    /// The position in mesh space.
    public var position: SIMD3<Float>
    /// The outward normal before scaling.
    public var normal: SIMD3<Float>
    /// The texture coordinates.
    public var uv: SIMD2<Float>

    /// XYZ is the local tangent and W is its handedness. Zero W means unspecified.
    public var tangent: SIMD4<Float16>

    /// Creates a vertex with a position, normal, and optional UVs.
    public init(
        _ position: SIMD3<Float>, normal: SIMD3<Float>, uv: SIMD2<Float> = .zero, tangent: SIMD4<Float16> = .zero
    ) {
        self.position = position
        self.normal = normal
        self.uv = uv
        self.tangent = tangent
    }
}

public struct SilhouettePoint: Sendable, Equatable {
    public var x, y, z: Float
    public var uv: SIMD2<UInt16>

    public init(_ position: SIMD3<Float>, uv: SIMD2<UInt16> = .zero) {
        (x, y, z) = (position.x, position.y, position.z)
        self.uv = uv
    }
}

/// Indexed counterclockwise triangles. Arrays are validated before upload.
public struct Mesh: Sendable {
    /// The vertex records.
    public var vertices: [Vertex]
    /// Triples of indices into the vertex array.
    public var indices: [UInt32]

    /// Creates a mesh from indexed triangles.
    public init(vertices: [Vertex] = [], indices: [UInt32] = []) {
        self.vertices = vertices
        self.indices = indices
    }

    /// Returns a flat-shaded box centered on the origin.
    public static func box(size: SIMD3<Float> = .one) -> Mesh {
        var mesh = Mesh()
        for axis in 0..<3 {
            for sign: Float in [-1, 1] {
                var n = V3.zero, u = V3.zero, v = V3.zero
                n[axis] = sign
                u[(axis + 1) % 3] = sign
                v[(axis + 2) % 3] = 1
                let base = UInt32(mesh.vertices.count)
                for uv: SIMD2<Float> in [[0, 0], [1, 0], [1, 1], [0, 1]] {
                    let p = n * 0.5 + u * (uv.x - 0.5) + v * (uv.y - 0.5)
                    mesh.vertices.append(Vertex(p * size, normal: n, uv: uv))
                }
                mesh.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            }
        }
        return mesh
    }

    /// Returns a smooth UV sphere with a duplicated seam for texture mapping.
    public static func sphere(radius: Float = 1, segments: Int = 48, rings: Int = 24) -> Mesh {
        let m = max(3, segments), n = max(2, rings)
        var mesh = Mesh()
        for j in 0...n {
            let v = Float(j) / Float(n)
            let y = cos(v * .pi)
            let r = j == n ? 0 : sin(v * .pi)
            for i in 0...m {
                let u = Float(i) / Float(m)
                let a = (i == m ? 0 : u) * 2 * .pi
                let normal = V3(sin(a) * r, y, cos(a) * r)
                mesh.vertices.append(Vertex(normal * radius, normal: normal, uv: [u, v]))
                guard j < n && i < m else { continue }
                let a0 = UInt32(j * (m + 1) + i), b0 = a0 + UInt32(m + 1)
                if j > 0 { mesh.indices += [a0, b0, a0 + 1] }
                if j + 1 < n { mesh.indices += [a0 + 1, b0, b0 + 1] }
            }
        }
        return mesh
    }

    /// Returns a sampled XZ height field with normals from neighboring heights.
    ///
    /// Use a concentration above 1 to spend more triangles near the center.
    /// The height function receives world X and Z coordinates.
    public static func heightField(
        center: SIMD2<Float> = .zero, size: SIMD2<Float>, columns: Int, rows: Int,
        concentration: Float = 1, erosion: TerrainErosion? = nil, height: (Float, Float) -> Float
    ) -> Mesh {
        let m = max(1, columns), n = max(1, rows)
        let stride = m + 1
        func coordinates(_ count: Int, _ length: Float, _ origin: Float) -> [Float] {
            (0...count).map { i in
                let t = Float(i) * 2 / Float(count) - 1
                let s = 0.22 * t + 0.78 * copysign(pow(abs(t), max(concentration, 1)), t)
                return origin + length * (s * 0.5)
            }
        }
        let x = coordinates(m, size.x, center.x), z = coordinates(n, size.y, center.y)
        var vertices = [Vertex]()
        vertices.reserveCapacity(stride * (n + 1))
        for j in 0...n {
            for i in 0...m {
                let p = V3(x[i], height(x[i], z[j]), z[j])
                let uv = SIMD2<Float>((x[i] - center.x) / size.x, (z[j] - center.y) / size.y) + 0.5
                vertices.append(Vertex(p, normal: [0, 1, 0], uv: uv))
            }
        }
        erosion?.apply(to: &vertices, columns: m, rows: n)
        var indices = [UInt32]()
        indices.reserveCapacity(m * n * 6)
        for j in 0...n {
            for i in 0...m {
                let k = j * stride + i
                let dx = vertices[k + (i < m ? 1 : 0)].position - vertices[k - (i > 0 ? 1 : 0)].position
                let dz = vertices[k + (j < n ? stride : 0)].position - vertices[k - (j > 0 ? stride : 0)].position
                vertices[k].normal = unit(cross(dz, dx))
                if i < m && j < n {
                    let a = UInt32(k), b = a + UInt32(stride)
                    indices.append(a)
                    indices.append(b)
                    indices.append(a + 1)
                    indices.append(a + 1)
                    indices.append(b)
                    indices.append(b + 1)
                }
            }
        }
        return Mesh(vertices: vertices, indices: indices)
    }

    /// Recalculates smooth vertex normals using area-weighted triangles.
    public mutating func recalculateNormals() throws {
        try validateIndices()
        var normals = Array(repeating: V3.zero, count: vertices.count)
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let n = cross(
                vertices[b].position - vertices[a].position,
                vertices[c].position - vertices[a].position)
            normals[a] += n
            normals[b] += n
            normals[c] += n
        }
        for i in vertices.indices { vertices[i].normal = unit(normals[i]) }
    }

    /// Builds an orthonormal tangent frame from surface derivatives in UV space.
    ///
    /// Split vertices at mirrored UV seams before calling this method.
    public mutating func recalculateTangents() throws {
        try validateIndices()
        var tangents = Array(repeating: V3.zero, count: vertices.count)
        var bitangents = tangents
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = Int(indices[i]), b = Int(indices[i + 1]), c = Int(indices[i + 2])
            let e1 = vertices[b].position - vertices[a].position
            let e2 = vertices[c].position - vertices[a].position
            let uv1 = vertices[b].uv - vertices[a].uv
            let uv2 = vertices[c].uv - vertices[a].uv
            let det = uv1.x * uv2.y - uv1.y * uv2.x
            guard abs(det) > 1e-10 else { continue }
            let t = (e1 * uv2.y - e2 * uv1.y) / det
            let b0 = (e2 * uv1.x - e1 * uv2.x) / det
            for index in [a, b, c] { tangents[index] += t; bitangents[index] += b0 }
        }
        for i in vertices.indices {
            let n = unit(vertices[i].normal)
            let backup = unit(cross(abs(n.y) > 0.96 ? V3(1, 0, 0) : V3(0, 1, 0), n))
            let t = unit(tangents[i] - n * dot(n, tangents[i]), fallback: backup)
            let sign: Float = dot(cross(n, t), bitangents[i]) < 0 ? -1 : 1
            vertices[i].tangent = SIMD4<Float16>(V4(t, sign))
        }
    }

    func validateIndices() throws {
        guard !vertices.isEmpty, !indices.isEmpty, indices.count.isMultiple(of: 3),
            indices.allSatisfy({ $0 < vertices.count })
        else {
            throw RenderError.invalidMesh
        }
    }
}

extension Mesh {
    /// Sweeps a radius-height profile around the Y axis, ordered from bottom to top.
    ///
    /// Put a point on the axis to cap an end. Repeating the first point closes a loop.
    public static func revolution(profile: [SIMD2<Float>], segments: Int = 64) -> Mesh {
        guard profile.count >= 2, profile.allSatisfy({ $0.x >= 0 }) else { return Mesh() }
        let m = max(3, segments)
        let last = profile.count - 1
        let closed = profile[0] == profile[last] && last > 2
        var mesh = Mesh()
        for (row, point) in profile.enumerated() {
            let a = profile[row == 0 ? (closed ? last - 1 : 0) : row - 1]
            let b = profile[row == last ? (closed ? 1 : last) : row + 1]
            let slope = b - a
            for col in 0...m {
                let angle = 2 * Float.pi * Float(col % m) / Float(m)
                let axis = V3(sin(angle), 0, cos(angle))
                let position = axis * point.x + V3(0, point.y, 0)
                let normal = unit(axis * slope.y - V3(0, slope.x, 0))
                let uv = SIMD2<Float>(Float(col) / Float(m), Float(row) / Float(last))
                mesh.vertices.append(Vertex(position, normal: normal, uv: uv))
                guard row < last && col < m else { continue }
                let i = UInt32(row * (m + 1) + col), j = i + UInt32(m + 1)
                if point.x > 0 { mesh.indices += [i, i + 1, j] }
                if profile[row + 1].x > 0 { mesh.indices += [j, i + 1, j + 1] }
            }
        }
        return mesh
    }

    /// Returns a round tube centered on a circle in the XZ plane.
    public static func torus(radius: Float, tubeRadius: Float, segments: Int = 96, sides: Int = 12) -> Mesh {
        let count = max(3, sides)
        let profile: [SIMD2<Float>] = (0...count).map { i in
            let a = 2 * Float.pi * Float(i % count) / Float(count)
            return [radius + tubeRadius * cos(a), tubeRadius * sin(a)]
        }
        return revolution(profile: profile, segments: segments)
    }
}

extension Mesh {
    /// Returns a box with circular edge bevels and smooth corner normals.
    public static func roundedBox(size: SIMD3<Float>, radius: Float, subdivisions: Int = 4) -> Mesh {
        let half = size * 0.5
        let r = min(half.min() * 0.999, max(0, radius))
        guard r > 0 else { return box(size: size) }
        let inner = half - r
        let steps = max(1, subdivisions)
        let width = 2 * (steps + 1)
        func sample(_ i: Int, _ extent: Float) -> Float {
            let end = i <= steps ? -extent : extent
            let offset = i <= steps ? Float(i) : -Float(width - 1 - i)
            return end + r * offset / Float(steps)
        }
        var mesh = Mesh()
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            for sign: Float in [-1, 1] {
                let start = mesh.vertices.count
                for row in 0..<width {
                    for col in 0..<width {
                        var p = V3.zero
                        p[axis] = sign * half[axis]
                        p[u] = sign * sample(col, half[u])
                        p[v] = sample(row, half[v])
                        let c = simd_clamp(p, -inner, inner)
                        let n = normalize(p - c)
                        let uv = SIMD2<Float>(p[u] * sign / size[u] + 0.5, p[v] / size[v] + 0.5)
                        mesh.vertices.append(Vertex(c + n * r, normal: n, uv: uv))
                        if row + 1 < width && col + 1 < width {
                            let i = UInt32(start + row * width + col), j = i + UInt32(width)
                            mesh.indices += [i, i + 1, j, i + 1, j + 1, j]
                        }
                    }
                }
            }
        }
        return mesh
    }
}
