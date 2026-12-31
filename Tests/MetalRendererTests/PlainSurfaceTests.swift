import Metal
import Testing
import simd

@testable import MetalRenderer

struct PlainSurfaceTests {
    private let gallery: Gallery

    init() throws { gallery = try Gallery(Renderer(quality: .balanced)) }

    @Test(arguments: Gallery.View.allCases)
    func aSurfaceWithoutAPatternLooksTheSameWithoutThePatterns(view: Gallery.View) throws {
        for besides in [RenderShortcuts(), .all.subtracting(.plainSurfaces)] {
            let apart = try gallery.difference(
                made: .plainSurfaces, in: gallery.scene(), from: view, besides: besides)
            #expect(apart.largest == 0)
        }
    }

    @Test func onlySurfacesWithoutAPatternLeaveThePatternsOut() throws {
        var model = try gallery.renderer.makeModel(mesh: .box())
        #expect(RasterFeatures.plainSurface.geometry(for: model) == .plainSurface)
        #expect(RasterFeatures().geometry(for: model) == [])
        for surface: Material.Surface in [.alpine, .meadow, .seabed, .soil, .stone, .leaves, .grass, .skin, .satin]
        {
            model.material.surface = surface
            #expect(RasterFeatures.plainSurface.geometry(for: model) == [])
        }
    }
}
