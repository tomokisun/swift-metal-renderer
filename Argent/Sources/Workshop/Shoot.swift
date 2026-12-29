import Argent
import simd

/// Every preset is assembled from physical geometry in the same coordinate system.
public enum Shoot: String, CaseIterable, Sendable, Identifiable {
    case desk, rangefinder, front, mechanism, porcelain, crema, morning, citrus, catalogue, bistro, night
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .desk: "撮影机"
        case .rangefinder: "カメラ"
        case .front: "前玉"
        case .mechanism: "ダイヤル"
        case .porcelain: "器"
        case .crema: "液面"
        case .morning: "朝の机"
        case .citrus: "柑橘"
        case .catalogue: "白背景"
        case .bistro: "カフェ"
        case .night: "夜の窓"
        }
    }
    public var lighting: Lighting {
        switch self {
        case .desk, .rangefinder: .window
        case .front: .studio
        case .mechanism: .cool
        case .porcelain, .morning: .warm
        case .crema, .citrus, .catalogue, .bistro: .window
        case .night: .dusk
        }
    }
    public var hasFilmGear: Bool {
        [.desk, .rangefinder, .front, .mechanism, .morning, .catalogue, .night].contains(self)
    }
    public var hasDrink: Bool { [.porcelain, .crema, .morning, .bistro].contains(self) }

    public func compose(light: Lighting? = nil, lite: Bool = false, opening: Float = 0.48, milk: Bool = true)
        -> Composition
    {
        let mode = light ?? lighting
        var view: Composition
        switch self {
        case .night: return Workshop.night(lite: lite, light: mode, opening: opening)
        case .citrus: return Workshop.citrus(lite: lite, light: mode)
        case .catalogue: return Workshop.catalogue(lite: lite, light: mode, opening: opening)
        case .bistro: return Workshop.bistro(lite: lite, light: mode, milk: milk)
        case .morning: return Workshop.morning(lite: lite, light: mode, opening: opening, milk: milk)
        default: break
        }
        if hasFilmGear {
            view = Workshop.rangefinder(lite: lite, opening: opening, light: mode, props: self == .desk)
        } else {
            view = Workshop.coffee(lite: lite, light: mode, milk: milk)
        }
        switch self {
        case .desk, .morning, .citrus, .catalogue, .bistro, .night: break
        case .rangefinder:
            view.camera = Camera(eye: [-103, 123, 279], aim: [0, 39, 16], focalMM: 46, fStop: 10, focusMM: 265)
        case .front:
            view.camera = Camera(eye: [59, 88, 201], aim: [6, 34, 50], focalMM: 59, fStop: 10, focusMM: 162)
            view.exposure.ev = 0.66
        case .mechanism:
            view.camera = Camera(eye: [-68, 229, 96], aim: [-23, 74, 0], focalMM: 60, fStop: 7.1, focusMM: 181)
            view.camera.rollDegrees = 11
            view.exposure.ev = 0.46
        case .porcelain: break
        case .crema:
            view.camera = Camera(eye: [56, 293, 143], aim: [0, 61, 0], focalMM: 58, fStop: 8, focusMM: 270)
            view.exposure.ev = 0.57
        }
        return view
    }
}

extension Camera {
    /// Orbits around the subject without changing the physical focus setting.
    public mutating func orbit(yaw: Float, pitch: Float) {
        let r = eye - aim
        let d = length(r)
        guard d > 1e-5, yaw.isFinite, pitch.isFinite else { return }
        let azimuth = atan2(r.x, r.z) + yaw
        let a: Float = asin(min(Float(1), max(Float(-1), r.y / d))) + pitch
        let elevation: Float = max(-1.55, min(1.55, a))
        eye = aim + Point(sin(azimuth) * cos(elevation), sin(elevation), cos(azimuth) * cos(elevation)) * d
    }

    /// Back away gradually on tall viewfinders and allow some headroom
    /// on wide displays. Maintain deliberate cropping on the macro lenses.
    public func fitting(aspect: Float) -> Camera {
        guard aspect > 0, aspect.isFinite else { return self }
        var result = self
        let d = distance(aim, eye)
        if aspect >= 1 {
            guard aspect > 1.5, d > 275 else { return self }
            let delta = (d - focalMM) * (min(3, aspect) / 1.5 - 1) * 0.78
            result.eye -= forward * delta
            result.focusMM = focus + delta
            return result
        }
        let factor: Float = d > 340 ? 0.66 : (d > 260 ? 0.76 : 0.9)
        let step = (d - focalMM) * (1 / max(0.35, aspect) - 1) * factor
        result.eye -= forward * step
        result.focusMM = focus + step
        if d > 260 && -forward.y < 0.41 {
            result.orbit(yaw: 0, pitch: min(0.097, 1 - aspect))
        }
        return result
    }
}

extension Camera {
    /// Test trajectory shared by the device timing run and the reconstruction lab.
    public func inspectionOrbit(frame: Int, count: Int) -> Camera {
        var result = self
        let phase = Float(frame) / Float(max(count - 1, 1))
        result.orbit(yaw: 0.42 * sin(phase * 2 * Float.pi), pitch: 0.056 * sin(phase * 4 * Float.pi))
        return result
    }
}
