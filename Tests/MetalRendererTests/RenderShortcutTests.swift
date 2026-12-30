import Foundation
import Metal
import Testing
import simd

@testable import MetalRenderer

struct RenderShortcutTests {
    private static let width = 192, height = 128

    private let renderer: Renderer
    private let camera = Camera(position: [0, 2.4, 6], target: [0, 0.6, 0])

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func scene() throws -> Scene {
        let floor = try renderer.makeModel(
            mesh: .box(size: [30, 1, 30]), material: Material(color: [0.3, 0.42, 0.2], roughness: 0.9),
            instances: [Instance(position: [0, -0.5, 0])])
        let places: [SIMD3<Float>] = [[-1.6, 0.5, 0], [0, 0.5, -0.8], [1.5, 0.5, 0.6]]
        let boxes = try renderer.makeModel(
            mesh: .box(), material: Material(color: [0.7, 0.3, 0.2], roughness: 0.5),
            instances: places.map { Instance(position: $0) })
        var lamp = Material(color: .zero, roughness: 1)
        lamp.emission = [6, 5, 4]
        let glow = try renderer.makeModel(
            mesh: .sphere(radius: 0.1), material: lamp, instances: [Instance(position: [0.6, 1.4, 0])])
        var scene = Scene(
            models: [floor, boxes, glow], sun: Sun(azimuth: 40, elevation: 35, shadowRadius: 9), haze: 0)
        scene.occluders = places.map {
            Occluder(capsules: [Capsule(from: $0, to: $0 + [0.3, 0.2, 0], startRadius: 0.4, endRadius: 0.4)])
        }
        scene.focus = Focus(distance: 3, apertureRadius: 0.12)
        return scene
    }

    private func levels(_ shortcuts: RenderShortcuts) throws -> [Int] {
        renderer.filmResponse = .cinema
        renderer.shortcuts = shortcuts
        for _ in 0..<2 { _ = try renderer.snapshot(scene(), camera: camera, width: Self.width, height: Self.height) }
        let image = try renderer.snapshot(scene(), camera: camera, width: Self.width, height: Self.height)
        return Array(try #require(image.dataProvider?.data) as Data).map(Int.init)
    }

    @Test func aRendererTakesNoShortcutUnasked() throws {
        #expect(renderer.shortcuts.isEmpty)
    }

    @Test func skippingBodiesOutOfReachKeepsEveryPixel() throws {
        #expect(try levels([]) == levels(.tiledOccluders))
    }

    @Test(arguments: [
        RenderShortcuts.gatheredHalo, .coarseOcclusion, .decidedShadows, .sizedDefocus, .all,
    ])
    func aShortcutDrawsTheSamePictureToTheEye(_ shortcut: RenderShortcuts) throws {
        let whole = try levels([]), short = try levels(shortcut)
        let apart = zip(whole, short).map { abs($0 - $1) }
        #expect(whole != short || shortcut == .decidedShadows)
        #expect(Double(apart.reduce(0, +)) / Double(apart.count) < 0.6)
        #expect(Double(apart.count { $0 > 8 }) / Double(apart.count) < 0.004)
    }

    @Test func aMatteHoldsTheMarkedModelsInFrontOfTheRest() throws {
        var scene = try scene()
        scene.models[1].matte = Matte(looseness: 0.25)
        _ = try renderer.snapshot(scene, camera: camera, width: Self.width, height: Self.height)
        let matte = try #require(renderer.matte)
        #expect(matte.width == Self.width && matte.height == Self.height)
        let marks = try copied(matte)
        #expect(marks[64 * Self.width + 96] == [255, 64])
        #expect(marks[4 * Self.width + 4] == .zero)
        #expect(Set(marks) == [.zero, [255, 64]])
    }

    @Test func aMatteCanMarkAModelWithoutHoldingItInFront() throws {
        var scene = try scene()
        scene.models[1].matte = Matte(coverage: 0, looseness: 1 / 255)
        _ = try renderer.snapshot(scene, camera: camera, width: Self.width, height: Self.height)
        #expect(try Set(copied(#require(renderer.matte))) == [.zero, [0, 1]])
    }

    @Test func aSceneWithoutMarksHasNoMatte() throws {
        _ = try renderer.snapshot(scene(), camera: camera, width: Self.width, height: Self.height)
        #expect(renderer.matte == nil)
    }

    private func copied(_ texture: MTLTexture) throws -> [SIMD2<UInt8>] {
        let row = Self.width * 2
        let buffer = try #require(renderer.device.makeBuffer(length: row * Self.height, options: .storageModeShared))
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(
            from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
            sourceSize: MTLSize(width: Self.width, height: Self.height, depth: 1), to: buffer, destinationOffset: 0,
            destinationBytesPerRow: row, destinationBytesPerImage: row * Self.height)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        let marks = buffer.contents().bindMemory(to: SIMD2<UInt8>.self, capacity: Self.width * Self.height)
        return Array(UnsafeBufferPointer(start: marks, count: Self.width * Self.height))
    }
}
