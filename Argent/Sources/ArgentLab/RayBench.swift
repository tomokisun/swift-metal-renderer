import Argent
import Foundation
import simd

// Independent double-precision reference. Use a sphere-center intersection
// and finite differences here; the Metal tracer uses implicit curvature and
// analytic propagation of the pupil Jacobian.
private typealias Vec = SIMD3<Double>
private typealias XY = SIMD2<Double>

private struct Path {
    var points: [Vec]
    let direction: Vec

    func at(z: Double) -> Vec {
        guard let p = points.last else { return .zero }
        return p + direction * ((z - p.z) / direction.z)
    }
}

private struct System {
    let faces: [OpticalSurface]
    let axis: [Double]
    let stop: Int
    let sensor: Double
    let focus: Double
    let f: Double
    let A, B: Double
    let projection: Double
    let rearDistance: Double
    let radius: Double

    init(_ objective: Objective, distance: Float, aperture: Double) throws {
        faces = objective.surfaces
        stop = objective.stopIndex
        f = Double(objective.focalLength)
        focus = Double(distance)
        sensor = Double(try objective.sensorDistance(focalMM: objective.focalLength, focusMM: distance))
        radius = Double(faces[stop].clearRadius) * Double(objective.minimumFStop) / aperture
        var transform = SIMD4<Double>(1, 0, 0, 1)
        var before = transform
        var index = 1.0
        var positions = [0.0]
        for (i, face) in faces.enumerated() {
            let n = Double(face.index)
            let delta = face.radius == 0 ? 0 : (n - index) / Double(face.radius)
            let t = Double(face.spacing)
            transform.z -= delta * transform.x
            transform.w -= delta * transform.y
            if i == stop { before = transform }
            transform.x += t * transform.z / n
            transform.y += t * transform.w / n
            if i + 1 < faces.count { positions.append(positions[i] + t) }
            index = n
        }
        A = before.x
        B = before.y + before.x * sensor
        axis = positions
        rearDistance = (transform.x - 1) / transform.z
        projection = positions[positions.count - 1] + focus - rearDistance
    }

    private func cross(_ start: Vec, slope: XY, lambda: Double, to limit: Int, clip: Bool) -> Path? {
        var points = [start]
        var p = start
        var direction = normalize(Vec(slope, 1))
        var index = 1.0
        let ratio =
            (1 / (lambda * lambda) - 1 / (587.56 * 587.56)) / (1 / (486.13 * 486.13) - 1 / (656.27 * 656.27))
        for i in 0...limit {
            let r = Double(faces[i].radius)
            let center = Vec(0, 0, axis[i] + r)
            let distance: Double
            if r == 0 {
                distance = (axis[i] - p.z) / direction.z
            } else {
                let delta = p - center
                let b = dot(delta, direction)
                let discriminant = b * b + r * r - dot(delta, delta)
                guard discriminant > 0 else { return nil }
                distance = -b - copysign(sqrt(discriminant), r)
            }
            guard distance > -0.00001 else { return nil }
            p += direction * distance
            if clip && hypot(p.x, p.y) > Double(faces[i].clearRadius) + 1e-5 { return nil }
            points.append(p)
            let normal = r == 0 ? Vec(0, 0, -1) : (p - center) / r
            var n = Double(faces[i].index)
            if n > 1 { n += (n - 1) * ratio / Double(faces[i].abbe) }
            let eta = index / n
            let tangent = eta * (direction - normal * dot(normal, direction))
            let radial = 1 - dot(tangent, tangent)
            guard radial > 0 else { return nil }
            direction = tangent - normal * sqrt(radial)
            guard direction.z > 0 else { return nil }
            index = n
        }
        return Path(points: points, direction: direction)
    }

