import Argent
import Foundation
import simd

/// Linearized Young–Laplace correction to a pinned spherical cap on a vertical pane.
/// In units of the contact radius use h(r,phi) = h0(r) + Bo g(r) sin(phi).
/// At first order the hydrostatic pressure changes the centroid but not volume.
struct Meniscus {
    let sine, cosine: Double
    private let values: [Double], slopes: [Double]

    init(degrees: Double, count: Int = 96) {
        let s = sin(degrees * .pi / 180)
        sine = s
        cosine = cos(degrees * .pi / 180)
        let step = 1 / Double(count)
        func radial(_ q: Double) -> Double {
            let c = sqrt(1 - s * s * q * q)
            return q * c * c * c / (step * step)
        }
        // Integrate the radial operator in flux form. The two coefficients
        // at a shared cell edge use the exact same radius.
        var upper = [Double](repeating: 0, count: count + 1), z = upper
        for i in 1..<count {
            let q = Double(i) * step
            let left = radial(q - step / 2)
            let right = radial(q + step / 2)
            let diagonal = -left - right - sqrt(1 - s * s * q * q) / q
            let pivot = diagonal - left * upper[i - 1]
            upper[i] = right / pivot
            z[i] = (q * q - left * z[i - 1]) / pivot
        }
        for i in (1..<count).reversed() { z[i] -= upper[i] * z[i + 1] }
        var gradient = z
        for i in 1..<count { gradient[i] = (z[i + 1] - z[i - 1]) / (2 * step) }
        gradient[0] = (4 * z[1] - z[2]) / (2 * step)
        gradient[count] = (z[count - 2] - 4 * z[count - 1]) / (2 * step)
        values = z
        slopes = gradient
    }

    func correction(_ q: Double) -> (height: Double, slope: Double) {
        let n = values.count - 1
        let k = min(Double(n), max(0, q * Double(n)))
        let lower = min(Int(k), n - 1), mix = k - Double(lower)
        let v0 = values[lower], v1 = values[lower + 1]
        let d0 = slopes[lower] / Double(n), d1 = slopes[lower + 1] / Double(n)
        let a = 2 * (v0 - v1) + d0 + d1
        let b = 3 * (v1 - v0) - 2 * d0 - d1
        let f = ((a * mix + b) * mix + d0) * mix + v0
        let d = (3 * a * mix + 2 * b) * mix + d0
        return (q == 1 ? 0 : f, d * Double(n))
    }

    /// The first-order solution can penetrate the pane near the receding
    /// edge of a large drop. Bound the fractional change with an odd function.
    /// Opposite azimuths then have the same mean height as the unperturbed
    /// circular cap. Return its analytic derivatives for optical normals.
    func surface(_ q: Double, vertical: Double, bond: Double) -> (
        height: Double, radial: Double, transverse: Double
    ) {
        let h0 = cap(q), delta = correction(q)
        let pressure = bond * vertical
        let ratio = h0.height > 1e-11 ? delta.height / h0.height : delta.slope / h0.slope
        let argument = pressure * ratio
        let t = tanh(argument)
        let slope = 1 - t * t
        let dr = h0.slope * (1 + t) + slope * (pressure * delta.slope - argument * h0.slope)
        let across = bond * slope * (q == 0 ? delta.slope : delta.height / q)
        return (h0.height * (1 + t), dr, across)
    }

    func cap(_ q: Double) -> (height: Double, slope: Double) {
        let projection = sqrt(1 - sine * sine * q * q)
        return (sine * (1 - q * q) / (projection + cosine), -sine * q / projection)
    }
}

struct Generator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func uniform() -> Double {
        state &+= 0x9e3779b97f4a7c15
        var word = state
        word = (word ^ (word >> 30)) &* 0xbf58476d1ce4e5b9
        word = (word ^ (word >> 27)) &* 0x94d049bb133111eb
        return Double((word ^ (word >> 31)) >> 11) * 0x1p-53
    }

    mutating func between(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * uniform() }
}

typealias XY = SIMD2<Double>

struct Bead {
    let center: XY
    let radius: Double
    let aspect, shear, taper, rough: Double
    let phase: XY
    let contact: Int
    let bound: Double
    var volume: Double?

    init(center: XY, radius: Double, running: Bool, random: inout Generator) {
        self.center = center
        self.radius = radius
        let amount = min(1, radius / 2.05)
        aspect = 1 + (running ? random.between(0.54, 1.04) : random.between(-0.08, 0.35)) * (0.22 + 0.78 * amount)
        shear = random.between(-0.149, 0.149)
        taper = random.between(0.008, 0.24) * amount + (running ? 0.146 : 0)
        rough = random.between(0.024, 0.151) * (running ? 1.1 : 1.0)
        phase = [random.between(0, 2 * Double.pi), random.between(0, 2 * Double.pi)]
        contact = Int(random.between(0, 36))
        // Conservative bound for power diagram cells, including pinning and shear.
        let span = max(aspect, 1 + taper) + abs(shear)
        bound = (span * (1 + rough) + 0.001) * radius
    }

    var bond: Double { min(0.8, pow(radius / 2.71, 2)) }

    /// This warped contact line models pinning on a dirty pane. The pressure
    /// solution is exact to first order on a circle, approximate on this outline.
    func footprint(_ phi: Double) -> (p: XY, tangent: XY) {
        let s = sin(phi), c = cos(phi)
        let a = phi * 3 + phase.x, b = phi * 5 + phase.y, f = phi * 9 + phase.y * 0.3
        let scale = 1 + rough * (0.57 * sin(a) + 0.31 * cos(b) + 0.12 * sin(f))
        let ds = rough * (1.71 * cos(a) - 1.55 * sin(b) + 1.08 * cos(f))
        let v = XY(c * (1 - taper * s) + shear * s, aspect * s)
        let derivative = XY(-s * (1 - taper * s) - taper * c * c + shear * c, aspect * c)
        return (v * scale, derivative * scale + v * ds)
    }
}
