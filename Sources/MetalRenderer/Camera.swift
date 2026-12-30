import simd
import Foundation

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>

func unit(_ v: V3, fallback: V3 = [0, 1, 0]) -> V3 {
    let squared = simd_length_squared(v)
    return squared > 1e-12 && squared.isFinite ? v / sqrt(squared) : fallback
}

/// A right-handed perspective camera with +Y up and Metal's 0...1 clip depth.
public struct Camera: Sendable {
    /// The viewpoint in world units.
    public var position: SIMD3<Float>
    /// The point the camera faces.
    public var target: SIMD3<Float>
    /// The vertical angle of view in degrees.
    public var fieldOfView: Float
    /// Rotation about the viewing axis, in radians.
    public var roll: Float = 0
    /// The positive distance to the near plane.
    public var near: Float
    /// The distance to the far plane.
    public var far: Float
    public var orthographicHeight: Float?

    /// Creates a perspective camera facing the target.
    public init(
        position: SIMD3<Float>, target: SIMD3<Float>, fieldOfView: Float = 50,
        near: Float = 0.05, far: Float = 50_000
    ) {
        self.position = position
        self.target = target
        self.fieldOfView = fieldOfView
        self.near = near
        self.far = far
    }

    /// The unit vector pointing into the scene.
    public var forward: SIMD3<Float> { unit(target - position, fallback: [0, 0, -1]) }

    /// The view's horizontal axis in world space.
    public var right: SIMD3<Float> {
        let axis = unit(cross(forward, [0, 1, 0]), fallback: [1, 0, 0])
        guard roll != 0 else { return axis }
        return axis * cos(roll) + cross(axis, forward) * sin(roll)
    }

    /// The view's vertical axis in world space.
    public var up: SIMD3<Float> { cross(right, forward) }

    var isValid: Bool {
        length_squared(position).isFinite && length_squared(target).isFinite && fieldOfView.isFinite
            && roll.isFinite
            && near.isFinite && near > 0 && far.isFinite && far > near
            && orthographicHeight.map { $0 > 0 && $0.isFinite } ?? true
    }

    var isPerspective: Bool { orthographicHeight == nil }

    var isTraceable: Bool { isValid && isPerspective }

    var verticalSlope: Float { tan(max(1, min(fieldOfView, 175)) * (.pi / 360)) }

    var halfHeight: Float { orthographicHeight.map { $0 / 2 } ?? verticalSlope }

    // With reversed Z, the near plane maps to 1. Far mountains retain sub-meter precision.
    var depthFactors: SIMD2<Float> {
        let n = max(0.0001, near)
        let f = max(n * 1.01, far)
        return [n * f / (f - n), n / (f - n)]
    }

    var depthTerms: SIMD2<Float> { isPerspective ? depthFactors : [far - near, far] }

    var viewMatrix: simd_float4x4 { worldToView(position, right, up, -forward) }

    func projectionMatrix(aspectRatio: Float) -> simd_float4x4 {
        guard isPerspective else {
            var projection = simd_float4x4(
                diagonal: V4(1 / (halfHeight * max(aspectRatio, 0.001)), 1 / halfHeight, 1 / (far - near), 1))
            projection[3].z = far / (far - near)
            return projection
        }
        let z = depthFactors
        let projection = simd_float4x4(
            diagonal: V4(
                1 / (verticalSlope * max(aspectRatio, 0.001)),
                1 / verticalSlope, z.y, 0))
        var result = projection
        result[2].w = -1
        result[3].z = z.x
        return result
    }

    /// Returns a world-to-clip transform using reversed Z.
    public func viewProjection(aspectRatio: Float) -> simd_float4x4 {
        projectionMatrix(aspectRatio: aspectRatio) * viewMatrix
    }
}

private func worldToView(_ p: V3, _ x: V3, _ y: V3, _ z: V3) -> simd_float4x4 {
    simd_float4x4(rows: [
        V4(x, -dot(x, p)), V4(y, -dot(y, p)), V4(z, -dot(z, p)), [0, 0, 0, 1],
    ])
}

extension Sun {
    var shadowAxes: simd_float3x3 {
        let z = direction
        let x = unit(cross([0, 1, 0], z), fallback: [1, 0, 0])
        return simd_float3x3(x, cross(z, x), z)
    }

    var shadowMatrix: simd_float4x4 {
        let (x, y, z) = shadowAxes.columns
        let r = max(0.01, shadowRadius)
        var projection = simd_float4x4(diagonal: [1 / r, 1 / r, -0.25 / r, 1])
        projection[3].z = 0.5
        return projection * worldToView(shadowCenter, x, y, z)
    }
}
