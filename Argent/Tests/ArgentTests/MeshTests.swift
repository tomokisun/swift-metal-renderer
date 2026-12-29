import Foundation
import simd
import Testing
@testable import Argent

struct MeshTests {
    @Test func checkedInputPreservesTheSceneOnFailure() throws {
        let a = Corner([0, 0, 0], [0, 0, 1])
        #expect(throws: ArgentError.self) { try Mesh(vertices: [a], indices: [1, 2, 0]) }
        #expect(throws: ArgentError.self) { try Mesh(vertices: [a], indices: [0, 0, 0]) }
        #expect(throws: ArgentError.self) { try Mesh(vertices: [a], indices: []) }
        #expect(throws: ArgentError.self) { try Mesh.sphere(radius: -1) }
        #expect(throws: ArgentError.self) { try Mesh.box(size: [4, 4, 4], bevel: 2) }
        var stage = Stage()
        let material = stage.register(Substance(.plain, .one))
        let mesh = try Mesh.box(size: [5, 5, 5])
        #expect(throws: ArgentError.self) { try stage.place(mesh, surface: material, scale: [1, 0, 1]) }
        #expect(throws: ArgentError.self) {
            try stage.place(mesh, surface: material, at: [0, Float.greatestFiniteMagnitude, 0])
        }
        #expect(stage.vertexCount == 0)
        #expect(stage.triangleCount == 0)
    }

    @Test(arguments: [4, 9, 32, 127])
    func sphereWindingAndNormals(segments: Int) throws {
        let ball = try Mesh.sphere(radius: 22, segments: segments)
        #expect(ball.triangleCount == 2 * segments * (segments / 2 - 1))
        #expect(ball.vertices.allSatisfy { abs(length($0.point) - 22) < 0.00001 })
        var stage = Stage()
        let glass = stage.register(Substance(.glass, .one))
        try stage.place(
            ball, surface: glass, at: [10, 6, 2], rotation: simd_quatf(angle: 0.84, axis: [0, 1, 0]),
            scale: [-1, 2, 0.8])
        try requireWinding(stage)
    }

    @Test(arguments: [Float(0), 0.5, 3.7])
    func bevelRespectsEnvelope(radius: Float) throws {
        let size: Point = [19, 15, 8]
        let shape = try Mesh.box(size: size, bevel: radius)
        #expect(shape.vertices.allSatisfy { (simd_abs($0.point) - size * 0.5).max() < 0.00001 })
        if radius == 0 { #expect(shape.triangleCount == 12) }
        var stage = Stage()
        let metal = stage.register(Substance(.turned, .one, metal: 1))
        try stage.place(shape, surface: metal)
        try stage.place(.plane(width: 100, depth: 100), surface: metal, at: [0, -7.5, 0])
        try requireWinding(stage)
    }

    private func requireWinding(_ stage: Stage) throws {
        try stage.validate()
        var minimum: Float = 1
        for k in stride(from: 0, to: stage.indices.count, by: 3) {
            let a = stage.vertices[Int(stage.indices[k])]
            let b = stage.vertices[Int(stage.indices[k + 1])]
            let c = stage.vertices[Int(stage.indices[k + 2])]
            let expected = normalize(a.normal + b.normal + c.normal)
            let geometric = normalize(cross(b.position - a.position, c.position - a.position))
            minimum = min(minimum, dot(expected, geometric))
        }
        #expect(minimum > 0)
    }
}
