import Foundation
import simd

/// How many draws one picture is averaged from. A count outside 1 through 64 cannot be made.
public struct SampleCount: Hashable, Comparable, Sendable {
    /// The counts a picture can be averaged from.
    public static let range = 1...64
    /// One ordinary draw.
    public static let one = SampleCount(checked: 1)
    /// Enough to settle fine lines and soft edges.
    public static let sixteen = SampleCount(checked: 16)
    /// The largest count.
    public static let most = SampleCount(checked: range.upperBound)

    /// The number of draws.
    public let value: Int

    /// Returns nil when the value is outside `range`.
    public init?(_ value: Int) {
        guard Self.range.contains(value) else { return nil }
        self.value = value
    }

    private init(checked value: Int) { self.value = value }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.value < rhs.value }

    /// The samples in the order they are drawn. The same count always gives the same samples.
    public var samples: [PictureSample] {
        let pixels = ScrambledSequence.pixel.points(value).map { $0 - 0.5 }
        let lens = ScrambledSequence.lens.points(value).map(\.onDisc)
        let sun = ScrambledSequence.sun.points(value).map(\.onDisc)
        return zip(pixels.centered, zip(lens.centered, sun.centered)).enumerated().map { index, places in
            PictureSample(
                index: index, count: self, shutter: (Float(index) + 0.5) / Float(value) - 0.5,
                pixel: places.0, lens: places.1.0, sun: places.1.1)
        }
    }
}

/// Where one draw falls within a picture: when the shutter lets it in, and through which part of the pixel,
/// the lens and the sun's disc.
public struct PictureSample: Hashable, Sendable {
    /// The position in drawing order, from zero.
    public let index: Int
    /// The number of samples in the picture.
    public let count: SampleCount
    /// The time within the open shutter, from -0.5 as it opens to 0.5 as it closes.
    public let shutter: Float
    /// The offset from the pixel's center, in pixels.
    public let pixel: SIMD2<Float>
    /// The offset from the lens center, in aperture radii.
    public let lens: SIMD2<Float>
    /// The offset from the center of the sun's disc, in its radii.
    public let sun: SIMD2<Float>

    var isLast: Bool { index == count.value - 1 }

    /// The sun seen from this sample's point on its disc. `Sun.angularRadius` sets the size of the disc.
    public func sunlight(from center: Sun) -> Sun {
        guard sun != .zero else { return center }
        let axes = center.shadowAxes, reach = tan(center.angularRadius * .pi / 180)
        let toward = normalize(axes.columns.2 + reach * (axes.columns.0 * sun.x + axes.columns.1 * sun.y))
        var moved = center
        moved.elevation = asin(max(-1, min(1, toward.y))) * 180 / .pi
        moved.azimuth = atan2(toward.x, toward.z) * 180 / .pi
        return moved
    }
}

private struct ScrambledSequence {
    static let pixel = Self(seed: 174)
    static let lens = Self(seed: 120)
    static let sun = Self(seed: 141)

    let seed: UInt32

    func points(_ count: Int) -> [SIMD2<Float>] {
        (0..<UInt32(count)).map { index in
            let place = Self.scrambled(index, by: key(0))
            return SIMD2(
                Float(Self.scrambled(place.bitReversed, by: key(1)) >> 8),
                Float(Self.scrambled(Self.sobol(place), by: key(2)) >> 8)) / Float(1 << 24)
        }
    }

    private func key(_ axis: UInt32) -> UInt32 {
        var key = seed &* 0x9e37_79b9 &+ axis &* 0x85eb_ca6b
        key = (key ^ key >> 16) &* 0x7feb_352d
        key = (key ^ key >> 15) &* 0x846c_a68b
        return key ^ key >> 16
    }

    private static func sobol(_ index: UInt32) -> UInt32 {
        var result: UInt32 = 0, direction: UInt32 = 1 << 31, rest = index
        while rest != 0 {
            if rest & 1 == 1 { result ^= direction }
            rest >>= 1
            direction ^= direction >> 1
        }
        return result
    }

    private static func scrambled(_ value: UInt32, by key: UInt32) -> UInt32 {
        [0x6c50_b47c, 0xb82f_1e52, 0xc7af_e638, 0x8d22_f6e6].reduce(value.bitReversed &+ key) { bits, factor in
            bits ^ bits &* factor
        }.bitReversed
    }
}

extension UInt32 {
    fileprivate var bitReversed: UInt32 {
        (0..<32).reduce(0) { $0 | (self >> $1 & 1) << (31 - $1) }
    }
}

extension SIMD2<Float> {
    fileprivate var onDisc: Self {
        let place = 2 * self - 1
        guard place != .zero else { return .zero }
        let isWide = abs(place.x) > abs(place.y)
        let radius = isWide ? place.x : place.y
        let angle = isWide ? .pi / 4 * place.y / place.x : .pi / 2 - .pi / 4 * place.x / place.y
        return radius * SIMD2(cos(angle), sin(angle))
    }
}

extension [SIMD2<Float>] {
    fileprivate var centered: Self {
        let middle = reduce(.zero, +) / Float(count)
        return map { $0 - middle }
    }
}
