import Testing
@testable import Argent

@Test func gateDimensions() throws {
    let c = Camera(eye: [0, 0, 350], aim: [0, 0, 0], focalMM: 50)
    try c.validate()
    #expect(abs(c.projectedSize(at: 350, aspect: 1.5).x - 216) < 1e-4)
}

@Test func sensorTopUsesUp() throws {
    let c = Camera(eye: [43, 67, 250], aim: [4, 6, 2])
    let lens = LensState(c, size: RenderSize(1800, 1200))
    #expect(lens.v.y > 0)
    #expect(c.ray(through: [0.5, 0], aspect: 1.5).y > c.forward.y)
    #expect(MemoryLayout<GPUVertex>.stride == 48)
    #expect(MemoryLayout<ViewUniforms>.stride == 352)
}
