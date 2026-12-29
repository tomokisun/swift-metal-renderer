import Foundation
import simd

/// Smooth, deterministic variation anchored in an object's local millimeter space.
func tissueNoise(_ p: V) -> Float {
    let base = V(floor(p.x), floor(p.y), floor(p.z))
    let f = p - base
    let t = f * f * (3 - 2 * f)
    let i = Int32(base.x), j = Int32(base.y), k = Int32(base.z)
    func node(_ a: Int32, _ b: Int32, _ c: Int32) -> Float {
        var u = UInt32(bitPattern: a) &* 0xd168aaad
        u ^= UInt32(bitPattern: b) &* 0xaf446a83
        u ^= UInt32(bitPattern: c) &* 0x9e3779b9
        u = (u ^ (u >> 16)) &* 0x7feb352d
        u = (u ^ (u >> 15)) &* 0x846ca68b
        u ^= u >> 16
        return Float(u >> 8) * (1 / 16777216) - 0.5
    }
    func layer(_ c: Int32) -> Float {
        let a = node(i, j, c), b = node(i + 1, j, c)
        let d = node(i, j + 1, c), e = node(i + 1, j + 1, c)
        let q = a + (b - a) * t.x
        return q + (d + (e - d) * t.x - q) * t.y
    }
    let lo = layer(k)
    return lo + (layer(k + 1) - lo) * t.z
}
