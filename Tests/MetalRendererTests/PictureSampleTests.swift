import MetalRenderer
import Testing
import simd

struct PictureSampleTests {
    private static let counts = [2, 3, 4, 7, 8, 16, 24, 32, 64].map { SampleCount($0)! }

    @Test func onlyOneToSixtyFourSamplesCanBeAskedFor() {
        #expect((-3...100).filter { SampleCount($0) != nil } == Array(1...64))
        #expect(SampleCount(16) == .sixteen)
        #expect(SampleCount.one < .sixteen && .sixteen < .most)
        #expect(SampleCount.most.value == 64)
    }

    @Test func aSingleSampleSitsInTheMiddle() {
        let samples = SampleCount.one.samples
        #expect(samples.count == 1)
        #expect(samples[0].shutter == 0)
        #expect(samples[0].pixel == .zero && samples[0].lens == .zero && samples[0].sun == .zero)
    }

    @Test(arguments: counts) func theSamplesCoverThePixelTheShutterTheLensAndTheSun(count: SampleCount) {
        let samples = count.samples, share = 1 / Float(count.value)
        #expect(samples.map(\.index) == Array(0..<count.value))
        #expect(samples.allSatisfy { $0.count == count })
        for (index, sample) in samples.enumerated() {
            #expect(abs(sample.shutter - ((Float(index) + 0.5) * share - 0.5)) < 1e-6)
            #expect(abs(sample.pixel).max() < 0.75)
            #expect(length(sample.lens) < 1.3 && length(sample.sun) < 1.3)
        }
        for place in [\PictureSample.pixel, \.lens, \.sun] {
            #expect(length(samples.reduce(.zero) { $0 + $1[keyPath: place] } * share) < 1e-5)
        }
    }

    @Test func theSamplesAreTheSameEveryTime() {
        #expect(SampleCount.most.samples == SampleCount.most.samples)
        #expect(Set(SampleCount.most.samples.map(\.pixel)).count == 64)
    }

    @Test(arguments: [16, 64]) func anEdgeAnywhereAcrossThePixelIsCoveredEvenly(count: Int) throws {
        let samples = try #require(SampleCount(count)).samples
        for angle in stride(from: Float(0), to: 2 * .pi, by: 0.1) {
            let across = SIMD2(cos(angle), sin(angle))
            let covered = samples.count { dot($0.pixel, across) > 0 }
            #expect(abs(Float(covered) / Float(count) - 0.5) < (count == 16 ? 0.13 : 0.05))
        }
    }

    @Test func theSunMovesWithinItsDisc() {
        let sun = Sun(azimuth: 200, elevation: 37, angularRadius: 0.5)
        let moved = SampleCount.most.samples.map { $0.sunlight(from: sun) }
        let angles = moved.map { acos(min(1, dot($0.direction, sun.direction))) * 180 / .pi }
        #expect(angles.max()! < 0.65 && angles.max()! > 0.4)
        let middle = moved.reduce(SIMD3<Float>.zero) { $0 + $1.direction } / 64
        #expect(distance(normalize(middle), sun.direction) < 1e-4)
        #expect(SampleCount.one.samples[0].sunlight(from: sun).direction == sun.direction)
        #expect(moved.allSatisfy { $0.shadowRadius == sun.shadowRadius && $0.intensity == sun.intensity })
    }
}
