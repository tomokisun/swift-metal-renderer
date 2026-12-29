import Argent
import simd
import Foundation

/// A single-stroke engraving alphabet. The pen moves on a 7 by 10 unit grid.
/// Each pair of digits is an XY coordinate, with the origin on the baseline.
/// No font, raster masks or artwork are loaded at runtime.
private let pen: [Character: String] = [
    "A": "003960 1353", "B": "00094968665505 055563614000",
    "C": "67592908020110205062", "D": "00093968624100",
    "E": "69090060 0555", "F": "000969 0555", "G": "675929080201102050626434",
    "H": "0009 0565 6069", "I": "0009", "J": "1969625140201102",
    "K": "0009 6903 2560", "L": "090060", "M": "0009336960",
    "N": "00096069", "O": "29495867625140201102071829", "P": "00094968655404",
    "Q": "29495867625140201102071829 3360", "R": "00094968564404 3460",
    "S": "6758492918071625445362615040201001", "T": "0969 3930",
    "U": "09021120506169", "V": "093069", "W": "0910365069",
    "X": "0960 0069", "Y": "093469 3430", "Z": "09690060",
    "0": "29495867625140201102071829", "1": "173930 1050",
    "2": "0718294958665543020060", "3": "0819294958665535 3545636150201001",
    "4": "50590363", "5": "690805153545636150301001",
    "6": "584929080201102050616354342404", "7": "096920",
    "8": "354556685949291807162535 35251402011020506163544535",
    "9": "1140516268592918060514445566",
    "-": "0565", "/": "0069", ".": "0010", ":": "0605 0201", "+": "0565 3832",
    "°": "28394846352628", "'": "0906", "=": "0757 0353",
    "f": "5839281810 0555", "m": "0005 0415253430 3445556460",
    "x": "0560 0065", "o": "154554514010011415",
    "∞": "041625436154665746342112010416",
]

private func glyphWidth(_ c: Character) -> Float {
    switch c {
    case "I", "'", ".", ":": 1.2
    case " ": 3.2
    case "1": 4.9
    case "M", "W", "m": 6.8
    default: 6
    }
}

private func paths(_ c: Character) -> [[UV]] {
    func ellipse(_ center: UV, _ half: UV, _ start: Float = 0, _ end: Float = 360) -> [UV] {
        (0...28).map { i in center + polar(rad(start + Float(i) / 28 * (end - start))) * half }
    }
    func curve(_ p0: UV, _ p1: UV, _ p2: UV, _ p3: UV) -> [UV] {
        var points = [UV]()
        for i in 0...10 {
            let t = Float(i) * 0.1, u = 1 - t
            let left = p0 * (u * u * u) + p1 * (3 * u * u * t)
            let right = p3 * (t * t * t) + p2 * (3 * u * t * t)
            points.append(left + right)
        }
        return points
    }
    switch c {
    case "A": return [[[0, 0], [3, 9]], [[3, 9], [6, 0]], [[1, 3], [5, 3]]]
    case "N": return [[[0, 0], [0, 9]], [[0, 9], [6, 0]], [[6, 0], [6, 9]]]
    case "O": return [ellipse([3, 4.5], [3, 4.5])]
    case "0": return [ellipse([3, 4.5], [2.82, 4.5])]
    case "8": return [ellipse([3, 6.93], [2.53, 2.08]), ellipse([3, 2.39], [2.89, 2.39])]
    case "6":
        return [ellipse([3, 2.65], [2.76, 2.65]), curve([0.24, 2.65], [0, 8.4], [2.91, 10.18], [5.36, 8.5])]
    case "9":
        return [ellipse([3, 6.38], [2.76, 2.62]), curve([5.76, 6.38], [6, 0.6], [3.09, -1.18], [0.64, 0.5])]
    case "4": return [[[4.42, 0], [4.42, 9]], [[4.42, 9], [0, 2.86], [6, 2.86]]]
    case "C": return [ellipse([3, 4.5], [3, 4.5], 42, 318)]
    case "G": return [ellipse([3, 4.5], [3, 4.5], 42, 349), [[5.9, 3.66], [5.9, 4.45], [3.26, 4.45]]]
    case "R", "P":
        let bowl =
            [UV(0, 9), UV(3.43, 9)] + curve([3.43, 9], [6.83, 9], [6.83, 4.29], [3.43, 4.29]).dropFirst() + [
                UV(0, 4.29)
            ]
        var result: [[UV]] = [[[0, 0], [0, 9]], Array(bowl)]
        if c == "R" { result.append([[3.24, 4.29], [6, 0]]) }
        return result
    case "S":
        let a = curve([5.7, 8.22], [3.41, 10.06], [0.12, 8.9], [0.19, 6.87])
        let b = curve([0.19, 6.87], [0.16, 3.71], [5.92, 5.25], [5.87, 2.07])
        let d = curve([5.87, 2.07], [5.84, -0.2], [2.11, -0.79], [0.16, 0.92])
        return [a + Array(b.dropFirst()) + Array(d.dropFirst())]
    case "f":
        return [
            curve([5.15, 8.82], [2.79, 9.57], [1.46, 9.14], [1.46, 6.11]) + [UV(1.46, 0)],
            [[0, 5.31], [4.31, 5.31]],
        ]
    case "°": return [ellipse([2.82, 7.42], [1.47, 1.49])]
    case "∞":
        return [
            (0...40).map { i in
                let a = Float(i) * 2 * π / 40
                return UV(3 + 3.76 * sin(a), 4.5 + 1.91 * sin(a * 2))
            }
        ]
    default: break
    }
    guard let definition = pen[c] else { return [] }
    return definition.split(separator: " ").map { tokens in
        let values = tokens.compactMap(\.wholeNumberValue)
        let p = stride(from: 0, to: values.count - 1, by: 2).map { i in UV(Float(values[i]), Float(values[i + 1])) }
        if !"O0QGS869Co".contains(c) || p.count < 4 { return p }
        let closed = p.first == p.last
        var q = [UV]()
        for i in 0..<(p.count - 1) {
            q += [p[i] * 0.76 + p[i + 1] * 0.24, p[i] * 0.24 + p[i + 1] * 0.76]
        }
        if closed { q.append(q[0]) } else { q.insert(p[0], at: 0); q.append(p.last!) }
        return q
    }
}

