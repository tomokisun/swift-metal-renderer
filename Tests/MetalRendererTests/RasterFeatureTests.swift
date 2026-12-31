import Foundation
import Testing

@testable import MetalRenderer

struct RasterFeatureTests {
    private let features: [String: RasterFeatures] = [
        "occluders": .occluders, "filteredReflections": .filteredReflections, "defocus": .defocus,
        "blurredShadows": .blurredShadows, "shadedLamps": .shadedLamps, "parallelProjection": .parallelProjection,
        "plate": .plate, "stillShadows": .stillShadows, "transmission": .transmission,
        "skylightField": .skylightField, "fur": .fur, "gatheredHalo": .gatheredHalo,
        "coarseOcclusion": .coarseOcclusion, "tiledOccluders": .tiledOccluders, "decidedShadows": .decidedShadows,
        "matte": .matte, "sharpenedTextures": .sharpenedTextures, "gathered": .gathered, "veiled": .veiled,
        "daylight": .daylight, "halfPrint": .halfPrint, "plainSurface": .plainSurface,
    ]

    @Test func everyFeatureHasABitOfItsOwn() {
        #expect(features.values.allSatisfy { $0.rawValue.nonzeroBitCount == 1 })
        #expect(Set(features.values).count == features.count)
    }

    @Test func theShadersReadTheBitsThatTheRendererSets() throws {
        let package = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../..")
        let shared = try String(
            contentsOf: package.appending(path: "Sources/MetalRenderer/Shaders/Shared.h"), encoding: .utf8)
        let constants = shared.matches(of: /constant uint (\w+)Feature = 1u << (\d+);/)
        #expect(constants.count > 10)
        for constant in constants {
            let bit = try #require(UInt32(constant.2))
            #expect(features[String(constant.1)]?.rawValue == 1 << bit, "\(constant.1)")
        }
    }
}