    func shoot(height: Double, stopPoint: XY, lambda: Double) -> Path? {
        let start = Vec(height, 0, -sensor)
        var slope = (stopPoint - XY(A * height, 0)) / B
        let eps = 0.000001
        func position(_ s: XY) -> XY? {
            guard let p = cross(start, slope: s, lambda: lambda, to: stop, clip: false)?.points.last else {
                return nil
            }
            return XY(p.x, p.y)
        }
        for _ in 0..<8 {
            guard let target = position(slope) else { return nil }
            let residual = stopPoint - target
            if length(residual) < 1e-7 {
                return cross(start, slope: slope, lambda: lambda, to: faces.count - 1, clip: true)
            }
            guard let a = position(slope + XY(eps, 0)), let b = position(slope + XY(0, eps)) else { return nil }
            let matrix = simd_double2x2(columns: ((a - target) / eps, (b - target) / eps))
            guard abs(matrix.determinant) > 1e-8 else { return nil }
            slope += matrix.inverse * residual
        }
        return nil
    }

    func spots(height: Double) -> (coverage: Double, rms: Double, distortion: Double) {
        var rays = [XY]()
        let rings = 10
        let samples = 27
        let waves = [459.0, 495, 537, 579, 621, 663]
        for ring in 0..<rings {
            let r = radius * sqrt((Double(ring) + 0.5) / Double(rings))
            for j in 0..<samples {
                let t = (Double(j) + Double(ring) * 0.381966011) * 9 / Double(samples)
                let angle = 2 * Double.pi / 9
                let a = floor(t) * angle
                let q = t - floor(t)
                let pupil = r * ((1 - q) * XY(cos(a), sin(a)) + q * XY(cos(a + angle), sin(a + angle)))
                for wl in waves {
                    guard let path = shoot(height: height, stopPoint: pupil, lambda: wl) else { continue }
                    let point = path.at(z: projection)
                    rays.append(XY(point.x, point.y) / (1 - focus / f))
                }
            }
        }
        if rays.isEmpty { return (0, .nan, .nan) }
        let centroid = rays.reduce(.zero, +) / Double(rays.count)
        let variance = rays.reduce(0) { $0 + length_squared($1 - centroid) } / Double(rays.count)
        let coverage = Double(rays.count) / Double(rings * samples * waves.count)
        let distortion = height > 0 ? 100 * (centroid.x / height - 1) : 0
        return (coverage, 1000 * sqrt(variance), distortion)
    }
}

