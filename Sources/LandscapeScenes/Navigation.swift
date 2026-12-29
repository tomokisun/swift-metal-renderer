import MetalRenderer
import Foundation
import simd

/// Camera controls shared by the interactive viewer and offline camera paths.
public struct Navigation: Sendable {
    /// The scene's starting view.
    public let home: Camera
    /// The current camera, before optional cinematic movement.
    public private(set) var camera: Camera
    private let scene: Landscape

    /// Creates controls scaled to a particular example.
    public init(camera: Camera, scene: Landscape) {
        self.home = camera
        self.camera = camera
        self.scene = scene
    }

    /// Turns by a fraction of the viewport width and height.
    public mutating func turn(horizontal x: Float, vertical y: Float) {
        let orbit = scene == .alpine || scene == .gravel || scene == .armillary || scene == .impact
        let v = camera.position - camera.target
        let yaw = atan2(v.x, v.z) - x * 3.3
        let basePitch = asin(max(-1, min(1, normalize(v).y)))
        let pitch = max(-1.38, min(1.45, basePitch + y * 2.1))
        let r = length(v)
        let offset = V3(sin(yaw) * cos(pitch), sin(pitch), cos(yaw) * cos(pitch)) * r
        if orbit {
            camera.position = camera.target + offset
            camera.position.y = max(scene == .alpine ? 1600 : 0.18, camera.position.y)
        } else {
            camera.target = camera.position - offset
        }
    }

    /// Translates the eye and focus together in the horizontal plane.
    public mutating func move(right: Float, forward: Float) {
        let side = camera.right
        let displacement =
            (side * right + cross(V3(0, 1, 0), side) * forward) * distance(home.position, home.target)
        camera.position += displacement
        camera.target += displacement
    }

    /// Changes the field of view by a relative magnification.
    public mutating func zoom(by factor: Float) {
        guard factor.isFinite && factor > 0 else { return }
        camera.fieldOfView = max(12, min(92, camera.fieldOfView / factor))
    }

    /// Returns the camera with an optional gentle, looping pan.
    public func view(at time: Float, moving: Bool, aspectRatio: Float = 1) -> Camera {
        var navigation = self
        if moving {
            navigation.turn(horizontal: 0.078 * sin(time * 0.107), vertical: 0.026 * sin(time * 0.217))
        }
        var result = navigation.camera
        if aspectRatio < 1 {
            let t = (1 - max(0.4, aspectRatio)) / 0.6
            result.fieldOfView *=
                1 + t * (scene == .armillary || scene == .impact ? 1.17 : (scene == .alpine ? 0.51 : 0.25))
            if scene == .alpine { result.target.x += t * 222 }
        }
        return result
    }
}
