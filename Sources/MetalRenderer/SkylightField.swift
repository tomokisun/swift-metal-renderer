import Foundation
import Metal
import simd

public struct SkylightField {
    public let low: SIMD2<Float>
    public let spacing: Float
    public let count: SIMD2<Int>
    public let heights: [Float]

    fileprivate let ground, sky, sun: MTLTexture
    fileprivate let levels: MTLBuffer

    func isValid(on device: MTLDevice) -> Bool {
        ground.device === device && sky.device === device && sun.device === device && levels.device === device
    }

    struct Record {
        let low: SIMD2<Float>
        let spacing: Float
        let levelCount: UInt32
    }

    func bind(to lighting: MTLRenderCommandEncoder) {
        var record = Record(low: low, spacing: spacing, levelCount: UInt32(heights.count))
        lighting.setFragmentBytes(&record, length: MemoryLayout<Record>.stride, index: 14)
        lighting.setFragmentBuffer(levels, offset: 0, index: 15)
        lighting.setFragmentTexture(ground, index: 17)
        lighting.setFragmentTexture(sky, index: 18)
        lighting.setFragmentTexture(sun, index: 19)
    }
}

extension MeshLoader {
    public func loadSkylightField(at directory: URL, sun: URL) throws -> SkylightField {
        struct Layout: Decodable {
            let low: SIMD2<Float>
            let spacing: Float
            let count: SIMD2<Int>
            let heights: [Float]
            let ground: String
        }

        guard directory.isFileURL, sun.isFileURL else { throw RenderError.invalidResource }
        let json = try Data(contentsOf: directory.appendingPathComponent("light.json"))
        let grid = try JSONDecoder().decode(Layout.self, from: json)
        guard !grid.ground.isEmpty, !grid.ground.contains("/") else { throw RenderError.invalidResource }
        return try makeSkylightField(
            low: grid.low, spacing: grid.spacing, count: grid.count, heights: grid.heights,
            ground: Data(contentsOf: directory.appendingPathComponent(grid.ground), options: .mappedIfSafe),
            sky: Data(contentsOf: directory.appendingPathComponent("sky.bin"), options: .mappedIfSafe),
            sun: Data(contentsOf: sun, options: .mappedIfSafe))
    }

    public func makeSkylightField(
        low: SIMD2<Float>, spacing: Float, count: SIMD2<Int>, heights: [Float],
        ground: Data, sky: Data, sun: Data
    ) throws -> SkylightField {
        let limit = 2048
        guard (1...limit).contains(count.x), (1...limit).contains(count.y),
            (1...limit / 9).contains(heights.count), spacing.isNormal, spacing > 0,
            length_squared(low).isFinite, length_squared(low + SIMD2<Float>(count) * spacing).isFinite,
            heights.allSatisfy(\.isFinite),
            zip(heights, heights.dropFirst()).allSatisfy({ $0 < $1 && ($1 - $0).isNormal })
        else { throw RenderError.invalidResource }

        let columns = count.x * count.y
        let depth = heights.count * 9
        let bytesPerRow = count.x * MemoryLayout<SIMD4<Float16>>.stride
        let bytesPerImage = bytesPerRow * count.y
        func finite<Value: BinaryFloatingPoint>(_ data: Data, as type: Value.Type) -> Bool {
            data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: MemoryLayout<Value>.stride).allSatisfy {
                    bytes.loadUnaligned(fromByteOffset: $0, as: type).isFinite
                }
            }
        }
        guard ground.count == columns * MemoryLayout<Float>.stride,
            sky.count == bytesPerImage * depth, sun.count == sky.count,
            finite(ground, as: Float.self), finite(sky, as: Float16.self), finite(sun, as: Float16.self)
        else { throw RenderError.invalidResource }

        let terrain = try device.texture(
            "Skylight ground", .r32Float, count.x, count.y, usage: .shaderRead, storage: .shared)
        ground.withUnsafeBytes {
            terrain.replace(
                region: MTLRegionMake2D(0, 0, count.x, count.y), mipmapLevel: 0, withBytes: $0.baseAddress!,
                bytesPerRow: count.x * MemoryLayout<Float>.stride)
        }

        func volume(_ data: Data, named name: String) throws -> MTLTexture {
            let desc = MTLTextureDescriptor()
            desc.textureType = .type3D
            desc.pixelFormat = .rgba16Float
            desc.width = count.x
            desc.height = count.y
            desc.depth = depth
            desc.storageMode = .shared
            desc.usage = .shaderRead
            guard let texture = device.makeTexture(descriptor: desc) else { throw RenderError.allocation(name) }
            texture.label = name
            data.withUnsafeBytes {
                texture.replace(
                    region: MTLRegionMake3D(0, 0, 0, count.x, count.y, depth), mipmapLevel: 0, slice: 0,
                    withBytes: $0.baseAddress!, bytesPerRow: bytesPerRow, bytesPerImage: bytesPerImage)
            }
            return texture
        }
        return try SkylightField(
            low: low, spacing: spacing, count: count, heights: heights,
            ground: terrain, sky: volume(sky, named: "Skylight"), sun: volume(sun, named: "Sun bounce"),
            levels: device.buffer(of: heights, label: "Skylight heights"))
    }
}
