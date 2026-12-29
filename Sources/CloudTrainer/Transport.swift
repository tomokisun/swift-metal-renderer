import Foundation
import MetalRenderer
import simd

struct Batch {
    let records: [CloudRecord]
    let validation: Bool
}

func sampleLight(_ renderer: Renderer, small: Bool, testOnly: Bool) throws -> [Batch] {
    let points = small ? 512 : 4096
    let count = small ? 6 : 48
    var batches = [Batch]()
    for i in 0..<(count + (small ? 2 : 6)) {
        let heldOut = i >= count
        if testOnly && !heldOut { continue }
        let seed = UInt32(i * 109 + 37037)
        let deck = i % 3 == 2
        let density: Float = [0.72, 1.1, 1.48, 0.94, 1.69][i % 5]
        let cover: Float = [0.29, 0.45, 0.6, 0.36, 0.54, 0.72, 0.64][(i * 3) % 7]
        let layer = CloudLayer(
            base: 1000, thickness: 1500, coverage: deck ? min(0.95, cover + 0.24) : cover,
            density: density, cellFrequency: deck ? 2.05 : 1,
            shape: deck ? .stratiform : .cumulus, seed: seed)
        let angle: Float = heldOut ? [5.4, 19, 8.7, 41, 63, 27][i - count] : [3, 9, 17, 29, 44, 58, 75][i % 7]
        let sun = Sun(azimuth: Float((i * 47) % 360), elevation: angle)
        let paths = small ? 64 : (heldOut ? 4096 : 1024)
        let start = Date()
        let records = try renderer.sampleScattering(
            layer: layer, sun: sun, points: points, paths: paths, seed: seed)
        let usable = records.filter { $0.position.w > 0.01 && $0.target.x.isFinite && $0.target.y.isFinite }
        let mean = usable.reduce(SIMD4<Float>.zero) { $0 + $1.target } / Float(usable.count)
        print(
            String(
                format: "Field %02d (%@)  %d × %d  mean %.3f %.3f  SE %.4f %.4f  %.2f s",
                i, heldOut ? "validation" : "training", usable.count, paths, mean.x, mean.y, sqrt(mean.z),
                sqrt(mean.w),
                Date().timeIntervalSince(start)))
        batches.append(Batch(records: usable, validation: heldOut))
    }
    return batches
}
