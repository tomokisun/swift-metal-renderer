import Metal
import simd

public struct Fur {
    public struct Sheen: Hashable, Sendable {
        public static let limit = 12

        public var rootRoughness: Float
        public var tipRoughness: Float
        public var rootShift: Float
        public var tipShift: Float
        public var lift: Float
        public var pigment: Float
        public var whiteShare: Float

        public init(
            rootRoughness: Float, tipRoughness: Float, rootShift: Float, tipShift: Float, lift: Float,
            pigment: Float, whiteShare: Float
        ) {
            self.rootRoughness = rootRoughness
            self.tipRoughness = tipRoughness
            self.rootShift = rootShift
            self.tipShift = tipShift
            self.lift = lift
            self.pigment = pigment
            self.whiteShare = whiteShare
        }
    }

    public var flow: MTLTexture
    public var sheen: Sheen

    public init(flow: MTLTexture, sheen: Sheen) {
        self.flow = flow
        self.sheen = sheen
    }
}

extension Fur.Sheen {
    var isValid: Bool {
        [rootRoughness, tipRoughness].allSatisfy { $0.isFinite && $0 > 0 }
            && [rootShift, tipShift, lift].allSatisfy { (0..<45).contains($0) }
            && pigment.isFinite && pigment >= 0 && (0...1).contains(whiteShare)
    }
}

struct FurRecord {
    private static let shortest: Float = 0.005
    private static let longest: Float = 0.015

    let lobes, fibers: V4

    init(_ sheen: Fur.Sheen) {
        func slope(_ degrees: Float) -> Float { tan(degrees * .pi / 180) }
        let rise = sin(sheen.lift * .pi / 180)
        lobes = [
            sheen.rootRoughness, sheen.tipRoughness, slope(-sheen.rootShift - sheen.lift),
            slope(sheen.tipShift - sheen.lift),
        ]
        fibers = [sheen.pigment, sheen.whiteShare, Self.shortest * rise, Self.longest * rise]
    }
}

struct FurRack {
    private(set) var records: [FurRecord] = []
    private var places: [Fur.Sheen: UInt32] = [:]

    init(_ scene: Scene) {
        for case let sheen? in scene.models.lazy.filter(\.isVisible).map(\.material.fur?.sheen)
        where places[sheen] == nil {
            places[sheen] = UInt32(records.count)
            records.append(FurRecord(sheen))
        }
    }

    func place(of fur: Fur) -> UInt32 { places[fur.sheen]! }

    func bind(to encoder: MTLRenderCommandEncoder, index: Int) {
        records.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: index) }
    }
}
