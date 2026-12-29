import Foundation
import Metal
import Testing
import simd
import MetalRenderer

struct AlphaCutoutTests {
    let renderer: Renderer
    let card: Model
    let floor: Model
    let backdrop: Model

    init() throws {
        renderer = try Renderer(quality: .fast)
        let layout = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm_srgb, width: 64, height: 64, mipmapped: false)
        let texture = try #require(renderer.device.makeTexture(descriptor: layout))
        let texels = (0..<64 * 64).map { i -> SIMD4<UInt8> in i % 64 < 32 ? [220, 30, 20, 255] : [220, 30, 20, 0] }
        texture.replace(
            region: MTLRegionMake2D(0, 0, 64, 64), mipmapLevel: 0, withBytes: texels, bytesPerRow: 256)
        let mesh = Mesh(
            vertices: [
                Vertex([-1, 0, 0], normal: [0, 0, 1], uv: [0, 1]), Vertex([1, 0, 0], normal: [0, 0, 1], uv: [1, 1]),
                Vertex([1, 2, 0], normal: [0, 0, 1], uv: [1, 0]), Vertex([-1, 2, 0], normal: [0, 0, 1], uv: [0, 0]),
            ], indices: [0, 1, 2, 0, 2, 3])
        var card = try renderer.makeModel(mesh: mesh, material: Material(texture: texture))
        card.isDoubleSided = true
        self.card = card
        floor = try renderer.makeModel(
            mesh: .heightField(size: [12, 12], columns: 2, rows: 2) { _, _ in 0 })
        backdrop = try renderer.makeModel(
            mesh: .box(), material: Material(color: [0.02, 0.05, 0.9]),
            instances: [Instance(position: [0, 1, -3], scale: [12, 6, 0.2])])
    }

    private var cutCard: Model {
        var model = card
        model.material.alphaCutoff = 0.5
        return model
    }

    private func image(_ models: [Model], mode: RenderMode = .shaded, camera: Camera) throws -> [UInt8] {
        renderer.mode = mode
        let sun = Sun(azimuth: 0, elevation: 45, shadowRadius: 6)
        let image = try renderer.snapshot(Scene(models: models, sun: sun), camera: camera, width: 128, height: 128)
        return Array(try #require(image.dataProvider?.data) as Data)
    }

    private func pixel(_ pixels: [UInt8], _ x: Int, _ y: Int) -> (red: UInt8, blue: UInt8) {
        let i = (y * 128 + x) * 4
        return (pixels[i + 2], pixels[i])
    }

    @Test func transparentTexelsRevealTheModelBehind() throws {
        let camera = Camera(position: [0, 1, 4], target: [0, 1, 0])
        for models in [[backdrop, cutCard], [cutCard, backdrop]] {
            let pixels = try image(models, camera: camera)
            #expect(pixel(pixels, 48, 64).red > pixel(pixels, 48, 64).blue)
            #expect(pixel(pixels, 80, 64).blue > pixel(pixels, 80, 64).red)
        }
        let opaque = try image([backdrop, card], camera: camera)
        #expect(pixel(opaque, 80, 64).red > pixel(opaque, 80, 64).blue)
    }

    @Test func theShadowFollowsTheVisibleTexels() throws {
        let camera = Camera(position: [0, 6, 0.01], target: .zero, fieldOfView: 60)
        let cut = try image([floor, cutCard], mode: .shadows, camera: camera)
        let solid = try image([floor, card], mode: .shadows, camera: camera)
        let left = pixel(cut, 54, 44).red, right = pixel(cut, 74, 44).red
        #expect(left < 60)
        #expect(right > 200)
        #expect(pixel(solid, 74, 44).red < 60)
    }

    @Test func aZeroCutoffKeepsEveryPixel() throws {
        let camera = Camera(position: [1, 2, 4], target: [0, 1, 0])
        var whole = card
        whole.material.alphaCutoff = 0
        #expect(try image([floor, whole], camera: camera) == image([floor, card], camera: camera))
    }

    @Test func opaqueModelsKeepTheirPixelsWhenDrawnAfterCutouts() throws {
        let camera = Camera(position: [0, 1, 4], target: [0, 1, 0])
        var hidden = cutCard
        hidden.transform.position = [0, 0, -6]
        #expect(try image([hidden, backdrop], camera: camera) == image([backdrop], camera: camera))
    }

    @Test func rejectsMissingTexturesAndRayTracing() throws {
        let camera = Camera(position: [0, 1, 4], target: [0, 1, 0])
        var plain = backdrop
        plain.material.alphaCutoff = 0.5
        #expect(throws: RenderError.invalidResource) { try image([plain], camera: camera) }
        guard renderer.supportsPathTracing else { return }
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(Scene(models: [cutCard]), camera: camera, width: 64, height: 64)
        }
    }
}
