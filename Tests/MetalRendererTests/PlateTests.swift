import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer

struct PlateValueTests {
    @Test func onlyAnOrthonormalLensWithPositiveExtentsAcceptsTheCamera() {
        var camera = Camera(position: .zero, target: [0, 0, -1])
        var lens = Plate.Lens(
            eye: .zero, right: camera.right, up: camera.up, forward: camera.forward,
            projection: .flat(halfWidth: 0.33, halfHeight: 0.28))
        #expect(lens.isValid)
        camera.position.x = 0.001
        #expect(lens.matchesEye(of: camera))
        camera.position.y = 0.0001
        #expect(lens.matchesEye(of: camera) == false)
        lens.forward = lens.up
        #expect(lens.isValid == false)
        lens.forward = [0, 0, -2]
        #expect(lens.isValid == false)
        lens.forward = [0, 0, -1]
        lens.projection = .flat(halfWidth: .infinity, halfHeight: 1)
        #expect(lens.isValid == false)
        lens.projection = .flat(halfWidth: 1, halfHeight: 0)
        #expect(lens.isValid == false)
    }

    @Test func nineCoefficientsPerProbeMustFitMetalIndices() throws {
        #expect(try Plate.LightGrid.coefficientCount(for: [5, 4, 5]) == 900)
        #expect(try Plate.LightGrid.coefficientCount(for: [4, 5, 4]) == 720)
        for counts: SIMD3<Int> in [[1, 1, 0], [-2, 2, 2], [2, .max, 2], [1024, 1024, 1024]] {
            #expect(throws: RenderError.invalidResource) { try Plate.LightGrid.coefficientCount(for: counts) }
        }
    }

    @Test func rejectsNonfiniteStanceAndNod() {
        let part = Capsule(from: .zero, to: .one, startRadius: 0.2, endRadius: 0.1)
        var nod = Plate.Nod(headCapsule: part, neckCapsule: part, head: 0.46, neck: 0.45, leaning: 0.46)
        #expect(Plate.Shadow.baked(stance: -1, nod: nod).isValid)
        #expect(Plate.Shadow.baked(stance: .nan).isValid == false)
        nod.neck = .infinity
        #expect(Plate.Shadow.baked(stance: 1, nod: nod).isValid == false)
        nod.neck = 0
        nod.headCapsule.end.x = .nan
        #expect(nod.isValid == false)
    }

    @Test func recordMatchesMetal() {
        typealias Record = Plate.Record
        #expect(MemoryLayout<Record>.stride == 240)
        #expect(MemoryLayout<Record>.offset(of: \.gateCenterAndHalfWidth) == 48)
        #expect(MemoryLayout<Record>.offset(of: \.gridLow) == 96)
        #expect(MemoryLayout<Record>.offset(of: \.gridCounts) == 128)
        #expect(MemoryLayout<Record>.offset(of: \.bounce) == 144)
        #expect(MemoryLayout<Record>.offset(of: \.usesBodies) == 156)
        #expect(MemoryLayout<Record>.offset(of: \.head) == 160)
        #expect(MemoryLayout<Record>.offset(of: \.headStart) == 176)
        #expect(MemoryLayout<Record>.offset(of: \.neckEnd) == 224)
    }

    @Test func noPlateKeepsTheExistingLightingFeatures() {
        let camera = Camera(position: [0, 0, 4], target: .zero)
        var scene = Scene()
        #expect(scene.plate == nil)
        #expect(RasterFeatures(scene, camera).isEmpty)
        scene.occluders = [Occluder(capsules: [Capsule(from: .zero, to: .one, startRadius: 1, endRadius: 1)])]
        #expect(RasterFeatures(scene, camera) == .occluders)
        scene.filtersReflections = true
        #expect(RasterFeatures(scene, camera) == [.occluders, .filteredReflections])
        #expect(RasterFeatures.plate.rawValue == 1 << 6)
        #expect(RasterFeatures.stillShadows.rawValue == 1 << 7)
    }
}

struct PlateTests {
    private static let side = 65
    private let camera = Camera(position: [0, 0, 4], target: .zero, fieldOfView: 90)
    private let renderer: Renderer

    init() throws { renderer = try Renderer(quality: .fast) }

