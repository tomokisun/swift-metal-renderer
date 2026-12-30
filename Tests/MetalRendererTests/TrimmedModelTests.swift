import Foundation
import Metal
import MetalRenderer
import Testing

struct TrimmedModelTests {
    private static let camera = Camera(position: [0, 2, 10], target: [0, 2, 0])

    private let renderer: Renderer

    init() throws { renderer = try Renderer(quality: .fast) }

    private func picture(_ models: [Model], as mode: RenderMode, camera: Camera = Self.camera) throws -> Data {
        renderer.mode = mode
        let scene = Scene(models: models, sun: Sun(azimuth: 60, elevation: 34, shadowRadius: 12))
        let image = try renderer.snapshot(scene, camera: camera, width: 200, height: 100)
        return try #require(image.dataProvider?.data) as Data
    }

    private func floor(from near: Float, to far: Float) throws -> Model {
        var floor = try renderer.makeModel(
            mesh: .heightField(size: [40, near - far], columns: 2, rows: 2) { _, _ in 0 })
        floor.transform.position = [0, 0, (near + far) / 2]
        return floor
    }

    private func differing(_ a: Data, _ b: Data) -> Int { zip(a, b).count { abs(Int($0) - Int($1)) > 2 } }

    @Test func aModelWhollyBehindThePlaneLooksUntouched() throws {
        let floor = try floor(from: 5, to: -5)
        var trimmed = floor
        trimmed.visibleBeyond = 1
        #expect(try differing(picture([floor], as: .shaded), picture([trimmed], as: .shaded)) == 0)
    }

    @Test func whatStandsBeforeThePlaneIsCutAwayAlongIt() throws {
        var trimmed = try floor(from: 5, to: -5)
        trimmed.visibleBeyond = 8
        let shortened = try floor(from: 2, to: -5)
        let cut = try picture([trimmed], as: .normals), short = try picture([shortened], as: .normals)
        let whole = try picture([floor(from: 5, to: -5)], as: .normals)
        #expect(differing(whole, short) > 100 * max(1, differing(cut, short)))
    }

    @Test func aModelWhollyBeforeThePlaneLeavesOnlyItsShadow() throws {
        let ground = try floor(from: 8, to: -8)
        var block = try renderer.makeModel(mesh: .box())
        block.transform.position = [1, 0.5, 4]
        var trimmed = block, unseen = block
        trimmed.visibleBeyond = 9
        unseen.isVisible = false
        for mode in [RenderMode.normals, .shadows, .shaded] {
            #expect(try picture([ground, trimmed], as: mode) == picture([ground, unseen], as: mode))
        }
    }

    @Test func vertexColorsAndCutoutsAreTrimmedToo() throws {
        let ground = try floor(from: 8, to: -8)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let paint = try #require(renderer.device.makeTexture(descriptor: descriptor))
        paint.replace(
            region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [255, 255, 255, 255] as [UInt8],
            bytesPerRow: 4)
        let mesh = Mesh.box()
        for isCutout in [false, true] {
            for isColored in [false, true] {
                var block = try renderer.makeModel(mesh: mesh, material: Material(texture: paint))
                if isCutout { block.material.alphaCutoff = 0.5 }
                if isColored {
                    block.vertexColors = try renderer.loader.makeVertexColors(
                        Array(repeating: [200, 40, 40, 255], count: mesh.vertices.count))
                }
                block.transform.position = [0, 2, 4]
                block.castsShadow = false
                #expect(try picture([ground, block], as: .shaded) != picture([ground], as: .shaded))
                block.visibleBeyond = 7
                #expect(try picture([ground, block], as: .shaded) == picture([ground], as: .shaded))
            }
        }
    }

    @Test func thePlaneMustBeFinite() throws {
        var floor = try floor(from: 5, to: -5)
        floor.visibleBeyond = .nan
        #expect(throws: RenderError.self) { try picture([floor], as: .shaded) }
    }
}
