import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer

struct MaterialValueTests {
    @Test func defaultsKeepStandardFoliageAndSkinOnTheirOriginalPaths() {
        for surface: Material.Surface in [.standard, .leaves, .grass, .skin] {
            let material = Material(surface)
            #expect(material.translucency == 0)
            #expect(material.transmittedTint == .one)
            #expect(material.hasValidTransmission)
            #expect(material.usesTransmission == false)
        }
    }

    @Test func aTintAloneOnlyChangesSurfacesWithBuiltInTransmission() {
        var material = Material()
        material.transmittedTint = [0.75, 1.25, 0.5]
        #expect(material.usesTransmission == false)
        for surface: Material.Surface in [.grass, .leaves] {
            material.surface = surface
            #expect(material.usesTransmission)
            #expect(material.hasValidTransmission)
        }
    }

    @Test func transmissionRejectsAnyMetallicFractionSkinAndSolidGlass() {
        var material = Material(metallic: 0.01)
        #expect(material.hasValidTransmission)
        material.translucency = 1
        #expect(material.hasValidTransmission == false)
        material.metallic = 0
        #expect(material.hasValidTransmission)
        material.surface = .skin
        #expect(material.hasValidTransmission == false)
        material.surface = .standard
        material.refractionIndex = 1.5
        #expect(material.hasValidTransmission == false)
    }

    @Test func transmissionRequiresAUnitFractionAndFiniteNonnegativeTint() {
        var material = Material()
        for invalid: Float in [-0.01, 1.01, .infinity, -.infinity, .nan] {
            material.translucency = invalid
            #expect(material.hasValidTransmission == false)
        }
        material.translucency = 0.5
        for invalid: SIMD3<Float> in [[-0.01, 1, 1], [1, .infinity, 1], [1, 1, .nan]] {
            material.transmittedTint = invalid
            #expect(material.hasValidTransmission == false)
        }
    }

    @Test func transmissionRecordsPreserveEmissionSpecularAndLinearTint() {
        var material = Material(translucency: 0.75, transmittedTint: [0.3, 1.2, 0.45])
        #expect(material.surface == .standard)
        #expect(material.metallic == 0)
        material.emission = [0.1, 0.2, 0.4]
        material.specular = 0.25
        let record = TransmissionRecord(material)
        #expect(record.optics == [0.1, 0.2, 0.4, 0.25])
        #expect(record.transmission == [0.3, 1.2, 0.45, 0.75])
        #expect(MemoryLayout<TransmissionRecord>.stride == 32)
        #expect(MemoryLayout<TransmissionRecord>.offset(of: \.transmission) == 16)
        #expect(MemoryLayout<TraceObject>.offset(of: \.translucency) == 40)
        #expect(MemoryLayout<TraceObject>.offset(of: \.normal) == 48)
        #expect(MemoryLayout<TraceObject>.offset(of: \.optics) == 144)
        #expect(MemoryLayout<TraceDraw>.offset(of: \.transmission) == 128)
        #expect(MemoryLayout<TraceDraw>.stride == 144)
    }
}

struct MaterialLightingTests {
    private let renderer: Renderer
    private let camera = Camera(position: [0, 0, 4], target: .zero, fieldOfView: 90)
    private let side = 65
    private let cosine: Float = sqrt(0.5)

    init() throws { renderer = try Renderer(quality: .fast) }

    private var sunlight: SIMD3<Float> {
        SIMD3<Float>(1, 0.965, 0.885) * (0.5 * (1.42 + 0.45 * (1 - cosine)))
    }

    private var backlight: SIMD3<Float> { sunlight * (0.46 + 0.74 * pow(cosine, 5)) }

    private func sheet() throws -> Model {
        let mesh = Mesh(
            vertices: [
                Vertex([-4, -4, 0], normal: [0, 0, 1]), Vertex([4, -4, 0], normal: [0, 0, 1]),
                Vertex([4, 4, 0], normal: [0, 0, 1]), Vertex([-4, 4, 0], normal: [0, 0, 1]),
            ], indices: [0, 1, 2, 0, 2, 3])
        var material = Material()
        material.specular = 0
        var model = try renderer.makeModel(mesh: mesh, material: material)
        model.isDoubleSided = true
        return model
    }

