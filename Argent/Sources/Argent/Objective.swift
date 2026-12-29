import Foundation
import simd

/// A centered optical system, listed from detector towards scene. Each radius
/// is signed. A positive radius places the sphere center towards the scene.
/// Thickness is the axial spacing *after* this interface in millimeters.
public struct OpticalSurface: Sendable, Equatable {
    public let radius: Float
    public let spacing: Float
    public let clearRadius: Float
    public let index: Float
    public let abbe: Float

    public init(radius: Float, spacing: Float, clearRadius: Float, index: Float = 1, abbe: Float = 0) {
        self.radius = radius
        self.spacing = spacing
        self.clearRadius = clearRadius
        self.index = index
        self.abbe = abbe
    }

    var curvature: Float { radius == 0 ? 0 : 1 / radius }

    func sag(at r: Float) -> Float {
        let k = curvature
        return k * r * r / (1 + sqrt(max(0, 1 - k * k * r * r)))
    }
}

/// A sequence of spherical interfaces, including one plane aperture in air.
/// First-order ray transfer sets focus; the actual exposure traces Snell rays.
public struct Objective: Equatable, Sendable {
    public let surfaces: [OpticalSurface]
    public let stopIndex: Int
    public let focalLength: Float
    public let minimumFStop: Float
    let toStop: Quad
    let toScene: Quad
    let lastVertex: Float
    let pupilScale: Float
    let data: [Face]

    struct Face: Equatable, Sendable {
        var geometry: Quad
        var medium: Quad
    }

    public init(surfaces: [OpticalSurface], stopIndex: Int) throws {
        guard (3...48).contains(surfaces.count), stopIndex > 0, stopIndex < surfaces.count - 1,
            surfaces[stopIndex].radius == 0, surfaces[stopIndex].index == 1,
            surfaces[stopIndex - 1].index == 1, surfaces.last?.index == 1, surfaces.last?.spacing == 0
        else {
            throw ArgentError.invalid("レンズの界面の数、絞り、両端の媒質")
        }
        self.surfaces = surfaces
        self.stopIndex = stopIndex
        var transfer = SIMD4<Double>(1, 0, 0, 1)
        var entrance = transfer
        var previous: Double = 1
        var z: Float = 0
        var table = [Face]()
        for (i, face) in surfaces.enumerated() {
            guard [face.radius, face.clearRadius, face.spacing, face.index, face.abbe].allSatisfy(\.isFinite),
                face.clearRadius > 0, face.radius == 0 || face.clearRadius < abs(face.radius),
                face.spacing >= 0, i == surfaces.count - 1 || face.spacing > 0,
                face.index >= 1, face.index == 1 || face.abbe > 0
            else {
                throw ArgentError.invalid("レンズの曲率、口径、厚さまたは分散")
            }
            if i > 0 {
                let last = surfaces[i - 1]
                let height = min(last.clearRadius, face.clearRadius)
                guard last.spacing + face.sag(at: height) - last.sag(at: height) > 0.00001 else {
                    throw ArgentError.invalid("レンズ面の重なり")
                }
            }
            let n = Double(face.index)
            let power = (n - previous) * Double(face.curvature)
            // Matrix rows map (height, reduced slope n·theta) at the vertex.
            transfer.z -= power * transfer.x
            transfer.w -= power * transfer.y
            if i == stopIndex { entrance = transfer }
            transfer.x += Double(face.spacing) / n * transfer.z
            transfer.y += Double(face.spacing) / n * transfer.w
            previous = n
            let dispersion: Float = face.index > 1 ? (face.index - 1) / face.abbe : 0
            table.append(
                Face(
                    geometry: [z, face.curvature, face.clearRadius, 0],
                    medium: [face.index, dispersion, 0, 0]))
            z += face.spacing
        }
        toScene = Quad(transfer)
        toStop = Quad(entrance)
        focalLength = -1 / toScene.z
        lastVertex = (toScene.x - 1) / toScene.z
        pupilScale = toStop.x * toScene.w - toStop.y * toScene.z
        minimumFStop = focalLength * pupilScale / (2 * surfaces[stopIndex].clearRadius)
        guard focalLength.isFinite, focalLength > 0, lastVertex.isFinite,
            minimumFStop.isFinite, minimumFStop > 0, z.isFinite
        else {
            throw ArgentError.invalid("正の焦点距離を持つレンズを指定してください。")
        }
        data = table
    }

    /// Returns the distance from the detector to the first vertex for this
    /// focus. Focus is measured from the scene-side principal plane.
    public func sensorDistance(focalMM: Float, focusMM: Float) throws -> Float {
        let scale = focalMM / focalLength
        let distance = focusMM / scale - lastVertex
        let back = -(toScene.y + distance * toScene.w) / (toScene.x + distance * toScene.z)
        let length = scale * back
        guard scale.isFinite, scale > 0, focusMM > focalMM, distance > 0, length > 0, length.isFinite,
            (toStop.x * back + toStop.y) > 0
        else { throw ArgentError.invalid("レンズの合焦距離") }
        return length
    }

