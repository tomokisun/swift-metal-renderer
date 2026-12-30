public struct RenderShortcuts: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32

    public static let gatheredHalo = Self(rawValue: 1 << 0)
    public static let all: Self = [.gatheredHalo]

    public init(rawValue: UInt32) { self.rawValue = rawValue }
}