    private func strip<Pixel>(_ pixels: [Pixel], format: MTLPixelFormat) throws -> MTLTexture {
        let texture = try renderer.device.texture(
            "Plate", format, pixels.count, 1, usage: .shaderRead, storage: .shared)
        try pixels.withUnsafeBytes { bytes in
            texture.replace(
                region: MTLRegionMake2D(0, 0, pixels.count, 1), mipmapLevel: 0,
                withBytes: try #require(bytes.baseAddress), bytesPerRow: bytes.count)
        }
        return texture
    }

    private func solid(_ color: SIMD3<Float>, alpha: Float = 1) throws -> MTLTexture {
        try strip([SIMD4<Float16>(SIMD4(color, alpha))], format: .rgba16Float)
    }

    private func grid(
        left: Float = 0, right: Float = 0, alongX: Float = 0, alongZ: Float = 0
    ) throws -> Plate.LightGrid {
        var sh = [SIMD4<Float>](repeating: .zero, count: 9 * 8)
        for i in 0..<8 {
            let level = i.isMultiple(of: 2) ? left : right
            sh[i] = SIMD4(SIMD3(repeating: level / 0.2820947918), 0)
            sh[8 + i] = SIMD4(SIMD3(repeating: alongX / 0.488602512), 0)
            sh[24 + i] = SIMD4(SIMD3(repeating: alongZ / 0.488602512), 0)
        }
        let coefficients = try renderer.device.buffer(of: sh, label: "Plate light")
        return try Plate.LightGrid(low: -.one, high: .one, counts: [2, 2, 2], coefficients: coefficients)
    }

    private func plate(
        light: Float = 0.5, sunlight: Float = 0, coverage: Float = 0, nearness: Float16 = 0.5,
        shade: SIMD3<Float> = .one
    ) throws -> Plate {
        let lens = Plate.Lens(
            eye: camera.position, right: camera.right, up: camera.up, forward: camera.forward,
            projection: .flat(halfWidth: 1, halfHeight: 1))
        let pictures = try Plate.Pictures(
            light: solid(.init(repeating: light), alpha: coverage), sunlight: solid(.init(repeating: sunlight)),
            nearness: strip([nearness], format: .r16Float), shade: solid(shade), reach: 2)
        return try Plate(lens: lens, pictures: pictures, lightGrid: grid(), shadow: .baked(stance: 0))
    }

    private func scene(_ plate: Plate, models: [Model] = []) -> Scene {
        var scene = Scene(
            models: models, sun: Sun(azimuth: 0, elevation: 45, shadowRadius: 6, intensity: 0), haze: 0)
        scene.environment = .zero
        scene.plate = plate
        return scene
    }

    private func surface(at z: Float = 0, roughness: Float = 1, metallic: Float = 0) throws -> Model {
        var material = Material(color: .one, roughness: roughness, metallic: metallic)
        material.specular = 0
        var model = try renderer.makeModel(
            mesh: .box(size: [12, 12, 1]), material: material, instances: [Instance(position: [0, 0, z - 0.5])])
        model.castsShadow = false
        return model
    }

    private func image(_ scene: Scene, time: Float = 0, from view: Camera? = nil) throws -> [SIMD3<Int>] {
        let image = try renderer.snapshot(
            scene, camera: view ?? camera, time: time, width: Self.side, height: Self.side)
        let bytes = Array(try #require(image.dataProvider?.data) as Data)
        return stride(from: 0, to: bytes.count, by: 4).map {
            SIMD3(Int(bytes[$0 + 2]), Int(bytes[$0 + 1]), Int(bytes[$0]))
        }
    }

    private func expectLight(
        _ pixels: [SIMD3<Int>], _ linear: SIMD3<Float>, x: Int = 32,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        var reference = Scene()
        reference.environment = linear
        let index = (Self.side / 2) * Self.side + x
        let expected = try image(reference)[index]
        let actual = pixels[index]
        for channel in 0..<3 {
            #expect(abs(actual[channel] - expected[channel]) <= 2, sourceLocation: sourceLocation)
        }
    }

    @Test("馬のいない板は部屋の光と日差しの足し算になる")
    func lightAndSunlightAddBeforeToneMapping() throws {
        var plate = try plate()
        plate.pictures.light = try solid([0.125, 0.25, 0.5], alpha: 0)
        plate.pictures.sunlight = try solid([0.5, 0.125, 0.25])
        try expectLight(image(scene(plate)), [0.625, 0.375, 0.75])
        plate.shadow = .bodies
        try expectLight(image(scene(plate)), [0.625, 0.375, 0.75])
    }

    @Test("影は日差しを消し、照り返しをbounceの割合だけ減らす")
    func directShadowAndBounce() throws {
        var blocker = try renderer.makeModel(mesh: .box(), instances: [Instance(position: [0, 1, 1])])
        blocker.isVisible = false
        var scene = try scene(plate(sunlight: 0.25), models: [blocker])
        try expectLight(image(scene), .init(repeating: 0.5))
        scene.plate?.bounce = 0.25
        try expectLight(image(scene), .init(repeating: 0.375))
        scene.sun.shadowBlur = ShadowBlur(metersPerMeterOfDrop: 0.05, widestMeters: 0.2)
        scene.plate?.pictures.sunlight = try solid(.zero)
        try expectLight(image(scene), .init(repeating: 0.375))
    }

    @Test("手前の物は近い馬を隠さず、遠い馬を覆いの割合で隠す")
    func coverageOnlyInFrontOfTheSurface() throws {
        var plate = try plate(light: 0.75, sunlight: 0.25, coverage: 0.25, shade: .init(repeating: 0.5))
        var near = try surface(at: 1), far = try surface(at: -1)
        near.material.emission = .init(repeating: 0.125)
        far.material.emission = near.material.emission
        try expectLight(image(scene(plate, models: [near])), .init(repeating: 0.125))
        try expectLight(image(scene(plate, models: [far])), .init(repeating: 0.25))
        var hazy = scene(plate, models: [far])
        hazy.haze = 10
        hazy.hazeColor = HazeColor(awayFromSun: .zero, towardSun: .zero)
        try expectLight(image(hazy), .init(repeating: 0.15625))
        plate.pictures.light = try solid(.one, alpha: 0)
        try expectLight(image(scene(plate, models: [far])), .init(repeating: 0.125))
    }

    private func view(yaw: Int, pitch: Int, fieldOfView: Int) -> Camera {
        let horizontal = Float(yaw) * .pi / 180, vertical = Float(pitch) * .pi / 180
        let direction = SIMD3(sin(horizontal) * cos(vertical), sin(vertical), -cos(horizontal) * cos(vertical))
        return Camera(
            position: camera.position, target: camera.position + direction, fieldOfView: Float(fieldOfView))
    }

    @Test(
        "カメラを振っても4mの板は中央と四隅で3.8mの面を隠さず4.2mの面を隠す",
        arguments: [(0, 0, 25), (25, 0, 25), (0, 15, 25), (25, 0, 39), (0, 15, 50), (25, 15, 25)])
    func occlusionUsesPlateDepth(yaw: Int, pitch: Int, fieldOfView: Int) throws {
        let view = view(yaw: yaw, pitch: pitch, fieldOfView: fieldOfView)
        let opaque = try plate(coverage: 1)
        var near = try surface(at: camera.position.z - 3.8)
        var far = try surface(at: camera.position.z - 4.2)
        near.material.emission = [0.75, 0, 0]
        far.material.emission = near.material.emission
        let foreground = try image(scene(plate(coverage: 0), models: [far]), from: view)
        let background = try image(scene(opaque), from: view)
        let visible = try image(scene(opaque, models: [near]), from: view)
        let hidden = try image(scene(opaque, models: [far]), from: view)
        let middle = Self.side / 2, last = Self.side - 1
        for (x, y) in [(middle, middle), (0, 0), (last, 0), (0, last), (last, last)] {
            let i = y * Self.side + x
            #expect(foreground[i] != background[i], "点 (\(x), \(y))")
            #expect(visible[i] == foreground[i], "3.8m (\(x), \(y))")
            #expect(hidden[i] == background[i], "4.2m (\(x), \(y))")
        }
    }

    @Test("板の前方から注視点を作り直しても同じ深度の面の見え方が変わらない")
    func rebuildingTheTargetPreservesAlignedDepth() throws {
        var view = view(yaw: 25, pitch: 0, fieldOfView: 55)
        var plate = try plate(coverage: 1)
        plate.lens = Plate.Lens(
            eye: view.position, right: view.right, up: view.up, forward: view.forward,
            projection: .flat(halfWidth: 1, halfHeight: 1))
        view.target = view.position + plate.lens.forward * 10
        var model = try surface()
        let rotation = simd_quatf(from: camera.forward, to: view.forward)
        model.transform = Instance(position: view.position + view.forward * 4, rotation: rotation)
        let reconstructed = try image(scene(plate, models: [model]), from: view)
        plate.lens.forward = view.forward
        let aligned = try image(scene(plate, models: [model]), from: view)
        #expect(zip(reconstructed, aligned).count { $0 != $1 } == 0)
    }

    @Test("カメラを振っても板の同じ位置に日陰が落ちる")
    func shadowReceiverUsesPlateDepth() throws {
        let view = view(yaw: 25, pitch: 0, fieldOfView: 25)
        let receiver = SIMD3<Float>(4 * tan(25 * .pi / 180), 0, 0)
        var scene = try scene(plate(sunlight: 0.25))
        try expectLight(image(scene, from: view), .init(repeating: 0.75))
        let caster = Instance(position: receiver + scene.sun.direction)
        var blocker = try renderer.makeModel(mesh: .box(size: .init(repeating: 0.2)), instances: [caster])
        blocker.isVisible = false
        scene.models = [blocker]
        try expectLight(image(scene, from: view), .init(repeating: 0.5))
    }

    @Test("休め方で焼いた影の3つの形の間を移る")
    func interpolatesAllThreeStances() throws {
        var plate = try plate(shade: [0.25, 0.5, 1])
        let cases: [(Float, Float)] = [(-1, 0.125), (-0.5, 0.1875), (0, 0.25), (0.5, 0.375), (1, 0.5)]
        for (stance, expected) in cases {
            plate.shadow = .baked(stance: stance)
            try expectLight(image(scene(plate)), .init(repeating: expected))
        }
    }

    @Test("頭のカプセルが近づくと地面が暗くなる")
    func aLowerHeadDarkensTheGround() throws {
        func capsule(_ y: Float) -> Capsule {
            Capsule(from: [-1, y, 0], to: [1, y, 0], startRadius: 0.125, endRadius: 0.375)
        }
        var plate = try plate()
        for height: Float in [1, 0.25] {
            let nod = Plate.Nod(
                headCapsule: capsule(height), neckCapsule: capsule(1), head: 1, neck: 0.5, leaning: 0.4)
            plate.shadow = .baked(stance: 0, nod: nod)
            let kept = exp(-(0.125 + 0.25 / height))
            try expectLight(image(scene(plate)), .init(repeating: 0.5 * kept))
        }
    }

    @Test("走る馬の影は真上を向いた地面の遮蔽で決まる")
    func bodiesUseOpennessInsteadOfBakedShade() throws {
        var plate = try plate(shade: .zero)
        plate.shadow = .bodies
        var scene = scene(plate)
        try expectLight(image(scene), .init(repeating: 0.5))
        let body = Capsule(from: [-1, 0.5, 0], to: [1, 0.5, 0], startRadius: 0.5, endRadius: 0.5)
        scene.occluders = [Occluder(capsules: [body])]
        try expectLight(image(scene), .init(repeating: 0.5 * exp(-0.95)))
    }

    private static let halfSunAtHalfRightAngle =
        SIMD3<Float>(1, 0.965, 0.885) * (0.5 * sqrt(0.5) * (1.42 + 0.45 * (1 - sqrt(0.5))))

    @Test("窓の形の外では馬に日が当たらない")
    func sunlightPassesOnlyThroughTheGate() throws {
        var scene = try scene(plate(), models: [surface()])
        scene.sun.intensity = 0.5
        let day = Self.halfSunAtHalfRightAngle
        try expectLight(image(scene), day, x: 16)
        let opening = try strip([Float16(0), 1], format: .r16Float)
        scene.plate?.gate = Plate.Gate(
            center: .zero, right: [1, 0, 0], up: normalize([0, 1, -1]), halfWidth: 3, opening: opening)
        let pixels = try image(scene)
        try expectLight(pixels, .zero, x: 16)
        try expectLight(pixels, day * 0.5)
        try expectLight(pixels, day, x: 48)
    }

    @Test("斜めに差す日は、幕を太陽の向きにずらして読む", arguments: [(2, false), (-2, true)] as [(Float, Bool)])
    func sunlightReachesABodyAlongTheSlantOfTheGate(slant: Float, isLit: Bool) throws {
        var scene = try scene(plate(), models: [surface(at: -1)])
        scene.sun.intensity = 0.5
        scene.plate?.gate = Plate.Gate(
            center: .zero, right: [1, 0, slant], up: [0, 2, 0], slantedToward: normalize([-slant, 0, 1]), halfWidth: 3,
            opening: try strip([Float16(0), 1], format: .r16Float))
        try expectLight(image(scene), isLit ? Self.halfSunAtHalfRightAngle : .zero)
    }

    @Test("斜めの幕でも、太陽の向きと合わない軸や、つぶれた軸は断る")
    func rejectsASlantedGateThatDoesNotFollowTheSun() throws {
        let changes: [(inout Plate.Gate) -> Void] = [
            { $0.right = [1, 0, 0] }, { $0.up = [0, 2, 1] }, { $0.up = $0.right }, { $0.right = .zero },
            { $0.right.x = .nan }, { $0.slantedToward = [-2, 0, 1] }, { $0.slantedToward = nil },
        ]
        let gate = try Plate.Gate(
            center: .zero, right: [1, 0, 2], up: [0, 2, 0], slantedToward: normalize([-2, 0, 1]), halfWidth: 3,
            opening: solid(.one))
        for change in changes {
            var plate = try plate()
            plate.gate = gate
            change(&plate.gate!)
            #expect(throws: RenderError.invalidResource) { try image(scene(plate)) }
        }
    }

    @Test("静止物の2枚目の影と手前の覆いを同時に使える")
    func aPlateCoexistsWithBothStillShadowMaps() throws {
        var scene = try scene(plate(coverage: 0.5), models: [surface(at: -1)])
        scene.plate?.lightGrid = try grid(left: 0.25, right: 0.25)
        scene.sun.intensity = 0.5
        scene.sun.shadowCenter = [20, 0, 0]
        let blocker = try renderer.makeModel(mesh: .box(), instances: [Instance(position: [0, 1, 0])])
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        scene.sun.stillShadows = try [
            renderer.stillShadow(
                of: [], over: SunlitArea(center: [20, 0, 0], halfSize: [8, 8]), from: scene.sun, size: 128,
                into: command),
            renderer.stillShadow(
                of: [blocker], over: SunlitArea(center: [0, 0, -1], halfSize: [8, 8]), from: scene.sun, size: 256,
                into: command),
        ]
        command.commit()
        #expect(RasterFeatures(scene, camera) == [.plate, .stillShadows])
        try expectLight(image(scene), .init(repeating: 0.375))
    }

    @Test func theGateScalesTintedBacklightAndVertexAlphaOnlyScalesGridLight() throws {
        var model = try surface()
        model.material.translucency = 0.75
        model.material.transmittedTint = [1, 0.75, 0.25]
        model.material.texture = try solid(.one)
        model.material.alphaCutoff = 0.5
        model.material.surfaceMap = try solid([0.5, 1, 0])
        model.visibleBeyond = 1
        model.vertexColors = try renderer.loader.makeVertexColors(
            Array(repeating: [255, 255, 255, 128], count: 24), alpha: .skyVisibility)
        var plate = try plate()
        plate.lightGrid = try grid(left: 0.5, right: 0.5, alongZ: -0.25)
        plate.gate = Plate.Gate(
            center: .zero, right: [1, 0, 0], up: normalize([0, 1, 1]), halfWidth: 3,
            opening: try strip([Float16(0.5)], format: .r16Float))
        var scene = scene(plate, models: [model])
        scene.sun.azimuth = 180
        scene.sun.intensity = 0.5
        let cosine: Float = sqrt(0.5)
        let sunlight = SIMD3<Float>(1, 0.965, 0.885) * (0.5 * (1.42 + 0.45 * (1 - cosine)))
        let direct = sunlight * model.material.transmittedTint * (0.75 * (0.46 + 0.74 * pow(cosine, 5)))
        let front = SIMD3<Float>(repeating: 0.25)
        let back = model.material.transmittedTint * (0.75 * 0.75)
        let indirect = (front + back) * (0.5 * 128 / 255)
        try expectLight(image(scene), indirect + direct * 0.5)
        scene.plate?.gate = nil
        try expectLight(image(scene), indirect + direct)
    }

    private func panorama(_ level: Float) throws -> EnvironmentMap {
        try renderer.loader.makeEnvironment(
            pixels: Array(repeating: .init(repeating: level), count: 64 * 32), width: 64, height: 32)
    }

    @Test("光の格子の明るい側で馬の拡散光も粗い反射も滑らかな反射も明るくなる", arguments: [true, false])
    func localLightControlsDiffuseAndBothReflections(filtered: Bool) throws {
        var plate = try plate()
        plate.lightGrid = try grid(left: 0.0625, right: 0.5)
        var scene = try scene(plate, models: [surface()])
        scene.environmentMap = try panorama(0.25)
        scene.filtersReflections = filtered
        let diffuse = try image(scene)
        try expectLight(diffuse, .init(repeating: 0.0625), x: 16)
        try expectLight(diffuse, .init(repeating: 0.28125))
        try expectLight(diffuse, .init(repeating: 0.5), x: 48)

        scene.models = [try surface(roughness: 1, metallic: 1)]
        let rough = try image(scene), roughFactor: Float = filtered ? 0.4524 : 0.5
        try expectLight(rough, .init(repeating: 0.0625 * roughFactor), x: 16)
        try expectLight(rough, .init(repeating: 0.5 * roughFactor), x: 48)

        scene.models = [try surface(roughness: 0.1, metallic: 1)]
        let smooth = try image(scene), smoothFactor: Float = filtered ? 0.945 : 0.95
        try expectLight(smooth, .init(repeating: 0.0625 * smoothFactor), x: 16)
        try expectLight(smooth, .init(repeating: 0.25 * smoothFactor), x: 48)
        scene.models[0].material.roughness = 0.8
        let mixed = try image(scene), mixedFactor: Float = filtered ? 0.5604 : 0.6
        try expectLight(mixed, .init(repeating: 0.0625 * mixedFactor), x: 16)
        try expectLight(mixed, .init(repeating: 0.375 * mixedFactor), x: 48)
        scene.models[0].material.roughness = 0.1
        scene.environmentMap = try panorama(0)
        try expectLight(image(scene), .zero, x: 48)
    }

    @Test("法線が同じでも映り込みは反射方向に応じて変わる")
    func reflectionsFollowTheReflectedRay() throws {
        var plate = try plate()
        plate.lightGrid = try grid(left: 0.25, right: 0.25, alongX: 0.4)
        var scene = try scene(plate, models: [surface(roughness: 1, metallic: 1)])
        scene.environmentMap = try panorama(0.5)
        scene.filtersReflections = true
        let offset: Float = 0.4 * 32 / sqrt(65 * 65 + 32 * 32)
        for (roughness, factor): (Float, Float) in [(1, 0.4524), (0.1, 0.945)] {
            scene.models[0].material.roughness = roughness
            let pixels = try image(scene)
            try expectLight(pixels, .init(repeating: (0.25 - offset) * factor), x: 16)
            try expectLight(pixels, .init(repeating: (0.25 + offset) * factor), x: 48)
        }
    }

    @Test("格子は係数を共有したまま移動する")
    func translatedLightFollowsTheHorse() throws {
        let original = try grid(left: 0.125, right: 0.5)
        let moved = original.translated(by: [2, 0, 0])
        #expect(moved.coefficients === original.coefficients)
        #expect(moved.low == [1, -1, -1] && moved.high == [3, 1, 1])
        #expect(original.low == -.one && original.high == .one)
        var scene = try scene(plate(), models: [surface()])
        scene.plate?.lightGrid = original
        try expectLight(image(scene), .init(repeating: 0.3125))
        scene.plate?.lightGrid = moved
        try expectLight(image(scene), .init(repeating: 0.125))
    }

    @Test("光の係数はxが最も速く並び、3軸で補間する")
    func interpolatesAColoredCornerInThreeDimensions() throws {
        var sh = [SIMD4<Float>](repeating: .zero, count: 72)
        sh[3] = SIMD4<Float>(1, 0.5, 0.25, 0) / 0.2820947918
        var plate = try plate()
        plate.lightGrid = try Plate.LightGrid(
            low: [-1, -1.5, -0.5], high: [1, 0.5, 1.5], counts: [2, 2, 2],
            coefficients: renderer.device.buffer(of: sh, label: "One corner"))
        try expectLight(image(scene(plate, models: [surface()])), [0.28125, 0.140625, 0.0703125])
    }

    @Test("馬の接地の暗さと体の遮蔽は格子の光にも掛かる")
    func materialAndBodyOcclusionRemainOnTheHorse() throws {
        var model = try surface()
        model.material.surfaceMap = try solid([0.5, 1, 1])
        var scene = try scene(plate(), models: [model])
        scene.plate?.lightGrid = try grid(left: 0.5, right: 0.5)
        try expectLight(image(scene), .init(repeating: 0.25))
        let part = Capsule(from: [0, 0, 0.5], to: [0, 0, 0.5], startRadius: 0.5, endRadius: 0.5)
        scene.occluders = [Occluder(capsules: [part])]
        try expectLight(image(scene), .init(repeating: 0.25 * exp(-0.95)))
    }

    private func leaves() throws -> Plate {
        var plate = try plate(sunlight: 0.125, nearness: 0, shade: [1, 0.5, 0])
        let halves: [SIMD4<Float16>] = (0..<16).map { .init(repeating: $0 < 8 ? 0.125 : 0.625) }
        plate.pictures.light = try strip(halves, format: .rgba16Float)
        return plate
    }

    @Test("遠景の葉だけが動く")
    func onlyDistantLeavesSway() throws {
        var plate = try leaves()
        func expectMotion(_ plate: Plate) throws {
            try expectLight(image(scene(plate), time: 0.5), .init(repeating: 0.75))
            try expectLight(image(scene(plate), time: 2.25), .init(repeating: 0.25))
        }
        func expectStill(_ plate: Plate) throws {
            #expect(try image(scene(plate), time: 0.5) == image(scene(plate), time: 2.25))
        }
        try expectMotion(plate)
        plate.pictures.nearness = try strip([Float16(0.0625)], format: .r16Float)
        try expectStill(plate)
        plate.swayBeyond = 32
        try expectMotion(plate)
        plate.pictures.shade = try solid([0, 1, 1])
        try expectStill(plate)
        plate.pictures.shade = try solid(.one)
        plate.pictures.nearness = try strip([Float16(0.125)], format: .r16Float)
        try expectStill(plate)
    }

    @Test("揺れた先に手前の物があれば葉は動かさない")
    func leavesDoNotPullForegroundIntoTheDistance() throws {
        var plate = try leaves()
        let depths: [Float16] = (0..<16).map { (7...8).contains($0) ? 0 : 0.5 }
        plate.pictures.nearness = try strip(depths, format: .r16Float)
        try expectLight(image(scene(plate), time: 0.5), .init(repeating: 0.5))
        try expectLight(image(scene(plate), time: 2.25), .init(repeating: 0.5))
    }

    @Test("カメラを振ると板を見る位置が変わり、視点が1mmを超えてずれると断る")
    func aFixedEyeCanLookAround() throws {
        var plate = try leaves()
        plate.pictures.shade = try solid(.zero)
        let scene = scene(plate)
        var view = camera
        view.target.x = -2
        try expectLight(image(scene, from: view), .init(repeating: 0.25))
        view.target.x = 2
        view.position.x = 0.001
        try expectLight(image(scene, from: view), .init(repeating: 0.75))
        view.position.y = 0.0005
        #expect(throws: RenderError.invalidResource) { try image(scene, from: view) }
        view = camera
        view.orthographicHeight = 4
        #expect(throws: RenderError.invalidResource) { try image(scene, from: view) }
    }

    @Test("間違った大きさの格子は作れない")
    func rejectsMismatchedCountsLengthsAndBounds() throws {
        let buffer = try grid().coefficients
        for counts: SIMD3<Int> in [[2, 2, 3], [2, 2, 1], [0, 2, 2], [-1, 2, 2], [.max, 2, 2]] {
            #expect(throws: RenderError.invalidResource) {
                try Plate.LightGrid(low: .zero, high: .one, counts: counts, coefficients: buffer)
            }
        }
        for high: SIMD3<Float> in [[1, 0, 1], [-1, 1, 1], [.nan, 1, 1], [1, 1, .infinity]] {
            #expect(throws: RenderError.invalidResource) {
                try Plate.LightGrid(low: .zero, high: high, counts: [2, 2, 2], coefficients: buffer)
            }
        }
        var values = [SIMD4<Float>](repeating: .zero, count: 72)
        values[71].z = .nan
        let malformed = try renderer.device.buffer(of: values, label: "Invalid plate light")
        #expect(throws: RenderError.invalidResource) {
            try Plate.LightGrid(low: .zero, high: .one, counts: [2, 2, 2], coefficients: malformed)
        }
    }

    @Test("不正な軸、距離、陰、画像を断る")
    func rejectsInvalidPlateInputs() throws {
        var original = try plate()
        original.gate = Plate.Gate(
            center: .zero, right: camera.right, up: camera.up, halfWidth: 1, opening: try solid(.one))
        let bad = Capsule(from: .zero, to: .one, startRadius: 0, endRadius: 0.1)
        let invalid = Plate.Nod(headCapsule: bad, neckCapsule: bad, head: 1, neck: 1, leaning: 0)
        let integer = try renderer.device.texture("Integer", .r32Uint, 1, 1, usage: .shaderRead)
        let changes: [(inout Plate) -> Void] = [
            { $0.lens.eye.x = .nan }, { $0.lens.right.x = 2 }, { $0.lens.up = $0.lens.forward },
            { $0.lens.forward = $0.lens.right }, { $0.lens.forward.y = .infinity },
            { $0.lens.projection = .flat(halfWidth: 1, halfHeight: 0) }, { $0.gate?.right = [0, 1, 0] },
            { $0.gate?.halfWidth = -1 }, { $0.gate?.center.z = .nan }, { $0.pictures.reach = 0 },
            { $0.pictures.reach = .infinity }, { $0.bounce = 1.1 }, { $0.swayBeyond = 0 },
            { $0.swayBeyond = .nan }, { $0.shadow = .baked(stance: -2) }, { $0.shadow = .baked(stance: .nan) },
            { $0.shadow = .baked(stance: 0, nod: invalid) },
            { $0.lightGrid = $0.lightGrid.translated(by: [0, .infinity, 0]) }, { $0.pictures.light = integer },
        ]
        for change in changes {
            var plate = original
            change(&plate)
            #expect(throws: RenderError.invalidResource) { try image(scene(plate)) }
        }
    }

    @Test("板と海や雲の併用、レイトレーシングを断る")
    func rejectsOceanCloudsAndRayTracing() throws {
        var scene = try scene(plate(), models: [surface()])
        scene.ocean = Ocean()
        #expect(throws: RenderError.invalidResource) { try image(scene) }
        scene.ocean = nil
        scene.clouds = CloudLayer(base: 500, thickness: 100)
        #expect(throws: RenderError.invalidResource) { try image(scene) }
        scene.clouds = nil
        guard renderer.supportsPathTracing else { return }
        #expect(throws: RenderError.invalidTrace) {
            try renderer.makePathTracer(scene, camera: camera, width: 32, height: 32)
        }
    }

    @Test("板を外すと元のパイプラインと画素に戻る")
    func removingThePlateRestoresTheScene() throws {
        let plate = try plate()
        var scene = Scene(models: [try surface()], haze: 0)
        scene.environment = [0.2, 0.3, 0.4]
        let original = try image(scene)
        #expect(try renderer.pipelines.lighting(RasterFeatures(scene, camera)) === renderer.pipelines.lighting)
        scene.plate = plate
        let features = RasterFeatures(scene, camera)
        #expect(features == .plate)
        #expect(features.geometry.isEmpty)
        #expect(try image(scene) != original)
        scene.plate = nil
        #expect(try image(scene) == original)
    }
}
