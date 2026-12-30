import Metal
import simd

public struct SunlitArea: Hashable, Sendable {
    public var center: SIMD3<Float>
    public var halfSize: SIMD2<Float>

    public init(center: SIMD3<Float>, halfSize: SIMD2<Float>) {
        self.center = center
        self.halfSize = halfSize
    }

    var isValid: Bool {
        length_squared(center).isFinite && length_squared(halfSize).isFinite && halfSize.min() > 0
    }
}

public struct StillShadow: @unchecked Sendable {
    static let limit = 2

    public let area: SunlitArea
    public var window: SunlitArea
    public var fadeMeters: Float = 8
    let depth: MTLTexture
    let axes: simd_float3x3

    var isValid: Bool { window.isValid && fadeMeters.isFinite && fadeMeters > 0 }

    var record: Record {
        let shift = axes.transpose * (window.center - area.center)
        let texel = 2 * area.halfSize.max() / Float(depth.width)
        return Record(
            matrix: matrix, middle: SIMD2(shift.x, shift.y) / area.halfSize, reach: window.halfSize / area.halfSize,
            fades: area.halfSize / fadeMeters, texel: texel, bias: 0.26 * texel / depthRange)
    }

    var matrix: simd_float4x4 {
        var projection = simd_float4x4(
            diagonal: [1 / area.halfSize.x, 1 / area.halfSize.y, -1 / depthRange, 1])
        projection[3].z = 0.5
        let turn = axes.transpose
        var view = simd_float4x4(1)
        for column in 0..<3 { view[column] = V4(turn[column], 0) }
        view[3] = V4(-(turn * area.center), 1)
        return projection * view
    }

    private var depthRange: Float { 16 * area.halfSize.max() }

    struct Record {
        let matrix: simd_float4x4
        let middle, reach, fades: SIMD2<Float>
        let texel, bias: Float

        static let absent = Record(
            matrix: simd_float4x4(1), middle: .zero, reach: .zero, fades: .zero, texel: 0, bias: 0)
    }
}

extension Renderer {
    public func stillShadow(
        of models: [Model], over area: SunlitArea, from sun: Sun, size: Int = 2048, reusing old: StillShadow? = nil,
        into command: MTLCommandBuffer
    ) throws -> StillShadow {
        guard area.isValid, (1...8192).contains(size), sun.direction.y > 0 else { throw RenderError.invalidLights }
        let depth =
            if let old, old.depth.width == size { old.depth } else {
                try device.texture("Still shadow", .depth32Float, size, size)
            }
        let shadow = StillShadow(area: area, window: area, depth: depth, axes: sun.shadowAxes)
        try drawStillShadow(shadow, of: models, sun: sun, into: command)
        return shadow
    }
}