extension Fabricator {
    /// Places pigmented lines as real geometry. The XY mapper also supports
    /// arced markings on a flange and text wrapped around a cylinder.
    func stroke(_ paths: [[UV]], width: Float, _ s: ID, point: (UV) -> Corner) {
        var mesh = Patch()
        let r = width * 0.5
        for sequence in paths where sequence.count >= 2 {
            var previous = 0
            for i in sequence.indices {
                let center = sequence[i]
                var a = center - sequence[max(i - 1, 0)]
                var b = sequence[min(i + 1, sequence.count - 1)] - center
                if length_squared(a) < 1e-10 { a = b }
                if length_squared(b) < 1e-10 { b = a }
                if length_squared(a) < 1e-10 { continue }
                a = normalize(a); b = normalize(b)
                let direction = length_squared(a + b) < 0.0001 ? a : normalize(a + b)
                let side = UV(-direction.y, direction.x) * (r / max(0.62, dot(a, direction)))
                var p = center
                if i == 0 { p -= a * r * 0.65 }
                if i == sequence.count - 1 { p += a * r * 0.65 }
                let k = mesh.index
                mesh.points.append(point(p - side))
                mesh.points.append(point(p + side))
                if i > 0 && k >= 2 { mesh.quad(previous, k, k + 1, previous + 1) }
                previous = k
            }
        }
        mesh.add(to: &stage, as: s)
    }

    func lines(_ f: Frame, _ curves: [[UV]], thickness: Float, _ s: ID) {
        stroke(curves, width: thickness, s) { p in Corner(f.point(V(p, 0)), f.z, p) }
    }

    func type(
        _ text: String, _ f: Frame, size: Float, _ s: ID, weight: Float = 0.1, tracking: Float = 0.28,
        width: Float = 1,
        italic: Float = 0, arc: Float = 0, barrel: Float = 0, raised: ((UV) -> Float)? = nil
    ) {
        let units = size / 9
        let space = tracking * size
        let length = text.reduce(Float.zero) { $0 + glyphWidth($1) * units * width + space } - space
        var penX = -0.5 * length
        var strokes = [[UV]]()
        for c in text {
            for path in paths(c) {
                strokes.append(
                    path.map { v in
                        UV(penX + (v.x * width + (v.y - 4.5) * italic) * units, v.y * units - size * 0.5)
                    })
            }
            penX += glyphWidth(c) * units * width + space
        }
        if barrel > 0 || raised != nil {
            // Maintain clearance on a curved printing cylinder. Straight
            // chords on long stems would otherwise sink below the paper.
            strokes = strokes.map { path in
                var dense = [UV]()
                for (a, b) in zip(path, path.dropFirst()) {
                    let count = max(1, Int(ceil((raised == nil ? abs(a.x - b.x) : distance(a, b)) / 0.33)))
                    for i in 0..<count { dense.append(a + (b - a) * (Float(i) / Float(count))) }
                }
                if let last = path.last { dense.append(last) }
                return dense
            }
        }
        stroke(strokes, width: weight * size, s) { v in
            if arc != 0 {
                let a = v.x / arc
                let r = arc + v.y
                let p = UV(r * sin(a), r * cos(a) - arc)
                return Corner(f.point(V(p, 0)), f.z, p)
            }
            if barrel > 0 {
                let a = v.x / barrel
                let p = V(barrel * sin(a), v.y, barrel * (cos(a) - 1))
                return Corner(f.point(p), f.vector([sin(a), 0, cos(a)]), v)
            }
            return Corner(f.point(V(v, raised?(v) ?? 0)), f.z, v)
        }
    }

    func ticks(
        _ f: Frame, radius: Float, count: Int, length: Float, width: Float, material id: ID,
        major: Int = 5, phase: Float = 0
    ) {
        var strokes = [[UV]]()
        for i in 0..<count {
            let t = Float(i) * 2 * π / Float(count) + phase
            let axis = polar(t)
            let h: Float = i.isMultiple(of: major) ? length : length * 0.53
            strokes.append([axis * radius, axis * (radius - h)])
        }
        lines(f, strokes, thickness: width, id)
    }
}
