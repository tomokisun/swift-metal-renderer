import Metal
import Testing
import simd

@testable import MetalRenderer

struct HalfPrecisionFinishTests {
    enum Focused: String, CaseIterable {
        case nearRail, exhibits, ridge

        var focus: Focus {
            switch self {
            case .nearRail: Focus(distance: 1.2, apertureRadius: 0.02)
            case .exhibits: Focus(distance: 7, apertureRadius: 0.08)
            case .ridge: Focus(distance: 2000, apertureRadius: 0.05)
            }
        }
    }

    private static let harshFilm = FilmResponse(
        diffusion: 0.2, grain: 0.03, falloff: 1, saturation: 1.6, contrast: 1.8)

    private let gallery: Gallery
    private let rail: Model

    init() throws {
        let renderer = try Renderer(quality: .balanced)
        gallery = try Gallery(renderer)
        rail = try renderer.makeModel(
            mesh: .box(size: [6, 0.06, 0.06]), material: Material(color: [0.9, 0.9, 0.9], roughness: 0.6),
            instances: [[0.4, 1.85, 5.8], [0.4, 1.7, 5.8]].map { Instance(position: $0) })
    }

    private func scene(in light: Gallery.Light, focused: Focused) -> Scene {
        var scene = gallery.scene(in: light)
        scene.models.append(rail)
        scene.focus = focused.focus
        return scene
    }

    @Test(arguments: Gallery.Light.allCases, Focused.allCases)
    func defocusKeepsThePictureInFrontOfAndBehindTheFocus(light: Gallery.Light, focused: Focused) throws {
        let scene = scene(in: light, focused: focused)
        for besides in [RenderShortcuts(), .sizedDefocus] {
            let apart = try gallery.difference(
                made: .halfPrecisionDefocus, in: scene, from: .wide, besides: besides)
            #expect(apart.largest > 0)
            #expect(apart.mean < 0.03)
            #expect(apart.share(beyond: 1) < 0.0003)
            #expect(apart.share(beyond: 8) == 0)
        }
    }

    @Test(arguments: Gallery.Light.allCases, [FilmResponse.cinema, Self.harshFilm])
    func printKeepsThePicture(light: Gallery.Light, film: FilmResponse) throws {
        gallery.renderer.filmResponse = film
        for focused in [Focused?.none, .nearRail, .exhibits] {
            var scene = scene(in: light, focused: focused ?? .exhibits)
            if focused == nil { scene.focus = nil }
            for view in [Gallery.View.wide, .mirrors, .leaves] {
                let apart = try gallery.difference(
                    made: .halfPrecisionPrint, in: scene, from: view, besides: .gatheredHalo)
                #expect(apart.largest > 0)
                #expect(apart.mean < 0.1)
                #expect(apart.share(beyond: 2) < 0.002)
                #expect(apart.share(beyond: 8) < 0.0005)
            }
        }
    }

    @Test func withoutAGatheredHaloThePrintKeepsEveryPixel() throws {
        gallery.renderer.filmResponse = .cinema
        let scene = scene(in: .noon, focused: .exhibits)
        #expect(try gallery.difference(made: .halfPrecisionPrint, in: scene, from: .wide).largest == 0)
    }

    @Test func aRailBeforeTheFocusSpreadsAsFarInHalfPrecision() throws {
        func spread(taking shortcuts: RenderShortcuts) throws -> Double {
            try Gallery.Difference(
                gallery.levels(scene(in: .noon, focused: .nearRail), from: .wide, taking: shortcuts),
                gallery.levels(scene(in: .noon, focused: .ridge), from: .wide, taking: shortcuts)
            ).share(beyond: 8)
        }
        let whole = try spread(taking: []), half = try spread(taking: .halfPrecisionDefocus)
        #expect(whole > 0.1)
        #expect(abs(whole - half) < 0.001)
    }
}
