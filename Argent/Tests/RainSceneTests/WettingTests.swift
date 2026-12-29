import Foundation
import Testing
import simd
@testable import RainScene

struct WettingTests {
    @Test(arguments: [36.0, 43, 58, 71])
    func equilibrium(_ theta: Double) {
        let cap = Meniscus(degrees: theta)
        #expect(abs(cap.cap(0).height - tan(.pi / 360 * theta)) < 1e-9)
        #expect(cap.cap(1).height == 0)
        #expect(cap.correction(1).height == 0)
        #expect(cap.correction(0).height == 0)
        #expect(cap.correction(0.47).height < 0)
        // For a pinned disk the top and bottom height corrections must cancel.
        for row in 1...99 {
            let q = Double(row) / 100
            let h = cap.cap(q).height
            let top = cap.surface(q, vertical: 2.1, bond: 0.8)
            let bottom = cap.surface(q, vertical: -2.1, bond: 0.8)
            #expect(top.height > 0 && bottom.height > 0)
            #expect(bottom.height > top.height)
            #expect(abs(top.height + bottom.height - 2 * h) < 1e-14)
            let h1 = cap.surface(q + 1e-6, vertical: 2.1, bond: 0.8)
            let h2 = cap.surface(q - 1e-6, vertical: 2.1, bond: 0.8)
            #expect(abs((h1.height - h2.height) * 5e5 - top.radial) < 0.000005)
            let up = cap.surface(q, vertical: 2.1 + 1e-6, bond: 0.8)
            let down = cap.surface(q, vertical: 2.1 - 1e-6, bond: 0.8)
            #expect(abs((up.height - down.height) * 5e5 / q - top.transverse) < 1e-6)
        }
    }

    @Test func smallSlopeLimit() {
        // With negligible base slope the linearized Laplacian has a closed form.
        let profile = Meniscus(degrees: 0.01, count: 192)
        var worst: Double = 0
        for i in 1..<192 {
            let q = Double(i) / 192
            worst = max(worst, abs(profile.correction(q).height + q * (1 - q * q) / 8))
        }
        #expect(worst < 0.000005)
    }

    @Test(arguments: [UInt64(52), 861, 3223, 7245])
    func powerDiagramCoverage(_ seed: UInt64) {
        let field = RainField(seed: seed, density: 0.74, lite: false)
        var area = 0.0, leastMargin = Double.infinity
        var largestAngle = 0.0
        for (i, d) in field.drops.enumerated() {
            let poly = field.polygon(for: i)
            for j in poly.indices {
                let a = poly[j], b = poly[(j + 1) % poly.count]
                let twice = cross2(a, b)
                area += 0.5 * twice
                if length(b - a) > 1e-8 { leastMargin = min(leastMargin, twice / length(b - a) - d.bound) }
                largestAngle = max(largestAngle, atan2(twice, dot(a, b)))
            }
        }
        let edge = RainField.edge
        #expect(abs(area - 4 * edge.x * edge.y) < 1e-5)
        #expect(leastMargin > 0)
        #expect(largestAngle < .pi)
    }

    @Test func numericTangentAndBound() {
        let beads = RainField(seed: 4218, density: 1.5, lite: true).drops
        var error = 0.0, margin = Double.infinity, determinant = Double.infinity
        for d in beads {
            for i in 0..<52 {
                let a = Double.pi * 2 * Double(i) / 52
                let (v, tangent) = d.footprint(a)
                let h: Double = 1e-5
                let difference = (d.footprint(a + h).p - d.footprint(a - h).p) / (2 * h)
                error = max(error, length(difference - tangent))
                determinant = min(determinant, cross2(v, tangent))
                margin = min(margin, d.bound - d.radius * length(v))
            }
        }
        #expect(error < 1e-7)
        #expect(determinant > 0)
        #expect(margin > 0)
    }
    @Test func fixedGeometryAndClearPane() throws {
        let dry = try RainScene(density: 0)
        try dry.scene.validate()
        #expect(dry.drops == 0)
        for w in Weather.allCases {
            let example = try RainScene(weather: w, seed: 73, density: 1.94, lite: true, disperse: true)
            try example.camera.validate()
            try example.scene.validate()
            #expect(example.scene.panels.count <= 16)
            #expect(example.drops > 5000)
            #expect(example.scene.triangleCount > dry.scene.triangleCount)
        }
        #expect(throws: (any Error).self) { try RainScene(density: -1) }
    }
}
