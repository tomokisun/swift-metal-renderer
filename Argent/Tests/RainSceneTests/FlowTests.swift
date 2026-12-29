import Argent
import Foundation
import simd
import Testing
@testable import RainScene

@Suite(.serialized)
struct FlowTests {
    @Test func speedOfReleasedDrops() {
        for lane in Streamlet.lanes {
            #expect(lane.distance(at: lane.release) == 0)
            var previous: Double = 0
            for k in 1...240 {
                let speed = (lane.distance(at: Double(k) / 60) - lane.distance(at: Double(k - 1) / 60)) * 60
                #expect(speed >= previous - 1e-9)
                #expect(speed <= lane.terminal + 1e-9)
                previous = speed
            }
        }
    }

    @Test func fullRunConservesInventory() throws {
        let still = RainField(seed: 52, density: 1.56, lite: false)
        var initial: Double?
        var maximum: Double = 0
        for frame in 0...192 {
            let field = try still.moving(at: Double(frame) / 48)
            let amount = field.drops.compactMap(\.volume).reduce(0, +)
            if initial == nil { initial = amount }
            maximum = max(maximum, abs((initial ?? 0) - amount))
        }
        #expect(maximum < 1e-9)
    }
    @Test func geometryConservesVolume() throws {
        let base = RainField(seed: 97, density: 0.26, lite: true)
        for instant in [0, 0.3, 0.62, 1.35, 1.58, 1.77, 2.43, 2.89, 3.8, 4.0] {
            let field = try base.moving(at: instant)
            let expected = field.drops.compactMap(\.volume).reduce(0, +)
            var stage = Stage()
            let actual = glaze(field, scene: &stage, lite: true, disperse: false)
            try stage.validate()
            #expect(abs(actual / expected - 1) < 0.00001)
        }
    }
}
