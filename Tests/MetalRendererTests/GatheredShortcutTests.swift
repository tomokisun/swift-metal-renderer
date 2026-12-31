import Foundation
import Testing

@testable import MetalRenderer

struct GatheredShortcutTests {
    private let gallery: Gallery

    init() throws {
        gallery = try Gallery(Renderer(quality: .balanced))
        gallery.renderer.filmResponse = .cinema
    }

    private func levels(gathering count: SampleCount, taking shortcuts: RenderShortcuts) throws -> [UInt8] {
        var scene = gallery.scene()
        scene.focus = Focus(distance: 4, apertureRadius: 0.05)
        gallery.renderer.shortcuts = shortcuts
        let image = try gallery.renderer.snapshot(
            gathering: count, width: Gallery.width, height: Gallery.height
        ) { [camera = gallery.camera(for: .wide)] _ in ExposureSample(scene: scene, camera: camera, time: 0) }
        return Array(try #require(image.dataProvider?.data) as Data)
    }

    @Test(arguments: [RenderShortcuts.halfPrecisionDaylight, .halfPrecisionDefocus, .halfPrecisionPrint])
    func aShortcutMadeForASingleDrawLeavesAGatheredPictureAlone(shortcut: RenderShortcuts) throws {
        let others = RenderShortcuts.all.subtracting(shortcut)
        #expect(try levels(gathering: .one, taking: .all) != levels(gathering: .one, taking: others))
        #expect(try levels(gathering: .sixteen, taking: .all) == levels(gathering: .sixteen, taking: others))
    }

    @Test func plainSurfacesKeepEveryPixelOfAGatheredPicture() throws {
        let others = RenderShortcuts.all.subtracting(.plainSurfaces)
        #expect(try levels(gathering: .sixteen, taking: .all) == levels(gathering: .sixteen, taking: others))
    }
}
