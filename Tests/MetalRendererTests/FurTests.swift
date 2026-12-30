import Foundation
import Metal
import Testing
import simd

@testable import MetalRenderer

struct FurTests {
    enum Chart {
        case regular, mirrored, quarterTurn

        func uv(_ p: SIMD2<Float>) -> SIMD2<Float> {
            switch self {
            case .regular: p
            case .mirrored: [1 - p.x, p.y]
            case .quarterTurn: [1 - p.y, p.x]
            }
        }
    }

    private static let bay = Fur.Sheen(
        rootRoughness: 0.76, tipRoughness: 0.56, rootShift: 8, tipShift: 9, lift: 4, pigment: 0.8, whiteShare: 0.26)
    private static let side = 96

    private let renderer: Renderer
    private let sun = Sun(azimuth: 21, elevation: 10)

    init() throws { renderer = try Renderer(quality: .fast) }

    private func texture(_ value: SIMD4<Float16>) throws -> MTLTexture {
        let format = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        let map = try #require(renderer.device.makeTexture(descriptor: format))
        withUnsafeBytes(of: value) {
            map.replace(
                region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: $0.count)
        }
        return map
    }

    private func fur(_ direction: SIMD2<Float16>, coverage: Float16 = 1, sheen: Fur.Sheen = bay) throws -> Fur {
        let mark = direction * 0.5 + 0.5
        return try Fur(flow: texture([mark.x, mark.y, coverage, 1]), sheen: sheen)
    }

    private func hide(color: SIMD3<Float> = [0.11, 0.04, 0.016], fur: Fur? = nil) throws -> Material {
        var material = Material(color: color, roughness: 1, surfaceMap: try texture([1, 0.68, 0, 1]))
        material.fur = fur
        return material
    }

    private func sheet(on chart: Chart = .regular, tilt: Float = 0, wearing material: Material) throws -> Model {
        let corners: [SIMD2<Float>] = [[0, 0], [1, 0], [1, 1], [0, 1]]
        let vertices = corners.map { corner in
            let uv = chart.uv(corner)
            return Vertex(
                SIMD3(corner * 2 - 1, 0), normal: [0, 0, 1], uv: [uv.x, 1 - uv.y], tangent: [1, 0, 0, 1])
        }
        let points = try #require(
            renderer.device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<Vertex>.stride))
        var model = try renderer.loader.makeDeformableModel(
            vertices: points, triangles: renderer.loader.makeLinkedTriangles([0, 1, 2, 0, 2, 3]), material: material)
        model.castsShadow = false
        model.transform.rotation = simd_quatf(angle: tilt, axis: [0, 1, 0])
        return model
    }

    private func pixels(
        _ model: Model?, lit sun: Sun, by environment: SIMD3<Float>, from distance: Float = 3
    ) throws -> [SIMD4<UInt8>] {
        var scene = Scene(models: model.map { [$0] } ?? [], sun: sun, haze: 0)
        scene.environment = environment
        let image = try renderer.snapshot(
            scene, camera: Camera(position: [0, 0, distance], target: .zero), width: Self.side, height: Self.side)
        let bytes = try #require(image.dataProvider?.data) as Data
        return bytes.withUnsafeBytes { Array($0.bindMemory(to: SIMD4<UInt8>.self)) }
    }

    private func middle(_ picture: [SIMD4<UInt8>]) -> [SIMD4<UInt8>] {
        (24..<72).flatMap { y in picture[(y * Self.side + 24)..<(y * Self.side + 72)] }
    }

    private func painted(_ fur: Fur?, on chart: Chart = .regular) throws -> [SIMD4<UInt8>] {
        try middle(pixels(sheet(on: chart, wearing: hide(fur: fur)), lit: sun, by: .zero))
    }

    @Test func reversingRootAndTipMovesTheHighlight() throws {
        let forward = try painted(fur([1, 0])), reversed = try painted(fur([-1, 0]))
        #expect(zip(forward, reversed).count { $0 != $1 } > 1000)
    }

    @Test func theSameFlowInTheWorldSurvivesMirroringAndTurningItsChart() throws {
        let regular = try painted(fur([1, 0]))
        #expect(try regular == painted(fur([-1, 0]), on: .mirrored))
        #expect(try regular == painted(fur([0, 1]), on: .quarterTurn))
    }

    @Test func bareSkinKeepsItsOrdinaryMaterial() throws {
        #expect(try painted(fur(.zero, coverage: 0)) == painted(nil))
    }

    @Test func aFlowThatCancelsOutStillShadesAsFur() throws {
        #expect(try painted(fur(.zero)) != painted(nil))
    }

    @Test(arguments: [0, 0.6, 1.2, 1.45] as [Float])
    func whiteFurReturnsNoMoreLightThanItReceives(tilt: Float) throws {
        let night = Sun(azimuth: 0, elevation: 30, intensity: 0)
        let furred = try pixels(sheet(tilt: tilt, wearing: hide(color: .one, fur: fur([1, 0]))), lit: night, by: .one)
        let empty = try pixels(nil, lit: night, by: .one)
        #expect(zip(furred, empty).allSatisfy { Int($0.x) <= Int($1.x) + 1 })
    }

    @Test func hairReachesPastTheOutline() throws {
        func ball(_ fur: Fur) throws -> [SIMD4<UInt8>] {
            var ball = try renderer.loader.makeModel(
                mesh: .sphere(radius: 0.02, segments: 96, rings: 48), material: hide(color: [0.6, 0.3, 0.2], fur: fur))
            ball.castsShadow = false
            return try pixels(ball, lit: sun, by: .one, from: 0.09)
        }
        let bare = try ball(fur([1, 0], coverage: 0)), haired = try ball(fur([0.7, 0.7]))
        let empty = try pixels(nil, lit: sun, by: .one, from: 0.09)
        let isOutside = zip(bare, empty).map { $0 == $1 }
        #expect(zip(haired, empty).enumerated().count { isOutside[$0] && $1.0 != $1.1 } > 30)
    }

    @Test func furNeedsItsNeighborsAndLeavesNoRoomForCutouts() throws {
        var unlinked = try renderer.loader.makeModel(mesh: .sphere(radius: 1, segments: 8, rings: 4))
        unlinked.material = try hide(fur: fur([1, 0]))
        var cutout = try hide(fur: fur([1, 0]))
        cutout.texture = try texture([1, 1, 1, 1])
        cutout.alphaCutoff = 0.5
        for model in try [unlinked, sheet(wearing: cutout)] {
            #expect(throws: RenderError.invalidResource) { try pixels(model, lit: sun, by: .one) }
        }
    }

    @Test func aSceneHoldsALimitedNumberOfSheens() throws {
        let models = try (0...Fur.Sheen.limit).map { index in
            var sheen = Self.bay
            sheen.pigment = Float(index)
            return try sheet(wearing: hide(fur: fur([1, 0], sheen: sheen)))
        }
        let camera = Camera(position: [0, 0, 3], target: .zero)
        _ = try renderer.snapshot(
            Scene(models: Array(models.dropLast()), sun: sun), camera: camera, width: 16, height: 16)
        #expect(throws: RenderError.invalidResource) {
            try renderer.snapshot(Scene(models: models, sun: sun), camera: camera, width: 16, height: 16)
        }
    }
}
