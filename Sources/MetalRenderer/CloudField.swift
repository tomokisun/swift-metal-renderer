import Foundation
import Metal
import simd

private struct LayoutKey: Equatable {
    let seed: UInt32
    let coverage: Float
    let shape: CloudLayer.Shape
    let span: Float
    let quality: RenderQuality
}

private struct Puff {
    let center: V4
    let inverseRadii: V4
    init(_ center: V3, _ size: V3) {
        self.center = V4(center, size.min())
        inverseRadii = V4(1 / size, 0)
    }
}

private struct CloudSeed {
    var value: UInt32
    mutating func number(_ lo: Float = 0, _ hi: Float = 1) -> Float {
        value = value &* 1664525 &+ 1013904223
        return lo + (hi - lo) * Float(value >> 8) / 16777216
    }
}

// A humid air mass generates clusters of neighboring updrafts. Each group
// starts with a conservative footprint followed by 31 ellipsoids. Keep the
// dimensions in sync with buildCloudShape in CloudField.h.
private func billows(key: LayoutKey) -> [Puff] {
    var rng = CloudSeed(value: key.seed)
    var records = [Puff]()
    let spacing = key.span / 6
    let front = rng.number(0, 2 * .pi)
    let drift = V3(cos(front), 0, sin(front))
    for i in 0..<36 {
        let x = (Float(i % 6) - 2.5 + rng.number(-0.58, 0.58)) * spacing
        let z = (Float(i / 6) - 2.5 + rng.number(-0.58, 0.58)) * spacing
        let frontAngle = (x * drift.z - z * drift.x) * 0.9
        let moisture = max(0.04, min(1, rng.number(0.13, 0.94) + 0.24 * cos(frontAngle)))
        let width = spacing * (0.086 + key.coverage * 0.69)
        let r = width * rng.number(0.49, 1.21) * (0.57 + 0.78 * moisture)
        let h = min(0.89, (0.14 + 0.72 * moisture * moisture) * (0.64 + 0.82 * key.coverage))
        let foot = rng.number(0.035, 0.104)
        let wind = drift * rng.number(0.12, 0.59)
        let origin = V3(0, foot, 0)
        let stretch = rng.number(0.49, 1.03)
        records.append(Puff([x, foot, z], V3(repeating: r * 1.94 + h * 0.7 + 0.19)))
        records.append(Puff(origin + V3(0, 0.14 * h, 0), [r, 0.175 * h, stretch * r]))
        // A column is a coherent sequence of shrinking lobes, carried by
        // shear. Shallower cells merge into the surrounding condensation base.
        for j in 0..<6 {
            let angle = rng.number(0, 2 * .pi)
            let reach = j == 0 ? 0 : r * rng.number(0.24, 0.99)
            let root = origin + V3(cos(angle), 0, sin(angle) * stretch) * reach
            let height = j == 0 ? h : h * rng.number(0.14, 0.85)
            let radius = min(r * rng.number(0.34, 0.68), height * rng.number(0.58, 1.7))
            let top = root + V3(0, 0.63 * height, 0) + wind * height
            let base = root + V3(0, height * 0.32, 0) + wind * (0.4 * height)
            records.append(Puff(base, [radius, height * 0.36, radius * 0.86]))
            records.append(Puff(top, [radius * 0.72, height * 0.31, radius * 0.7]))
            for _ in 0..<3 {
                let a = rng.number(0, 2 * .pi)
                let flank = V3(cos(a), 0, sin(a)) * radius * rng.number(0.37, 0.89)
                let size = radius * rng.number(0.23, 0.58)
                let pos = simd_mix(base, top, V3(repeating: rng.number(0.12, 1.27))) + flank
                records.append(Puff(pos, [size, min(size * 1.19, height * 0.25), size * 0.94]))
            }
        }
    }
    return records
}

/// Immutable density is independent of sun direction. A moving sun only rebuilds
/// the optical probes. Wind translates both volumes together without re-baking.
final class CloudField {
    let network: MTLBuffer
    private var shape: MTLTexture?
    private var probes: MTLTexture?
    private var key: LayoutKey?
    private var light: V4?

    init(device: MTLDevice) throws {
        network = try device.buffer(of: cloudNetworkWeights, label: "Learned cloud radiance")
    }

    func textures(
        for layer: CloudLayer?, frame: FrameUniforms, renderer: Renderer,
        in command: MTLCommandBuffer
    ) throws -> (MTLTexture, MTLTexture) {
        let noise = renderer.noise.volume
        guard let layer, layer.coverage > 0 && layer.density > 0 else { return (noise, noise) }
        let k = LayoutKey(
            seed: layer.seed, coverage: layer.coverage, shape: layer.shape,
            span: frame.volume.x, quality: renderer.quality)
        let device = renderer.device
        func make(_ size: Int, _ height: Int, _ format: MTLPixelFormat, _ mips: Bool) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: size, height: height, mipmapped: false)
            desc.textureType = .type3D
            desc.depth = size
            desc.storageMode = .private
            desc.usage = [.shaderWrite, .shaderRead]
            desc.mipmapLevelCount = mips ? 5 : 1
            guard let texture = device.makeTexture(descriptor: desc) else {
                throw RenderError.allocation("Cloud field")
            }
            return texture
        }
        let size: Int, height: Int
        switch k.quality {
        case .fast: (size, height) = (160, 48)
        case .balanced: (size, height) = (256, 64)
        case .high: (size, height) = (320, 96)
        }
        if shape?.width != size || probes == nil {
            shape = try make(size, height, .r16Float, false)
            probes = try make(size / 2, height / 2, .rgba16Float, true)
            shape?.label = "Signed cloud boundary"
            probes?.label = "Cloud optical depth and visibility"
            key = nil
        }
        guard let shape, let probes else { throw RenderError.allocation("Cloud field") }
        func bake(_ pipeline: MTLComputePipelineState, _ target: MTLTexture, _ puffs: MTLBuffer?) throws {
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw RenderError.allocation("Cloud bake")
            }
            encoder.label = target.label
            var uniforms = frame
            encoder.setComputePipelineState(pipeline)
            encoder.setBytes(&uniforms, length: MemoryLayout<FrameUniforms>.stride, index: 0)
            if let puffs { encoder.setBuffer(puffs, offset: 0, index: 1) }
            encoder.setTexture(noise, index: 0)
            encoder.setTexture(target, index: 1)
            if puffs == nil { encoder.setTexture(shape, index: 2) }
            encoder.dispatchThreadgroups(
                MTLSize(width: target.width / 8, height: target.height / 4, depth: target.depth / 4),
                threadsPerThreadgroup: MTLSize(width: 8, height: 4, depth: 4))
            encoder.endEncoding()
        }
        if k != key {
            let puffs = try device.buffer(of: billows(key: k), label: "Billow primitives")
            try bake(renderer.pipelines.density, shape, puffs)
            key = k
            light = nil
        }
        let lighting = V4(frame.sun.x, frame.sun.y, frame.sun.z, frame.volume.w)
        if light != lighting {
            try bake(renderer.pipelines.probes, probes, nil)
            guard let blit = command.makeBlitCommandEncoder() else { throw RenderError.allocation("Cloud mipmaps") }
            blit.generateMipmaps(for: probes)
            blit.endEncoding()
            light = lighting
        }
        return (shape, probes)
    }
}
