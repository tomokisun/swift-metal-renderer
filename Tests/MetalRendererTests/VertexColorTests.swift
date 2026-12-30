import Foundation
import Metal
import Testing
import simd
import MetalRenderer

struct VertexColorTests {
    let renderer: Renderer
    let camera = Camera(position: [0, 0, 4], target: .zero)

    init() throws { renderer = try Renderer(quality: .fast) }

    private func image(_ models: [Model]) throws -> [UInt8] {
        let image = try renderer.snapshot(Scene(models: models), camera: camera, width: 128, height: 128)
        return Array(try #require(image.dataProvider?.data) as Data)
    }

    @Test func whiteColorsLeaveEveryPixelUnchanged() throws {
        let plain = try renderer.makeModel(mesh: .box(), material: Material(color: [0.5, 0.4, 0.2]))
        var colored = plain
        colored.vertexColors = try renderer.loader.makeVertexColors(Array(repeating: [255, 255, 255, 0], count: 24))
        #expect(try image([plain]) == image([colored]))
    }

    @Test func eachVertexMultipliesTheMaterialColor() throws {
        let mesh = Mesh.box()
        var model = try renderer.makeModel(mesh: mesh)
        model.vertexColors = try renderer.loader.makeVertexColors(
            mesh.vertices.map { $0.position.x < 0 ? [240, 10, 10, 255] : [10, 10, 240, 255] })
        let pixels = try image([model])
        func pixel(_ x: Int) -> (blue: UInt8, red: UInt8) {
            let i = (64 * 128 + x) * 4
            return (pixels[i], pixels[i + 2])
        }
        #expect(pixel(48).red > pixel(48).blue)
        #expect(pixel(80).blue > pixel(80).red)
    }

    @Test func plainModelsKeepTheirPixelsWhenDrawnAfterColoredOnes() throws {
        let plain = try renderer.makeModel(mesh: .box(), material: Material(color: [0.5, 0.4, 0.2]))
        var hidden = try renderer.makeModel(mesh: .box(size: [0.5, 0.5, 0.5]))
        let without = try image([hidden, plain])
        hidden.vertexColors = try renderer.loader.makeVertexColors(Array(repeating: [9, 9, 9, 0], count: 24))
        #expect(try image([hidden, plain]) == without)
    }

    @Test func colorsWrittenIntoABufferLookLikeTheSameColorsGivenAsAList() throws {
        let colors = Mesh.box().vertices.map { vertex -> SIMD4<UInt8> in
            vertex.position.x < 0 ? [240, 10, 10, 255] : [10, 10, 240, 255]
        }
        let buffer = try #require(
            renderer.device.makeBuffer(length: colors.count * 4, options: .storageModeShared))
        var model = try renderer.makeModel(mesh: .box())
        model.vertexColors = try renderer.loader.makeVertexColors(in: buffer, count: colors.count)
        buffer.contents().copyMemory(from: colors, byteCount: buffer.length)
        let written = try image([model])
        model.vertexColors = try renderer.loader.makeVertexColors(colors)
        #expect(try image([model]) == written)
        #expect(throws: RenderError.invalidResource) {
            try renderer.loader.makeVertexColors(in: buffer, count: colors.count + 1)
        }
    }

    @Test func rejectsTooFewColorsAndRayTracing() throws {
        var model = try renderer.makeModel(mesh: .box())
        model.vertexColors = try renderer.loader.makeVertexColors([[1, 2, 3, 4]])
        #expect(throws: RenderError.invalidResource) { try image([model]) }
        model.vertexColors = try renderer.loader.makeVertexColors(Array(repeating: [9, 9, 9, 0], count: 24))
        guard renderer.supportsPathTracing else { return }
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(Scene(models: [model]), camera: camera, width: 64, height: 64)
        }
        guard renderer.supportsLiveTracing else { return }
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makeLiveTracer(Scene(models: [model]), camera: camera, width: 128, height: 128)
        }
        let colors = model.vertexColors
        model.vertexColors = nil
        let live = try renderer.makeLiveTracer(Scene(models: [model]), camera: camera, width: 128, height: 128)
        model.vertexColors = colors
        let target = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: 128, height: 128, mipmapped: false)
        target.usage = .renderTarget
        let output = try #require(renderer.device.makeTexture(descriptor: target))
        #expect(throws: RenderError.invalidTrace) {
            try live.render(Scene(models: [model]), camera: camera, time: 0, to: output)
        }
    }
}
