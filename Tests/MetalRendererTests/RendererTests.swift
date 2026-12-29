import CoreGraphics
import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer
import LandscapeScenes

private struct Image {
    let pixels: [UInt8]
    let width: Int

    init(_ cgImage: CGImage) throws {
        let data = try #require(cgImage.dataProvider?.data)
        pixels = Array(data as Data)
        width = cgImage.width
        #expect(pixels.count == cgImage.width * cgImage.height * 4)
    }

    subscript(_ x: Int, _ y: Int) -> SIMD3<Int> {
        let i = (x + y * width) * 4
        return SIMD3(Int(pixels[i + 2]), Int(pixels[i + 1]), Int(pixels[i]))
    }
}

struct RendererTests {
    @Test func validatesInputBeforeSubmittingToMetal() throws {
        let renderer = try Renderer(quality: .fast)
        var mesh = Mesh.box()
        mesh.vertices[0].position.x = .infinity
        #expect(throws: RenderError.invalidMesh) { try renderer.makeModel(mesh: mesh) }
        #expect(throws: RenderError.invalidInstance) { try renderer.makeModel(mesh: .box(), instances: []) }
        #expect(throws: RenderError.invalidInstance) {
            try renderer.makeModel(mesh: .box(), instances: [Instance(scale: [1, 0, 1])])
        }
        let camera = Camera(position: [0, 0, 3], target: .zero)
        #expect(throws: RenderError.invalidResource) {
            try renderer.snapshot(Scene(), camera: camera, width: -1, height: 1)
        }
        let bad = try renderer.device.texture("Bad format", .rgba16Float, 16, 16)
        #expect(throws: RenderError.invalidResource) {
            try renderer.render(Scene(), camera: camera, time: 0, to: bad)
        }
    }

    @Test func depthOcclusionColorAndInstances() throws {
        let renderer = try Renderer(quality: .fast)
        let red = try renderer.makeModel(mesh: .box(), material: Material(color: [0.8, 0.012, 0.008]))
        let back = try renderer.makeModel(
            mesh: .box(), material: Material(color: [0.01, 0.05, 0.92]),
            instances: [Instance(position: [0, 0, -2], scale: [4, 4, 0.5])])
        let camera = Camera(position: [0, 0, 4], target: .zero)
        func render(_ models: [Model]) throws -> Image {
            try Image(renderer.snapshot(Scene(models: models), camera: camera, width: 128, height: 128))
        }
        let first = try render([red, back])
        let second = try render([back, red])
        #expect(first[64, 64].x > first[64, 64].z * 2)
        #expect(first[32, 64].z > first[32, 64].x * 2)
        #expect(first.pixels == second.pixels)
        var shifted = red
        shifted.transform.position = [1, 0, 0]
        let translated = try render([shifted, back])
        #expect(translated[64, 64].z > translated[64, 64].x * 2)
        #expect(translated[96, 64].x > translated[96, 64].z * 2)

        let batch = try renderer.makeModel(
            mesh: .sphere(segments: 24, rings: 12),
            instances: [
                Instance(position: [-0.9, 0, 0], scale: [0.54, 0.7, 0.6], tint: [1, 0.01, 0.01]),
                Instance(position: [0.9, 0, 0], scale: [0.54, 0.7, 0.6], tint: [0.01, 1, 0.01]),
            ])
        let pair = try render([batch])
        #expect(batch.instanceCount == 2)
        #expect(pair[33, 64].x > pair[33, 64].y * 2)
        #expect(pair[95, 64].y > pair[95, 64].x * 2)
    }

    @Test func changingViewAndResolutionProducesValidFrames() throws {
        let renderer = try Renderer(quality: .fast)
        let box = try renderer.makeModel(mesh: .box())
        let scene = Scene(models: [box])
        let camera = Camera(position: [0, 0, 3], target: .zero)
        var outputs = Set<Data>()
        for mode in RenderMode.allCases {
            renderer.mode = mode
            let image = try Image(renderer.snapshot(scene, camera: camera, width: 89, height: 47))
            outputs.insert(Data(image.pixels))
            if mode == .normals {
                #expect(image[44, 23].z > 245)
                #expect(image[44, 23].x < 200)
            }
        }
        #expect(outputs.count == RenderMode.allCases.count)
        renderer.quality = .balanced
        let small = try renderer.snapshot(scene, camera: camera, width: 1, height: 1)
        #expect(small.width == 1)
    }

    @Test func allLandscapesRenderAndAnimatedFramesAdvance() throws {
        let renderer = try Renderer(quality: .fast)
        var outputs = Set<Data>()
        for choice in Landscape.allCases {
            try autoreleasepool {
                var world = try choice.makeWorld(using: renderer.loader, quality: .fast)
                let scene = world.scene
                #expect(scene.models.isEmpty == false)
                let frame = try Image(renderer.snapshot(scene, camera: world.camera, width: 256, height: 144))
                let bytes = frame.pixels
                #expect(bytes.enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 255 })
                let reds = stride(from: 2, to: bytes.count, by: 4).map { bytes[$0] }
                let lo = try #require(reds.min()), hi = try #require(reds.max())
                #expect(Int(hi) - Int(lo) > 55)
                outputs.insert(Data(bytes))
                if choice != .gravel {
                    let next = try Image(
                        renderer.snapshot(
                            world.scene(at: 4), camera: world.camera, time: 4, width: 256, height: 144))
                    #expect(next.pixels != bytes)
                }
            }
        }
        #expect(outputs.count == Landscape.allCases.count)
    }
}
