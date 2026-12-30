import simd

struct OccluderTiles {
    static let widestField = 32
    private static let largestTable = 4096 / MemoryLayout<UInt32>.stride - 4

    private let table: [UInt32]

    init(_ bodies: [Occluder], seenThrough projection: simd_float4x4, width: Int, height: Int) {
        var side = 32
        while Self.count(width, by: side) * Self.count(height, by: side) > Self.largestTable { side *= 2 }
        let columns = Self.count(width, by: side), rows = Self.count(height, by: side)
        var masks = [UInt32](repeating: 0, count: columns * rows)
        for (index, body) in bodies.enumerated() {
            let sphere = OccluderRecord(body, first: 0).sphere
            guard let area = Self.area(of: sphere, through: projection, over: SIMD2(Float(width), Float(height)))
            else { continue }
            let last = SIMD2(Float(columns - 1), Float(rows - 1))
            let low = simd_clamp(area.low / Float(side), .zero, last), high = simd_clamp(area.high / Float(side), .zero, last)
            for row in Int(low.y)...Int(high.y) {
                for column in Int(low.x)...Int(high.x) { masks[row * columns + column] |= 1 << UInt32(index) }
            }
        }
        table = [UInt32(side), UInt32(columns), UInt32(rows), 0] + masks
    }

    func withUnsafeBytes<Result>(_ use: (UnsafeRawBufferPointer) throws -> Result) rethrows -> Result {
        try table.withUnsafeBytes(use)
    }

    private static func count(_ pixels: Int, by side: Int) -> Int { (pixels + side - 1) / side }

    private static func area(
        of sphere: V4, through projection: simd_float4x4, over size: SIMD2<Float>
    ) -> (low: SIMD2<Float>, high: SIMD2<Float>)? {
        let radius = sphere.w.squareRoot()
        var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
        for corner in 0..<8 {
            let side = SIMD3<Float>(corner & 1 == 0 ? -1 : 1, corner & 2 == 0 ? -1 : 1, corner & 4 == 0 ? -1 : 1)
            let place = projection * V4(V3(sphere.x, sphere.y, sphere.z) + side * radius, 1)
            guard place.w > 1e-3 else { return (.zero, size) }
            let spot = (SIMD2(place.x, -place.y) / place.w * 0.5 + 0.5) * size
            low = simd_min(low, spot)
            high = simd_max(high, spot)
        }
        guard low.x < size.x, low.y < size.y, high.x > 0, high.y > 0 else { return nil }
        return (low - 1, high + 1)
    }
}
