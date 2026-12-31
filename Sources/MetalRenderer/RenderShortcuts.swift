public struct RenderShortcuts: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public static let gatheredHalo = Self(rawValue: 1 << 0)
    public static let coarseOcclusion = Self(rawValue: 1 << 1)
    public static let tiledOccluders = Self(rawValue: 1 << 2)
    public static let decidedShadows = Self(rawValue: 1 << 3)
    public static let sizedDefocus = Self(rawValue: 1 << 4)
    public static let halfPrecisionDaylight = Self(rawValue: 1 << 5)
    public static let halfPrecisionDefocus = Self(rawValue: 1 << 6)
    public static let halfPrecisionPrint = Self(rawValue: 1 << 7)
    public static let plainSurfaces = Self(rawValue: 1 << 8)
    public static let all: Self = [
        .gatheredHalo, .coarseOcclusion, .tiledOccluders, .decidedShadows, .sizedDefocus, .halfPrecisionDaylight,
        .halfPrecisionDefocus, .halfPrecisionPrint, .plainSurfaces,
    ]

    public init(rawValue: UInt32) { self.rawValue = rawValue }
}