    private func solid(_ pixel: SIMD4<Float16>) throws -> MTLTexture {
        let texture = try renderer.device.texture(
            "Material", .rgba16Float, 1, 1, usage: .shaderRead, storage: .shared)
        var pixel = pixel
        texture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &pixel, bytesPerRow: 8)
        return texture
    }

    private func scene(_ model: Model) -> Scene {
        let sun = Sun(azimuth: 180, elevation: 45, shadowRadius: 6, intensity: 0.5, angularRadius: 0)
        var scene = Scene(models: [model], sun: sun, haze: 0)
        scene.environment = .zero
        return scene
    }

    private func blocker() throws -> Model {
        var block = try renderer.makeModel(mesh: .box(), instances: [Instance(position: [0, 1, -1])])
        block.isVisible = false
        return block
    }

    private func image(_ scene: Scene) throws -> Data {
        let image = try renderer.snapshot(scene, camera: camera, width: side, height: side)
        return try #require(image.dataProvider?.data) as Data
    }

    private func expectLight(
        _ pixels: Data, _ linear: SIMD3<Float>, x: Int = 32, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        var reference = Scene()
        reference.environment = linear
        let expected = try image(reference)
        let start = 4 * ((side / 2) * side + x)
        for channel in start..<(start + 3) {
            #expect(abs(Int(pixels[channel]) - Int(expected[channel])) <= 2, sourceLocation: sourceLocation)
        }
    }

    @Test func backlitStandardSheetTransmitsInProportionUntilAnotherObjectBlocksTheSun() throws {
        var model = try sheet()
        model.material.color = [0.5, 0.75, 0.25]
        model.material.surfaceMap = try solid([0.5, 1, 0, 1])
        model.material.emission = [0.03125, 0.015625, 0.0625]
        let shade = try blocker()
        for amount: Float in [0, 0.25, 0.5, 1] {
            model.material.translucency = amount
            var scene = scene(model)
            let transmitted = model.material.color * backlight * amount
            try expectLight(image(scene), model.material.emission + transmitted)
            scene.models.append(shade)
            try expectLight(image(scene), model.material.emission)
        }
    }

    @Test func tintOnlyColorsTheTransmittedLightAndFollowsEachDraw() throws {
        var model = try sheet()
        model.material.color = [0.5, 0.75, 0.5]
        model.material.translucency = 0.75
        model.material.transmittedTint = [1.25, 1, 0.25]
        model.material.emission = [0.0625, 0.03125, 0.125]
        var scene = scene(model)
        scene.environment = [0.25, 0.25, 0.125]
        var other = model
        other.transform.position.x = 12
        other.material.transmittedTint = [0, 0, 1]
        scene.models.insert(other, at: 0)
        let front = model.material.color * (try #require(scene.environment))
        let fill = model.material.emission + front + front * 0.75 * model.material.transmittedTint
        let transmitted = model.material.color * backlight * 0.75 * model.material.transmittedTint
        try expectLight(image(scene), fill + transmitted)
        scene.sun.azimuth = 0
        try expectLight(image(scene), fill + model.material.color * sunlight * cosine)
    }

    @Test func uniformSkyPassesThroughTheSheetInSunShadowAndWithNoSun() throws {
        var model = try sheet()
        model.material.color = [0.25, 0.5, 0.75]
        model.material.transmittedTint = [1.5, 0.75, 0.25]
        var scene = scene(model)
        let sky = SIMD3<Float>(0.5, 0.25, 0.5)
        scene.environment = sky
        scene.models.append(try blocker())
        for amount: Float in [0, 0.5, 1] {
            scene.models[0].material.translucency = amount
            let front = model.material.color * sky
            let expected = front + front * amount * model.material.transmittedTint
            try expectLight(image(scene), expected)
            scene.sun.intensity = 0
            try expectLight(image(scene), expected)
            scene.sun.intensity = 0.5
        }
    }

    @Test func skyOnBothSidesSharesVertexMaterialBodyAndBakedLampOcclusion() throws {
        var model = try sheet()
        model.material.color = [0.75, 0.5, 0.25]
        model.material.translucency = 0.5
        model.material.transmittedTint = [0.5, 1, 1.5]
        model.material.surfaceMap = try solid([0.5, 1, 0, 1])
        model.vertexColors = try renderer.loader.makeVertexColors(
            Array(repeating: [255, 255, 255, 128], count: 4), alpha: .skyVisibility)
        var scene = scene(model)
        scene.environment = .one
        scene.sun.intensity = 0
        let front = model.material.color
        let both = (front + front * 0.5 * model.material.transmittedTint) * (0.5 * 128 / 255)
        try expectLight(image(scene), both)
        let body = Capsule(from: [-0.25, 0, 0.5], to: [0.25, 0, 0.5], startRadius: 0.5, endRadius: 0.5)
        scene.occluders = [Occluder(capsules: [body])]
        let occluded = both * exp(-0.95)
        try expectLight(image(scene), occluded)
        let lamp = BakedLamp(position: [0, 0, 2], intensity: [4, 4, 4], range: 4, radius: 0.1)
        scene.bakedLight = BakedLight(fill: .one, lamps: [lamp])
        let lampPower: Float = 4 * pow(1 - pow(Float(4) / 16, 2), 2) / 4
        try expectLight(image(scene), occluded / (1 + lampPower))
    }

    @Test func fullTransmissionCombinesOppositeTiltsOfTheProceduralSky() throws {
        var model = try sheet()
        model.castsShadow = false
        model.material.roughness = 1
        let color = SIMD3<Float>(0.375, 0.25, 0.5)
        model.material.color = 2 * color
        var scene = scene(model)
        scene.environment = nil
        scene.models.append(try blocker())
        let twiceTheHorizon = try image(scene)
        scene.models[0].material.color = color
        scene.models[0].material.translucency = 1
        let center = 4 * (side / 2 * side + side / 2)
        for tilt: Float in [-0.8, 0.8] {
            scene.models[0].transform.rotation = simd_quatf(angle: tilt, axis: [1, 0, 0])
            let pixels = try image(scene)
            for i in center..<(center + 3) {
                #expect(Int(twiceTheHorizon[i]) > 20)
                #expect(abs(Int(pixels[i]) - Int(twiceTheHorizon[i])) <= 2)
            }
        }
    }

    private func directionalSky() throws -> EnvironmentMap {
        let width = 128, height = 64
        var sky: [SIMD3<Float>] = []
        for y in 0..<height {
            let radius = sin(Float.pi * (Float(y) + 0.5) / Float(height))
            for x in 0..<width {
                let angle = 2 * Float.pi * ((Float(x) + 0.5) / Float(width) - 0.5)
                let z = -radius * cos(angle)
                sky.append([0.5 - 0.45 * z, 0.5, 0.5 + 0.45 * z])
            }
        }
        return try renderer.loader.makeEnvironment(pixels: sky, width: width, height: height)
    }

    @Test func bothPathsUseTheOppositeHemisphereOfADirectionalEnvironment() throws {
        var model = try sheet()
        model.material.color = [0.75, 0.5, 0.25]
        model.material.translucency = 0.75
        model.material.transmittedTint = [1, 0.5, 0.25]
        var scene = scene(model)
        scene.sun.intensity = 0
        scene.environmentMap = try directionalSky()
        let slope: Float = 0.45 * 2 / 3
        let front = SIMD3<Float>(0.5 - slope, 0.5, 0.5 + slope)
        let back = SIMD3<Float>(0.5 + slope, 0.5, 0.5 - slope)
        let expected = model.material.color * (front + back * 0.75 * model.material.transmittedTint)
        try expectLight(image(scene), expected)
        scene.filtersReflections = true
        try expectLight(image(scene), expected)
        guard renderer.supportsPathTracing else { return }
        let trace = try renderer.makePathTracer(
            scene, camera: camera, width: 32, height: 32, settings: TraceSettings(maxDepth: 2))
        try trace.refine(samples: 128)
        let pixels = try trace.linearPixels()
        let mean = pixels.reduce(SIMD3<Double>.zero) { $0 + SIMD3<Double>($1) } / Double(pixels.count)
        #expect(distance(SIMD3<Float>(mean), expected) < 0.004)
    }

    @Test func raysOnlyTransmitSkyVisibleFromTheBackOfTheSheet() throws {
        guard renderer.supportsPathTracing else { return }
        var model = try sheet()
        model.material.color = [0.25, 0.5, 0.75]
        model.material.translucency = 1
        model.material.transmittedTint = [1.25, 0.5, 0.25]
        var scene = scene(model)
        scene.environment = .one
        scene.sun.intensity = 0
        func radiance(_ scene: Scene) throws -> [SIMD3<Float>] {
            let trace = try renderer.makePathTracer(
                scene, camera: camera, width: 16, height: 16, settings: TraceSettings(maxDepth: 2))
            try trace.refine(samples: 4)
            return try trace.linearPixels()
        }
        let front = model.material.color
        let both = front + front * model.material.transmittedTint
        #expect(try radiance(scene).allSatisfy { distance($0, both) < 0.0001 })
        var shade = try sheet()
        shade.transform.position.z = -0.1
        shade.transform.scale = [1000, 1000, 1]
        shade.isVisible = false
        scene.models.append(shade)
        #expect(try radiance(scene).allSatisfy { distance($0, front) < 0.0001 })
    }

    @Test func tintAloneNeverAddsSkyToLeavesOrGrass() throws {
        for surface: Material.Surface in [.leaves, .grass] {
            var model = try sheet()
            model.material.surface = surface
            var scene = scene(model)
            scene.environment = [0.5, 0.25, 0.125]
            scene.sun.intensity = 0
            let original = try image(scene)
            scene.models[0].material.transmittedTint = [1.5, 0.75, 0.5]
            #expect(try image(scene) == original)
        }
    }

    @Test func changingTransmissionDuringAnExposureSelectsTheRightSkyAtEverySample() throws {
        guard renderer.supportsPathTracing else { return }
        var model = try sheet()
        model.material.color = [0.25, 0.5, 0.75]
        var scene = scene(model)
        scene.environment = .one
        scene.sun.intensity = 0
        let opaque = TracePipelines.progressiveFeatures(scene)
        let film = try renderer.makeExposureRenderer(
            scene, camera: camera, width: 16, height: 16, settings: TraceSettings(maxDepth: 2))
        scene.models[0].material.transmittedTint = [0.5, 0.75, 1]
        scene.models[0].material.translucency = 1
        #expect(TracePipelines.progressiveFeatures(scene) != opaque)
        try film.expose(center: 0, intervals: 2, samplesPerInterval: 1) { time in
            var pose = scene
            if time < 0 { pose.models[0] = model }
            return ExposureSample(scene: pose, camera: camera, time: time)
        }
        let expected = model.material.color * (1 + 0.5 * scene.models[0].material.transmittedTint)
        #expect(try film.linearPixels().allSatisfy { distance($0, expected) < 0.0001 })
        scene.models[0] = model
        try film.expose(center: 0, intervals: 1, samplesPerInterval: 1) { time in
            ExposureSample(scene: scene, camera: camera, time: time)
        }
        #expect(try film.linearPixels().allSatisfy { distance($0, model.material.color) < 0.0001 })
    }

    @Test func vertexAlphaScalesOnlySkyLightAndMultipliesTheMaterialOcclusion() throws {
        var model = try sheet()
        model.castsShadow = false
        model.material.surfaceMap = try solid([0.5, 1, 1, 1])
        model.vertexColors = try renderer.loader.makeVertexColors(
            Array(repeating: [255, 255, 255, 128], count: 4), alpha: .skyVisibility)
        var scene = scene(model)
        let sky = SIMD3<Float>(0.25, 0.5, 1)
        scene.environment = sky
        let fill = sky * 0.5 * (Float(128) / 255)
        try expectLight(image(scene), fill)
        scene.sun.azimuth = 0
        try expectLight(image(scene), fill + sunlight * cosine)
        scene.environment = .zero
        try expectLight(image(scene), sunlight * cosine)
        let direct = try image(scene)
        scene.models[0].vertexColors?.alpha = .ignored
        #expect(try image(scene) == direct)
    }

    @Test func interpolatedSkyVisibilityWorksWithTrimmingCutoutsAndFilteredNormals() throws {
        var model = try sheet()
        model.material.texture = try solid(.one)
        model.material.alphaCutoff = 0.5
        model.visibleBeyond = 1
        model.vertexColors = try renderer.loader.makeVertexColors(
            [[255, 255, 255, 0], .init(repeating: 255), .init(repeating: 255), [255, 255, 255, 0]],
            alpha: .skyVisibility)
        var scene = scene(model)
        scene.sun.intensity = 0
        scene.environment = .one
        scene.filtersReflections = true
        let pixels = try image(scene)
        for x in [16, 32, 48] {
            let visibility = (Float(x) + 0.5) / Float(side)
            try expectLight(pixels, .init(repeating: visibility), x: x)
        }
    }

    @Test func zeroSkyVisibilityLeavesPointAndAreaLightsAndEmissionIntact() throws {
        var model = try sheet()
        model.vertexColors = try renderer.loader.makeVertexColors(
            Array(repeating: [255, 255, 255, 0], count: 4), alpha: .skyVisibility)
        model.material.emission = [0.03125, 0.0625, 0.125]
        var scene = scene(model)
        scene.environment = .one
        scene.sun.intensity = 0
        let point = PointLight(position: [0, 0, 2], intensity: [1, 0.5, 0.25], range: 4)
        let panel = AreaLight(
            center: [0, 0, 2], halfU: [0.5, 0, 0], halfV: [0, -0.5, 0], radiance: [0.25, 0.5, 1])
        scene.lights = [point]
        scene.areaLights = [panel]
        let pointLight = point.intensity * (pow(1 - pow(Float(4) / 16, 2), 2) / 4)
        let distanceSquared: Float = 4 + 2 * 0.25 / 3
        let panelLight = panel.radiance * (4 / (.pi * distanceSquared * distanceSquared))
        try expectLight(image(scene), model.material.emission + pointLight + panelLight)
    }

    @Test func tintUsesBuiltInGrassTransmissionUntilAnExplicitAmountReplacesIt() throws {
        var model = try sheet()
        model.material.surface = .grass
        model.material.surfaceMap = try solid([1, 1, 0.5, 1])
        var scene = scene(model)
        scene.sun.intensity = 0
        scene.lights = [PointLight(position: [0, 0, -1], intensity: .one, range: 2)]
        let grass: Float = 0.19
        let transmitted = grass * (0.46 + 0.74) * pow(1 - pow(Float(1) / 4, 2), 2)
        let original = try image(scene)
        try expectLight(original, .init(repeating: transmitted * 0.72 * 0.5))
        let tint = SIMD3<Float>(0.75, 1.25, 0.25)
        scene.models[0].material.transmittedTint = tint
        try expectLight(image(scene), tint * transmitted * 0.72 * 0.5)
        scene.models[0].material.translucency = 1
        try expectLight(image(scene), tint * transmitted)
        scene.models[0] = model
        #expect(try image(scene) == original)
    }

    @Test func optingOutRestoresTheOriginalPipelinesAndEveryPixel() throws {
        let plain = try sheet()
        var model = plain
        model.vertexColors = try renderer.loader.makeVertexColors(Array(repeating: [255, 255, 255, 0], count: 4))
        var scene = scene(model)
        scene.environment = [0.125, 0.25, 0.5]
        let pipelines = renderer.pipelines
        let original = RasterFeatures(scene, camera)
        #expect(original.isEmpty)
        #expect(TracePipelines.features(scene) == 1)
        #expect(model.vertexColors?.alpha == .ignored)
        #expect(try pipelines.lighting(original) === pipelines.lighting)
        #expect(try pipelines.pipeline(for: plain, shadows: false, features: original) === pipelines.geometry)
        let colored = try pipelines.pipeline(for: model, shadows: false, features: original)
        #expect(colored === pipelines.coloredGeometry)
        let baseline = try image(scene)
        scene.models = [plain]
        #expect(try image(scene) == baseline)
        model.material.translucency = 0.75
        model.vertexColors?.alpha = .skyVisibility
        scene.models = [model]
        let active = RasterFeatures(scene, camera)
        #expect(active == .transmission)
        #expect(active.geometry(for: model) == .transmission)
        #expect(try pipelines.pipeline(for: model, shadows: true, features: active) === pipelines.shadow)
        #expect(try pipelines.pipeline(for: plain, shadows: false, features: active) === pipelines.geometry)
        try expectLight(image(scene), backlight * 0.75)
        model.material.translucency = 0
        model.vertexColors?.alpha = .ignored
        scene.models = [model]
        let restored = RasterFeatures(scene, camera)
        #expect(restored == original)
        #expect(try pipelines.lighting(restored) === pipelines.lighting)
        #expect(try pipelines.pipeline(for: model, shadows: false, features: restored) === colored)
        #expect(try image(scene) == baseline)
    }

    @Test func defaultCutoutsAndProceduralMaterialsKeepTheirOriginalPipelines() throws {
        var model = try sheet()
        model.material.texture = try solid(.one)
        model.material.alphaCutoff = 0.5
        let pipelines = renderer.pipelines
        #expect(try pipelines.pipeline(for: model, shadows: false, features: []) === pipelines.cutoutGeometry)
        model.vertexColors = try renderer.loader.makeVertexColors(Array(repeating: [255, 255, 255, 0], count: 4))
        for surface: Material.Surface in [.standard, .grass, .leaves, .skin] {
            model.material.surface = surface
            let features = RasterFeatures(scene(model), camera)
            #expect(features.isEmpty)
            let geometry = try pipelines.pipeline(for: model, shadows: false, features: features)
            let shadow = try pipelines.pipeline(for: model, shadows: true, features: features)
            #expect(geometry === pipelines.coloredCutoutGeometry)
            #expect(shadow === pipelines.cutoutShadow)
        }
    }

    @Test func fullSkyKeepsVertexRGBAndOccludedLightingWithoutEnablingHiddenTransmission() throws {
        var model = try sheet()
        model.vertexColors = try renderer.loader.makeVertexColors(
            Array(repeating: [180, 220, 128, 255], count: 4))
        var scene = scene(model)
        scene.environment = .one
        let part = Capsule(from: [0, 0, 1], to: [0, 1, 1], startRadius: 0.2, endRadius: 0.2)
        scene.occluders = [Occluder(capsules: [part])]
        let original = try image(scene)
        scene.models[0].vertexColors?.alpha = .skyVisibility
        var hidden = model
        hidden.isVisible = false
        hidden.castsShadow = false
        hidden.material.translucency = 1
        scene.models.append(hidden)
        let features = RasterFeatures(scene, camera)
        #expect(features == .occluders)
        #expect(try renderer.pipelines.lighting(features) === renderer.pipelines.occludedLighting)
        #expect(try image(scene) == original)
        if renderer.supportsPathTracing {
            scene.models.removeLast()
            #expect(throws: RenderError.invalidTrace) {
                try renderer.makePathTracer(scene, camera: camera, width: 1, height: 1)
            }
        }
    }

    @Test func metallicTransmissionFailsValidationBeforeRasterOrTracing() throws {
        var model = try sheet()
        model.material.metallic = 0.2
        model.material.translucency = 0.5
        let scene = scene(model)
        #expect(throws: RenderError.invalidResource) { try renderer.validate(scene) }
        if renderer.supportsPathTracing {
            #expect(throws: RenderError.invalidResource) {
                try renderer.makePathTracer(scene, camera: camera, width: 1, height: 1)
            }
        }
    }

    @Test func staticAndRefittedRaysRespectTintFullTransmissionAndShadow() throws {
        guard renderer.supportsPathTracing else { return }
        var model = try sheet()
        model.material.color = [0.25, 0.75, 0.5]
        model.material.translucency = 1
        model.material.transmittedTint = [0.5, 1, 0.25]
        model.material.surfaceMap = try solid([0.25, 1, 0, 1])
        var scene = scene(model)
        var view = camera
        view.fieldOfView = 1
        let settings = TraceSettings(maxDepth: 1)
        let film = try renderer.buildTracer(
            scene, camera: view, time: 0, width: 65, height: 65, settings: settings, refittable: true)
        try film.refine(samples: 1)
        let center = 32 * 65 + 32
        let incident = model.material.color * backlight
        #expect(try distance(film.linearPixels()[center], incident * model.material.transmittedTint) < 0.0005)
        let initial = TraceDraw(model)
        scene.models[0].material.transmittedTint = [1, 0.25, 0.75]
        #expect(initial != TraceDraw(scene.models[0]))
        scene.models[0].material.translucency = 0.5
        let command = try film.commandBuffer()
        try film.updateTransforms(command, scene: scene)
        try film.trace(command, index: 0, layer: nil, features: TracePipelines.features(scene))
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let tinted = incident * scene.models[0].material.transmittedTint * 0.5
        #expect(try distance(film.linearPixels()[center], tinted) < 0.0005)
        scene.models.append(try blocker())
        let shaded = try renderer.makePathTracer(scene, camera: view, width: 1, height: 1, settings: settings)
        try shaded.refine(samples: 1)
        #expect(try shaded.linearPixels() == [.zero])
    }
}
