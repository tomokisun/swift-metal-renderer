import Foundation
import simd
import Testing
@testable import MetalRenderer
import LandscapeScenes

struct GeometryTests {
    @Test func metalRecordLayout() {
        #expect(MemoryLayout<Vertex>.stride == 48)
        #expect(MemoryLayout<Vertex>.offset(of: \.tangent) == 40)
        #expect(MemoryLayout<TraceObject>.stride == 176)
        #expect(MemoryLayout<Vertex>.offset(of: \.uv) == 32)
        #expect(MemoryLayout<Instance>.stride == 64)
        #expect(MemoryLayout<Instance>.offset(of: \.rotation) == 16)
        #expect(MemoryLayout<Instance>.offset(of: \.tint) == 48)
        #expect(MemoryLayout<DrawUniforms>.stride == 128)
        #expect(MemoryLayout<FrameUniforms>.stride == 400)
        #expect(MemoryLayout<OccluderRecord>.stride == 32)
        #expect(MemoryLayout<FrameUniforms>.offset(of: \.volume) == 336)
        #expect(MemoryLayout<FrameUniforms>.offset(of: \.options) == 256)
    }

    @Test func primitiveCountsAndOrientation() throws {
        let box = Mesh.box(size: [0.1, 2, 3])
        let sphere = Mesh.sphere(radius: 2, segments: 16, rings: 8)
        #expect(box.vertices.count == 24)
        #expect(box.indices.count == 36)
        #expect(sphere.vertices.count == 17 * 9)
        #expect(sphere.indices.count == 16 * 7 * 6)
        for mesh in [box, sphere] {
            try mesh.validateIndices()
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])]
                let b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                let n = cross(b.position - a.position, c.position - a.position)
                #expect(dot(n, a.normal) > 0)
                #expect(dot(n, a.position) > 0)
            }
        }
    }

    @Test func heightFieldComputesSlopesAndUVs() throws {
        var plane = Mesh.heightField(
            center: [10, -1], size: [8, 12], columns: 7, rows: 5,
            concentration: 3
        ) { x, z in x * 2 + z * 3 }
        #expect(plane.vertices.count == 48)
        #expect(plane.indices.count == 210)
        #expect(plane.vertices.first?.uv == .zero)
        #expect(plane.vertices.last?.uv == .one)
        let n = normalize(SIMD3<Float>(-2, 1, -3))
        #expect(plane.vertices.allSatisfy { distance($0.normal, n) < 0.00002 })
        try plane.recalculateNormals()
        #expect(plane.vertices.allSatisfy { distance($0.normal, n) < 0.00002 })
    }

    @Test(arguments: [[], [0, 1], [0, 1, 5], [0, 1, UInt32.max]])
    func rejectsInvalidIndices(indices: [UInt32]) {
        var mesh = Mesh(vertices: Array(Mesh.box().vertices.prefix(3)), indices: indices)
        #expect(throws: RenderError.invalidMesh) { try mesh.recalculateNormals() }
    }

    @Test(arguments: [0.46, 1.0, 1.78, 2.3] as [Float])
    func perspectiveInvertsForEveryAspect(aspect: Float) {
        let camera = Camera(position: [4, 2, 6], target: [-1, 1, -1], fieldOfView: 55, near: 0.2, far: 10000)
        let matrix = camera.viewProjection(aspectRatio: aspect)
        for d: Float in [0.2, 4, 1250, 10000] {
            let offset = camera.right * (aspect * camera.verticalSlope) + camera.up * camera.verticalSlope
            let world = camera.position + d * (camera.forward + offset)
            let clip = matrix * SIMD4(world, 1)
            let ndc = clip / clip.w
            #expect(abs(ndc.x - 1) < 0.0001)
            #expect(abs(ndc.y - 1) < 0.0001)
            #expect(ndc.z >= -0.00001 && ndc.z <= 1.00001)
            let recovered = camera.depthFactors.x / (ndc.z + camera.depthFactors.y)
            #expect(abs(recovered - d) / d < 0.0001)
            if d == camera.near { #expect(abs(ndc.z - 1) < 0.0001) }
            if d == camera.far { #expect(abs(ndc.z) < 0.00001) }
        }
    }

    @Test(arguments: [SIMD3<Float>.zero, [0, 1, 0], [0, -1, 0]])
    func stableBasisAtPoles(target: SIMD3<Float>) {
        let view = Camera(position: .zero, target: target)
        #expect(abs(dot(view.forward, view.right)) < 0.00001)
        #expect(abs(length(view.up) - 1) < 0.00001)
        #expect(distance(cross(view.forward, view.up), view.right) < 0.00001)
    }

    @Test func viewControlsPreserveTheAnchor() {
        let camera = Camera(position: [0, 3, 6], target: .zero, fieldOfView: 50)
        var orbit = Navigation(camera: camera, scene: .gravel)
        orbit.turn(horizontal: 0.2, vertical: 0.13)
        #expect(orbit.camera.target == camera.target)
        #expect(abs(length(orbit.camera.position) - length(camera.position)) < 0.0001)
        orbit.zoom(by: 100)
        #expect(orbit.camera.fieldOfView == 12)
        orbit.zoom(by: 0)
        #expect(orbit.camera.fieldOfView == 12)
        var look = Navigation(camera: camera, scene: .lagoon)
        look.turn(horizontal: 0.2, vertical: 0.13)
        #expect(look.camera.position == camera.position)
        let before = look.camera.forward
        look.move(right: 0.1, forward: 0.3)
        #expect(distance(before, look.camera.forward) < 0.00001)
        #expect(look.view(at: 1, moving: true).target != look.camera.target)
    }
}
