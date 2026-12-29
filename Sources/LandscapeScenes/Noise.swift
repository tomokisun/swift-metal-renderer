import Foundation
import simd

typealias V2 = SIMD2<Float>
typealias V3 = SIMD3<Float>

/// Deterministic sampling keeps layouts identical across app launches and offline frames.
struct Seed {
    var state: UInt64

    init(_ value: UInt64) { state = value }

    mutating func sample(_ min: Float = 0, _ max: Float = 1) -> Float {
        state &+= 0x9E3779B97F4A7C15
        var x = state
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        let t = Float((x ^ (x >> 31)) >> 40) / 16_777_216
        return min + (max - min) * t
    }
}

func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = max(0, min(1, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
}

func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

enum Noise {
    static func lattice(_ x: Int, _ y: Int) -> Float {
        var h = UInt32(truncatingIfNeeded: x) &* 1597334677 ^ UInt32(truncatingIfNeeded: y) &* 3812015801
        h ^= h >> 16
        h &*= 0x7feb352d
        h ^= h >> 15
        h &*= 0x846ca68b
        h ^= h >> 16
        return Float(h >> 8) * (1 / 8_388_608) - 1
    }

    static func value(_ p: V2) -> Float {
        let x = Int(floor(p.x)), y = Int(floor(p.y))
        let s = p - V2(Float(x), Float(y))
        let f = s * s * (3 - 2 * s)
        return mix(
            mix(lattice(x, y), lattice(x + 1, y), f.x),
            mix(lattice(x, y + 1), lattice(x + 1, y + 1), f.x), f.y)
    }

    static func rotated(_ p: V2) -> V2 {
        V2(0.8 * p.x - 0.6 * p.y, 0.6 * p.x + 0.8 * p.y)
    }

    static func fractal(_ v: V2, octaves: Int = 5) -> Float {
        var p = v, sum: Float = 0, amplitude: Float = 0.54
        for _ in 0..<octaves {
            sum += amplitude * value(p)
            amplitude *= 0.51
            p = rotated(p) * 2.04 + V2(13.1, 7.7)
        }
        return sum
    }
}