    func parameters(_ pose: Camera) throws -> Quad {
        let scale = pose.focalMM / focalLength
        let distance = try sensorDistance(focalMM: pose.focalMM, focusMM: pose.focus) / scale
        guard pose.fStop >= minimumFStop else { throw ArgentError.invalid("レンズの開放 F 値を超えています。") }
        return [distance, toStop.x * distance + toStop.y, 0.5 * focalLength * pupilScale / pose.fStop, scale]
    }

    /// Original, numerically fitted prescriptions. A change of focal
    /// length scales the whole prescription, including its image circle.
    public static let standard: Objective = design([
        [36.1502805, 7.9062877, 14.9, 1.8193783, 50.8452795],
        [180.591782, 0.2326177, 14.4, 1, 0],
        [17.561971, 3.5342643, 12.86, 1.8876511, 41.0990706],
        [27.4637207, 1.0362062, 12.41, 1.5854079, 22],
        [12.0217252, 11.3136797, 9.86, 1, 0],
        [0, 4.2812491, 6.89, 1, 0],
        [-16.3551673, 1.0362062, 8.28, 1.5704218, 25.8690325],
        [-200.1941953, 3.5306996, 10.14, 1.7009493, 36.0029765],
        [-23.5021762, 3.7007364, 10.56, 1, 0],
        [-41.2254444, 2.3274363, 12.09, 1.8499995, 38],
        [-27.2973906, 0, 12.77, 1, 0],
    ])

    public static let macro: Objective = design([
        [32.6532745, 8.5625502, 15.5, 1.8225043, 50.3682945],
        [110.734215, 0.2559808, 14.28, 1, 0],
        [16.1622148, 3.2307056, 12.34, 1.8833569, 41.6743197],
        [26.0434696, 0.9826207, 11.94, 1.5858209, 22.0000024],
        [11.0184024, 10.728602, 9.04, 1, 0],
        [0, 4.5086718, 5.57, 1, 0],
        [-15.1089701, 0.9826257, 8.11, 1.5392163, 33.6872278],
        [-6308.9889892, 3.4062695, 10.12, 1.6485945, 45.5527923],
        [-21.136903, 3.3596280, 10.61, 1, 0],
        [-38.7324293, 2.2258714, 12.71, 1.6790939, 39.1399046],
        [-24.7309655, 0, 13.07, 1, 0],
    ])

    /// Eight elements, fourteen spherical interfaces and an internal
    /// stop. Fitted for a 36 × 24 mm gate at a nominal focal length of 24 mm.
    public static let wide: Objective = design(
        [
            [-42.6860085, 3.669245, 11.6832, 1.8599981, 45.0559092],
            [-116.0198168, 0.1112701, 10.7568, 1, 0],
            [14.004547, 2.8697787, 8.736, 1.7462394, 61.3226146],
            [72.7824932, 0.1070659, 8.5104, 1, 0],
            [6.0169433, 0.9059422, 5.0592, 1.6210911, 61.5088024],
            [5.8417695, 0.4241457, 4.5456, 1.5805215, 23.299474],
            [4.8627325, 3.3147256, 3.9984, 1, 0],
            [0, 2.9482456, 1.94736, 1, 0],
            [-5.1588434, 0.4241457, 4.0032, 1.5774266, 24.0576098],
            [-8.3010444, 0.9059525, 4.968, 1.6902263, 61.1913095],
            [-6.8375344, 0.4414348, 5.2128, 1, 0],
            [-20.5382034, 2.8999338, 7.4832, 1.5771682, 64.9691651],
            [-9.2649189, 0.1286726, 7.6848, 1, 0],
            [37.8640144, 6.019401, 12.4848, 1.718959, 65.2784611],
            [37.033728, 0, 13.6464, 1, 0],
        ], stop: 7)

    private static func design(_ rows: [[Float]], stop: Int = 5) -> Objective {
        let faces = rows.map {
            OpticalSurface(radius: $0[0], spacing: $0[1], clearRadius: $0[2], index: $0[3], abbe: $0[4])
        }
        do { return try Objective(surfaces: faces, stopIndex: stop) } catch {
            preconditionFailure("Invalid built-in prescription: \(error)")
        }
    }
}

extension Camera {
    /// A first-order surrogate while manipulating a compound lens. Move the
    /// pupil to its paraxial image, keeping the same focus-plane field and
    /// entrance aperture. Refinement after the gesture uses the full ray path.
    public func viewfinder() -> Camera {
        guard let objective else { return self }
        var quick = self
        quick.objective = nil
        let scale = focalMM / objective.focalLength
        let g = objective.toScene, h = objective.toStop
        let separation = (g.y * h.x - g.x * h.y) / objective.pupilScale
        let shift = (objective.lastVertex - separation) * scale
        let ratio = (focus - shift) / focus
        guard shift.isFinite, ratio > 0.01, shift < distance(eye, aim) - 0.01 else { return quick }
        quick.eye += forward * shift
        quick.focusMM = focus - shift
        quick.focalMM = focalMM * ratio
        quick.fStop = fStop * ratio
        quick.distortion = 0
        return quick
    }
}
