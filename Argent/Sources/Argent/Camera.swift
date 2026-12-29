import Foundation
import simd

/// A photographic gate cropped on the short side. Spatial coordinates are in millimeters.
public struct Camera: Sendable, Equatable {
    public var eye: Point
    public var aim: Point
    public var up: Point = [0, 1, 0]
    public var focalMM: Float
    /// Use zero for a pinhole. Exposure compensation remains independent of the aperture.
    public var fStop: Float
    public var focusMM: Float?
    public var filmWidth: Float = 36
    public var blades: Int = 9
    public var rollDegrees: Float = 0
    public var distortion: Float = -0.007
    public var aberration: Float = 0.00038
    /// When present, trace the actual stop and refracting surfaces. This
    /// replaces the thin lens distortion and lateral color approximations.
    public var objective: Objective?

    public init(eye: Point, aim: Point, focalMM: Float = 50, fStop: Float = 8, focusMM: Float? = nil) {
        self.eye = eye
        self.aim = aim
        self.focalMM = focalMM
        self.fStop = fStop
        self.focusMM = focusMM
    }

    public var focus: Float { focusMM ?? distance(aim, eye) }
    public var forward: Point { normalize(aim - eye) }

    /// Uses a stationary pupil and the thin lens equation to account for focus breathing.
    public var imageDistance: Float { focalMM * focus / (focus - focalMM) }

    public func projectedSize(at distance: Float, aspect: Float) -> Pair {
        let dimensions = Pair(min(1, aspect), min(1, 1 / aspect)) * filmWidth
        return dimensions * (distance / imageDistance)
    }

    public func validate() throws {
        let numbers = [focalMM, fStop, focus, filmWidth, rollDegrees, distortion, aberration]
        guard numbers.allSatisfy(\.isFinite), length_squared(eye).isFinite, length_squared(aim).isFinite,
            length_squared(up).isFinite, length_squared(aim - eye) > 0.0001, length_squared(aim - eye).isFinite,
            length_squared(cross(forward, up)) > 1e-7, focalMM > 0, filmWidth > 0, fStop >= 0,
            imageDistance.isFinite, imageDistance > 0, (fStop == 0 || (focalMM / fStop).isFinite),
            (filmWidth / imageDistance).isFinite, focus > focalMM + 0.01, (3...32).contains(blades),
            abs(distortion) < 0.5, abs(aberration) < 0.1
        else { throw ArgentError.invalid("カメラの向き、画角またはピント") }
        if let objective { _ = try objective.parameters(self) }
    }

    public var right: Point {
        let x = normalize(cross(forward, up))
        let a = rollDegrees * (.pi / 180)
        return cos(a) * x + sin(a) * cross(x, forward)
    }

    /// First-order chief ray. Compound lens aberrations are integrated on the GPU.
    public func ray(through uv: Pair, aspect: Float) -> Point {
        let p = (uv - 0.5) * 2
        let gate =
            (uv - 0.5) * projectedSize(at: 1, aspect: aspect)
            * (1 + (objective == nil ? distortion : 0) * length_squared(p))
        return normalize(forward + right * gate.x + cross(forward, right) * gate.y)
    }
}

public enum Channel: UInt32, Sendable, CaseIterable {
    case photo, color, normals, depth, roughness
}

/// Two display processes for the same scene-linear exposure.
public enum Development: String, Sendable, CaseIterable {
    case film, bayer
}

public struct Exposure: Sendable {
    public var ev: Float
    public var iso: Float
    public var halo: Float
    public var naturalFalloff: Float
    public var temperature: Float
    public var saturation: Float
    public var channel: Channel
    public var development: Development

    public init(
        ev: Float = 0, iso: Float = 125, halo: Float = 0.046, naturalFalloff: Float = 0.64,
        temperature: Float = 0, saturation: Float = 1, channel: Channel = .photo, development: Development = .film
    ) {
        self.ev = ev
        self.iso = iso
        self.halo = halo
        self.naturalFalloff = naturalFalloff
        self.temperature = temperature
        self.saturation = saturation
        self.channel = channel
        self.development = development
    }

    public func validate() throws {
        guard (-20...20).contains(ev), (0...6400).contains(iso), (0...1).contains(halo),
            (0...1).contains(naturalFalloff), (-1...1).contains(temperature), (0...2).contains(saturation)
        else { throw ArgentError.invalid("露出、粒状感、光の拡散または色設定") }
    }
}

public struct RenderSize: Sendable, Equatable {
    public var width: Int
    public var height: Int
    public init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }
    public var aspect: Float { Float(width) / Float(height) }
    public func validate() throws {
        guard (1...16384).contains(width), (1...16384).contains(height), width * height <= 34_000_000 else {
            throw ArgentError.invalid("画像サイズ")
        }
    }
}

struct LensState {
    var eye, axis, u, v: Quad
    init(_ c: Camera, size: RenderSize) {
        let gate = c.projectedSize(at: 1, aspect: size.aspect) * 0.5
        eye = Quad(c.eye, c.focus)
        axis = Quad(c.forward, c.fStop > 0 ? 0.5 * c.focalMM / c.fStop : 0)
        u = Quad(c.right * gate.x, c.distortion)
        v = Quad(cross(c.right, c.forward) * gate.y, c.aberration)
    }
}

struct ViewUniforms {
    var start, end: LensState
    var field: Quad
    var lens: Quad
    var film: Quad
    var size, path: SIMD4<UInt32>
    var schedule = SIMD4<UInt32>.zero
    var mist = Quad.zero, flow = Quad.zero
    var detector = Quad.zero
    var gate = SIMD4<UInt32>.zero
    var counts = SIMD4<UInt32>.zero
    var train = Quad.zero, backStart = Quad.zero, backEnd = Quad.zero

    mutating func configureOptics(_ pose: Camera, _ end: Camera, size: RenderSize) throws {
        guard pose.objective == end.objective else { throw ArgentError.invalid("露光中にレンズを交換できません。") }
        guard let design = pose.objective else { counts = .zero; return }
        guard pose.filmWidth == end.filmWidth else { throw ArgentError.invalid("露光区間の撮像面") }
        let a = try design.parameters(pose)
        let b = try design.parameters(end)
        counts = [UInt32(design.surfaces.count), UInt32(design.stopIndex), 0, 0]
        train = [
            design.toStop.x, design.lastVertex, pose.filmWidth * 0.5 * min(1, size.aspect),
            pose.filmWidth * 0.5 * min(1, 1 / size.aspect),
        ]
        backStart = a
        backEnd = b
    }

    mutating func configureSensor(for pose: Camera, size: RenderSize) {
        let pitch = pose.filmWidth / Float(max(size.width, size.height))
        let effectiveStop = pose.fStop * pose.focus / (pose.focus - pose.focalMM)
        detector = [0, max(0.00001, pitch), min(65504, effectiveStop), 0]
    }
}
