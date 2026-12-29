import Foundation
import simd

/// A stream-power erosion pass for height-field meshes. The simulation runs at creation time.
public struct TerrainErosion: Sendable {
    /// The number of drainage and relaxation passes.
    public var iterations: Int
    /// The rate of valley incision relative to the local cell size.
    public var incision: Float
    /// The critical slope (rise over run) above which rock debris slides downhill.
    public var talus: Float

    /// Creates a slope-dependent erosion model.
    public init(iterations: Int = 3, incision: Float = 0.72, talus: Float = 1.95) {
        self.iterations = iterations
        self.incision = incision
        self.talus = talus
    }

    // Route flow in descending elevation order, split across downhill neighbors
    // rather than the steepest grid axis. All displacements use the previous
    // height field so the traversal order cannot introduce a directional tilt.
    func apply(to vertices: inout [Vertex], columns: Int, rows: Int) {
        guard iterations > 0, columns >= 3, rows >= 3 else { return }
        let stride = columns + 1
        let offsets = [-stride - 1, -stride, -stride + 1, -1, 1, stride - 1, stride, stride + 1]
        var y = vertices.map(\.position.y)
        var order = (1..<rows).flatMap { j in (1..<columns).map { j * stride + $0 } }
        var area = Array(repeating: Float.zero, count: vertices.count)
        var weights = SIMD8<Float>.zero
        var lengths = SIMD8<Float>.zero
        var gradient = SIMD8<Float>.zero
        let defaultSpacing = (vertices[columns].position.x - vertices[0].position.x) / Float(columns)
        for _ in 0..<iterations {
            order.sort { y[$0] > y[$1] }
            var next = y
            for i in order {
                let p = vertices[i].position
                let cell =
                    0.5 * (vertices[i + 1].position.x - vertices[i - 1].position.x)
                    * 0.5 * (vertices[i + stride].position.z - vertices[i - stride].position.z)
                area[i] += cell
                var peak: Float = 0
                var average: Float = 0
                for k in 0..<8 {
                    let j = i + offsets[k]
                    let q = vertices[j].position
                    let run = max(1e-5, length(SIMD2<Float>(q.x - p.x, q.z - p.z)))
                    let slope = max(0, (y[i] - y[j]) / run)
                    peak = max(peak, slope)
                    gradient[k] = slope
                    lengths[k] = run
                    average += y[j]
                }
                if peak > 1e-6 {
                    let ratio = gradient / peak
                    let square = ratio * ratio
                    weights = square * square * square
                    weights /= max(1e-8, weights.sum())
                    for k in 0..<8 { area[i + offsets[k]] += area[i] * weights[k] }
                    let spacing = sqrt(max(0, cell))
                    let cap = min(spacing, defaultSpacing * 0.72)
                    let drainage = max(0, area[i] / max(1e-8, cell) - 1)
                    let scour = log1p(drainage) * incision * 0.46
                    let erosion = min(1.25, scour) * min(1.3, peak) * cap
                    let slide = max(0, peak - max(talus, 0.05)) * lengths.min() * 0.26
                    next[i] -= erosion + slide
                }
                let convexity = average * 0.125 - y[i]
                next[i] += convexity * 0.09
                area[i] = 0
            }
            y = next
        }
        for i in vertices.indices { vertices[i].position.y = y[i] }
    }
}