func opticalSpots(_ folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var rows = ["lens,focalMM,fStop,focusMM,detectorMM,fieldFraction,passedFraction,spotRMSum,distortionPercent"]
    var drawings = [String]()
    let profiles: [(String, Objective, Double)] = [
        ("Wide", .wide, 4.5), ("Standard", .standard, 2.8), ("Macro", .macro, 3.5),
    ]
    for (name, design, opening) in profiles {
        for stop in [opening, 5.6, 11] {
            let system = try System(design, distance: 8 * design.focalLength, aperture: stop)
            if stop == opening { drawings.append(diagram(system, name, opening, drawings.count)) }
            for field in [0.0, 0.5, 0.8, 1] {
                let result = system.spots(height: hypot(18, 12) * field)
                guard result.rms.isFinite, result.distortion.isFinite else {
                    throw ArgentError.invalid("No pupil coverage")
                }
                let list = [
                    system.f, stop, system.focus, system.sensor, field, result.coverage, result.rms,
                    result.distortion,
                ]
                rows.append(([name] + list.map { String(format: "%.6f", $0) }).joined(separator: ","))
            }
        }
    }
    try (rows.joined(separator: "\n") + "\n").write(
        to: folder.appending(path: "Spots.csv"), atomically: true, encoding: .utf8)
    let document = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1120 1020" width="1120" height="1020" aria-label="Lens ray paths">
        <rect width="1120" height="1020" fill="#121719"/>
        <g font-family="Helvetica,Arial,sans-serif">
        <text x="38" y="44" fill="#f1e9dd" font-size="20" letter-spacing="4">ARGENT</text>
        <text x="198" y="44" fill="#9eb3b5" font-size="16">MERIDIONAL RAYS   /   550 nm</text>
        <text x="881" y="44" fill="#9eb3b5" font-size="16">Detector → Scene</text>
        \(drawings.joined(separator:"\n"))
        <g font-size="15" fill="#adbfbd">
        <text x="38" y="988">Sensor height</text>
        <text x="208" y="988" fill="#f4bf77">0 mm</text>
        <text x="320" y="988" fill="#77dcc5">8 mm</text>
        <text x="428" y="988" fill="#9daeff">14 mm</text>
        <text x="648" y="988">Scale varies by prescription.   Focus at 8 × f</text>
        </g></g></svg>
        """
    try document.write(to: folder.appending(path: "Objectives.svg"), atomically: true, encoding: .utf8)
    print("\(rows.count-1) spot measurements")
}

private func diagram(_ lens: System, _ name: String, _ opening: Double, _ row: Int) -> String {
    let pitch = 290
    let midpoint = 215 + row * pitch
    let bottom = Double(midpoint)
    let zoom = min(
        725 / (lens.sensor + (lens.axis.last ?? 0) + 10),
        124 / max(17, lens.faces.map { Double($0.clearRadius) }.max() ?? 20))
    let first = 349 + lens.sensor * zoom
    func pixel(_ z: Double, _ x: Double) -> String {
        String(format: "%.3f,%.3f", first + zoom * z, bottom - zoom * x)
    }
    func surface(_ i: Int, _ height: Double) -> String {
        let r = Double(lens.faces[i].radius)
        let sag = r == 0 ? 0 : r - copysign(sqrt(max(0, r * r - height * height)), r)
        return pixel(lens.axis[i] + sag, height)
    }
    var g = [
        "<path d='M38 \(midpoint-143) H1082' stroke='#36434a'/>",
        "<text x='38' y='\(midpoint-34)' fill='#fff7ec' font-size='25'>\(name)</text>",
        "<text x='38' y='\(midpoint+4)' fill='#e1ba84' font-size='18'>\(Int(lens.f.rounded())) mm  ·  f/\(opening)</text>",
        "<text x='38' y='\(midpoint+39)' fill='#9db1b5' font-size='15'>\(lens.faces.count-1) refracting surfaces</text>",
        "<path d='M328 \(midpoint) H1085' stroke='#516268' stroke-dasharray='3 6'/>",
        "<path d='M\(pixel(-lens.sensor,16)) L\(pixel(-lens.sensor,-16))' stroke='#bcc6ca' stroke-width='4'/>",
    ]
    for i in 0..<(lens.faces.count - 1) where lens.faces[i].index > 1 {
        let h = Double(min(lens.faces[i].clearRadius, lens.faces[i + 1].clearRadius))
        let values = (0...64).map { h * (Double($0) / 32 - 1) }
        let left = values.map { surface(i, $0) }
        let right = values.reversed().map { surface(i + 1, $0) }
        let opacity = String(format: "%.3f", (Double(lens.faces[i].index) - 1) * 0.39)
        g.append(
            "<polygon points='\((left+right).joined(separator:" "))' stroke='#7797ad' fill='#b2d7eb' fill-opacity='\(opacity)'/>"
        )
    }
    g.append(
        "<path d='M\(pixel(lens.axis[lens.stop],lens.radius)) v-22 M\(pixel(lens.axis[lens.stop],-lens.radius)) v22' stroke='#ded5bd' stroke-width='4'/>"
    )
    for (h, tint) in [(0.0, "#f4bf77"), (8.0, "#77dcc5"), (14.0, "#9daeff")] {
        for y in [-0.87, -0.43, 0, 0.43, 0.87] {
            guard let ray = lens.shoot(height: h, stopPoint: XY(y * lens.radius, 0), lambda: 550) else { continue }
            var points = ray.points.map { pixel($0.z, $0.x) }
            let end = ray.at(z: (lens.axis.last ?? 0) + 10)
            points.append(pixel(end.z, end.x))
            g.append(
                "<polyline points='\(points.joined(separator:" "))' stroke='\(tint)' stroke-width='1.1' opacity='0.84' fill='none'/>"
            )
        }
    }
    return g.joined(separator: "\n")
}
