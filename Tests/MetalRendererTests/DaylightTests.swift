import Metal
import Testing
import simd

@testable import MetalRenderer

struct DaylightTests {
    enum OtherLight: CaseIterable {
        case lamp, panel, bakedLamp, water, clouds, blurredShadows, noSurroundings, plainReflections

        func shine(on scene: inout Scene) {
            switch self {
            case .lamp: scene.lights = [PointLight(position: [0, 2, 1], intensity: [6, 5, 4], range: 9)]
            case .panel:
                scene.areaLights = [
                    AreaLight(center: [0, 4, 0], halfU: [1, 0, 0], halfV: [0, 0, 1], radiance: [3, 3, 3])
                ]
            case .bakedLamp:
                let lamp = BakedLamp(position: [0, 3, 0], intensity: [4, 4, 4], range: 8, radius: 0.2)
                scene.bakedLight = BakedLight(fill: [0.2, 0.2, 0.2], lamps: [lamp])
            case .water: scene.ocean = Ocean(level: 0.3)
            case .clouds: scene.clouds = CloudLayer(base: 900, thickness: 400, lighting: .approximate)
            case .blurredShadows: scene.sun.shadowBlur = ShadowBlur(metersPerMeterOfDrop: 0.05, widestMeters: 0.4)
            case .noSurroundings: scene.environmentMap = nil
            case .plainReflections: scene.filtersReflections = false
            }
        }
    }

    private let gallery: Gallery

    init() throws { gallery = try Gallery(Renderer(quality: .balanced)) }

    @Test(arguments: Gallery.Light.allCases, Gallery.View.allCases)
    func halfPrecisionKeepsThePicture(light: Gallery.Light, view: Gallery.View) throws {
        let apart = try gallery.difference(made: .halfPrecisionDaylight, in: gallery.scene(in: light), from: view)
        #expect(apart.largest > 0)
        #expect(apart.mean < 0.05)
        #expect(apart.share(beyond: 1) < 0.003)
        #expect(apart.share(beyond: 8) < 0.0005)
    }

    @Test func halfPrecisionKeepsThePictureAmongTheOtherShortcuts() throws {
        gallery.renderer.filmResponse = .cinema
        let others = RenderShortcuts.all.subtracting(.halfPrecisionDaylight)
        for view in Gallery.View.allCases {
            let apart = try gallery.difference(
                made: .halfPrecisionDaylight, in: gallery.scene(), from: view, besides: others)
            #expect(apart.mean < 0.05)
            #expect(apart.share(beyond: 8) < 0.0005)
        }
    }

    @Test(arguments: OtherLight.allCases)
    func aSceneUnderAnyOtherLightKeepsEveryPixel(light: OtherLight) throws {
        var scene = gallery.scene()
        #expect(scene.isLitOnlyByItsSurroundings)
        light.shine(on: &scene)
        #expect(!scene.isLitOnlyByItsSurroundings)
        #expect(try gallery.difference(made: .halfPrecisionDaylight, in: scene, from: .wide).largest == 0)
    }

    @Test(arguments: [RenderMode.normals, .depth, .shadows])
    func aDiagnosticViewKeepsEveryPixel(mode: RenderMode) throws {
        gallery.renderer.mode = mode
        #expect(
            try gallery.difference(made: .halfPrecisionDaylight, in: gallery.scene(), from: .wide).largest == 0)
    }
}
