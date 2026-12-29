import Foundation
import ModelIO
import MetalKit
import simd

/// World-space bounds and material batches from a static model file.
public struct ImportedAsset {
    /// A separate batch for each mesh and material pair.
    public let models: [Model]
    /// The low corner of the model's axis-aligned bounds.
    public let minimum: SIMD3<Float>
    /// The high corner of the model's axis-aligned bounds.
    public let maximum: SIMD3<Float>
    /// The midpoint of the imported geometry.
    public var center: SIMD3<Float> { (minimum + maximum) * 0.5 }
    /// The radius of the bounding sphere of the axis-aligned box.
    public var radius: Float { max(0.0001, distance(minimum, maximum) * 0.5) }

    /// Creates a perspective camera that frames the whole model in landscape or portrait.
    public func camera(
        aspectRatio: Float, fieldOfView: Float = 40,
        direction: SIMD3<Float> = [0.48, 0.28, 1]
    ) -> Camera {
        let angle = min(150, max(5, fieldOfView)) * (.pi / 360)
        let limit = atan(tan(angle) * max(0.01, min(1, aspectRatio)))
        let distance = 1.04 * radius / sin(limit)
        let eye = center + unit(direction, fallback: [0, 0, 1]) * distance
        return Camera(
            position: eye, target: center, fieldOfView: fieldOfView, near: radius * 0.001,
            far: distance + radius * 12)
    }
}

extension MeshLoader {
    /// Loads static indexed geometry using Model I/O, preserving node transforms and submesh materials.
    ///
    /// A caller can override all materials. Animated skinning, morph targets and cameras
    /// are not imported. Only local file URLs are accepted.
    public func loadAsset(at url: URL, material override: Material? = nil) throws -> ImportedAsset {
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path),
            MDLAsset.canImportFileExtension(url.pathExtension.lowercased())
        else { throw RenderError.invalidResource }
        let source = MDLAsset(url: url)
        if override == nil { source.loadTextures() }
        let textures = MTKTextureLoader(device: device)
        var result = [Model]()
        var low = V3(repeating: Float.infinity), high = -low
        let up = unit(source.upAxis)
        let upright = simd_float4x4(simd_quatf(from: up, to: [0, 1, 0]))
        for case let mesh as MDLMesh in source.childObjects(of: MDLMesh.self) {
            if mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal) == nil {
                // Split hard edges before reading the resulting index and attribute buffers.
                mesh.addNormals(withAttributeNamed: MDLVertexAttributeNormal, creaseThreshold: 0.76)
            }
            let matrix = upright * MDLTransform.globalTransform(with: mesh, atTime: source.startTime)
            let linear = simd_float3x3(columns: (matrix[0].xyz, matrix[1].xyz, matrix[2].xyz))
            guard abs(linear.determinant) > 1e-24, mesh.vertexCount > 0,
                let parts = mesh.submeshes as? [MDLSubmesh],
                let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3)
            else { throw RenderError.invalidMesh }
            let normals = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
            let uv = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2)
            let normalMatrix = linear.inverse.transpose
            var vertices = [Vertex]()
            vertices.reserveCapacity(mesh.vertexCount)
            for i in 0..<mesh.vertexCount {
                let p = (matrix * V4(positions.triple(i), 1)).xyz
                low = simd_min(low, p)
                high = simd_max(high, p)
                let n = normals.map { unit(normalMatrix * $0.triple(i)) } ?? [0, 1, 0]
                let coord = uv.map { SIMD2<Float>($0.scalar(i, 0), $0.scalar(i, 1)) } ?? .zero
                vertices.append(Vertex(p, normal: n, uv: coord))
            }
            for part in parts {
                guard part.geometryType == .triangles, part.indexCount > 0, part.indexCount.isMultiple(of: 3)
                else { throw RenderError.invalidMesh }
                let indices = part.indexBuffer(asIndexType: .uInt32)
                guard part.indexCount <= indices.length / 4 else { throw RenderError.invalidMesh }
                let mapped = indices.map()
                var array = (0..<part.indexCount).map { i in
                    mapped.bytes.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self)
                }
                if linear.determinant < 0 {
                    for i in stride(from: 0, to: array.count, by: 3) { array.swapAt(i + 1, i + 2) }
                }
                var submesh = Mesh(vertices: vertices, indices: array)
                if normals == nil { try submesh.recalculateNormals() }
                let material = try override ?? textures.material(part.material)
                result.append(try makeModel(mesh: submesh, material: material))
            }
        }
        guard !result.isEmpty else { throw RenderError.invalidMesh }
        return ImportedAsset(models: result, minimum: low, maximum: high)
    }

    /// Loads a mipmapped local texture, decoding sRGB only for color data.
    public func loadTexture(at url: URL, sRGB: Bool) throws -> MTLTexture {
        guard url.isFileURL else { throw RenderError.invalidResource }
        return try MTKTextureLoader(device: device).newTexture(
            URL: url,
            options: [
                .SRGB: sRGB, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.bottomLeft,
            ])
    }
}

extension SIMD4 where Scalar == Float {
    fileprivate var xyz: V3 { V3(x, y, z) }
}

extension MDLVertexAttributeData {
    // Packed float3 values may have a stride of twelve. A SIMD3 load would read sixteen.
    fileprivate func scalar(_ index: Int, _ component: Int) -> Float {
        dataStart.loadUnaligned(fromByteOffset: index * stride + component * 4, as: Float.self)
    }
    fileprivate func triple(_ index: Int) -> V3 { V3(scalar(index, 0), scalar(index, 1), scalar(index, 2)) }
}

extension MTKTextureLoader {
    fileprivate func material(_ source: MDLMaterial?) throws -> Material {
        guard let source else { return Material(color: [0.54, 0.54, 0.54]) }
        func scalar(_ name: MDLMaterialSemantic, _ fallback: Float) -> Float {
            guard let p = source.property(with: name), p.type == .float else { return fallback }
            return p.floatValue
        }
        func color(_ name: MDLMaterialSemantic, _ fallback: V3) -> V3 {
            guard let p = source.property(with: name) else { return fallback }
            switch p.type {
            case .float3: return p.float3Value
            case .float4: return p.float4Value.xyz
            case .float: return V3(repeating: p.floatValue)
            case .color:
                guard let space = CGColorSpace(name: CGColorSpace.linearSRGB),
                    let rgb = p.color?.converted(to: space, intent: .defaultIntent, options: nil)?.components,
                    rgb.count >= 3
                else { return fallback }
                return [Float(rgb[0]), Float(rgb[1]), Float(rgb[2])]
            default: return fallback
            }
        }
        func texture(_ name: MDLMaterialSemantic, sRGB: Bool) throws -> MTLTexture? {
            guard let image = source.property(with: name)?.textureSamplerValue?.texture else { return nil }
            return try newTexture(
                texture: image,
                options: [
                    .SRGB: sRGB, .generateMipmaps: true,
                    .origin: MTKTextureLoader.Origin.bottomLeft,
                ])
        }
        let paint = try texture(.baseColor, sRGB: true)
        var result = try Material(
            color: color(.baseColor, paint == nil ? [0.54, 0.54, 0.54] : .one),
            roughness: scalar(.roughness, 0.6), metallic: scalar(.metallic, 0),
            texture: paint, normalMap: texture(.tangentSpaceNormal, sRGB: false))
        result.emission = color(.emission, .zero)
        return result
    }
}
