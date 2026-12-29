import Foundation
import simd

/// Thin-lens controls in millimeters and meters. Exposure is independent of
/// aperture so a focus or depth-of-field change need not change scene brightness.
public struct Lens: Sendable, Equatable {
    /// Common focal lengths for a full-frame camera.
    public static let focalLengths: [Float] = [24, 35, 50, 85, 135]
    /// Focal length in millimeters.
    public var focalLength: Float
    /// Aperture number. The entrance pupil diameter is focalLength / fNumber.
    public var fNumber: Float
    /// Length of the longer side of the film gate in millimeters.
    public var gateWidth: Float
    /// Axial focus distance in meters, or nil to focus on the camera target.
    public var focusDistance: Float?

    /// Creates a full-frame lens by default. The scene uses one meter per world unit.
    public init(
        focalLength: Float = 35, fNumber: Float = 2.8, gateWidth: Float = 36,
        focusDistance: Float? = nil
    ) {
        self.focalLength = focalLength
        self.fNumber = fNumber
        self.gateWidth = gateWidth
        self.focusDistance = focusDistance
    }

    /// Radius of the entrance pupil, in world units.
    public var apertureRadius: Float { focalLength / (2000 * fNumber) }

    /// Returns a camera at the same position and angle with a physical film gate.
    /// The thin-lens extension at close focus causes a small amount of focus breathing.
    public func frame(_ camera: Camera, aspectRatio: Float) throws -> Camera {
        let d = focusDistance ?? distance(camera.position, camera.target)
        let f = focalLength / 1000
        guard camera.isValid, focalLength.isFinite, focalLength > 0, gateWidth.isFinite, gateWidth > 0,
            fNumber.isFinite, fNumber > 0, apertureRadius.isFinite, aspectRatio.isFinite, aspectRatio > 0,
            d.isFinite, d > f
        else { throw RenderError.invalidTrace }
        let gateHeight = gateWidth / max(1, aspectRatio)
        let angle = 2 * atan(0.5 * gateHeight * (1 - f / d) / focalLength) * 180 / Float.pi
        guard (1...175).contains(angle) else { throw RenderError.invalidTrace }
        var view = camera
        view.fieldOfView = angle
        return view
    }

    /// Retains integrator controls while configuring a circular aperture and focus plane.
    public func applying(to settings: TraceSettings = TraceSettings()) -> TraceSettings {
        var output = settings
        output.aperture = apertureRadius
        output.focusDistance = focusDistance
        return output
    }

    /// Changes focus at a smooth rate in diopters. Both distances must be positive.
    public static func focus(from near: Float, to far: Float, fraction: Float) -> Float {
        let t = CameraMove.ease(fraction)
        return 1 / ((1 - t) / near + t / far)
    }
}

/// A continuous, deterministic camera move sampled in physical time, including subframes.
public struct CameraMove: Sendable {
    /// Pose at the start of the move.
    public var start: Camera
    /// Pose at the end of the move.
    public var end: Camera
    /// Duration of the move in seconds.
    public var duration: Float
    /// Strength of the operator's low-frequency sway and micro tremor. Zero uses a tripod.
    public var handheld: Float

    /// Creates a point-to-point dolly move. Keep the camera target distinct from its position.
    public init(from start: Camera, to end: Camera, duration: Float, handheld: Float = 0) {
        self.start = start
        self.end = end
        self.duration = duration
        self.handheld = handheld
    }

    /// Minimum-jerk trajectory with zero velocity and acceleration at each endpoint.
    public static func ease(_ fraction: Float) -> Float {
        let t = min(1, max(0, fraction))
        return t * t * t * (10 + t * (6 * t - 15))
    }

    /// Samples a pose independently of display cadence. Endpoints are held outside the move.
    public func camera(at seconds: Float) -> Camera {
        let time = min(max(0, seconds), max(0, duration))
        let t = Self.ease(time / max(1e-6, duration))
        var camera = start
        camera.position += (end.position - start.position) * t
        camera.target += (end.target - start.target) * t
        camera.roll += (end.roll - start.roll) * t
        camera.fieldOfView += (end.fieldOfView - start.fieldOfView) * t
        return Self.handheldPose(camera, seconds: time, strength: handheld)
    }

    /// Applies a smooth sway to the operator's position plus a smaller, faster angular perturbation.
    public static func handheldPose(_ pose: Camera, seconds t: Float, strength: Float) -> Camera {
        guard strength > 0 else { return pose }
        var result = pose
        let x = 0.0038 * sin(t * 2.17) + 0.0008 * sin(7.05 * t)
        let y = 0.0028 * sin(t * 2.53 + 1.5) + 0.00045 * sin(11.31 * t)
        let shift = (pose.right * x + pose.up * y) * strength
        let yaw = 0.0011 * sin(3.07 * t) + 0.00022 * sin(14.2 * t) + 0.000047 * sin(48.1 * t)
        let pitch = 0.00085 * sin(2.49 * t + 0.1) + 0.00018 * sin(13.7 * t) + 0.000039 * sin(51.6 * t)
        let angle = (pose.right * yaw + pose.up * pitch) * strength
        result.position += shift
        result.target += shift + angle * distance(pose.target, pose.position)
        result.roll += (0.001 * sin(3.31 * t) + 0.00018 * sin(17.3 * t)) * strength
        return result
    }
}

/// A centered rotating shutter. A 180 degree shutter at 24 fps exposes for 1/48 s.
public struct Shutter: Sendable {
    /// Frames per second.
    public var frameRate: Float
    /// Open angle in degrees, from zero (instant) through 360.
    public var angle: Float

    /// Creates a shutter with a 24 fps, 180 degree default.
    public init(frameRate: Float = 24, angle: Float = 180) {
        self.frameRate = frameRate
        self.angle = angle
    }

    /// Amount of time over which radiance is integrated for one image.
    public var duration: Float { (angle / 360) / frameRate }

    /// Midpoints of equal exposure intervals in chronological order.
    public func sampleTimes(center: Float, count: Int) throws -> [Float] {
        guard center.isFinite, frameRate.isFinite, frameRate > 0, (0...360).contains(angle),
            duration.isFinite, (1...4096).contains(count)
        else { throw RenderError.invalidTrace }
        let times = (0..<count).map { i in center + duration * ((Float(i) + 0.5) / Float(count) - 0.5) }
        guard times.allSatisfy(\.isFinite) else { throw RenderError.invalidTrace }
        return times
    }
}
