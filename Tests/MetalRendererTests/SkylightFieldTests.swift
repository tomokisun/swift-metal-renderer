import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer

struct SkylightFieldTests {
    private typealias Half4 = SIMD4<Float16>
    private let renderer: Renderer
    private let up = V3(0, 1, 0)
    private let front = V3(0, 0, 1)
    private let sky = V3(0.26, 0.4, 0.56)
    private let sunColor = V3(1, 0.965, 0.885)
    private let point = V3(0, 1, 0)

    init() throws { renderer = try Renderer(quality: .fast) }

    private func data<T>(_ values: [T]) -> Data {
        values.withUnsafeBytes { Data($0) }
    }

    private func grid(
        low: SIMD2<Float> = [-4, -4], spacing: Float = 4, count: SIMD2<Int> = [3, 3],
        heights: [Float] = [0.3, 1.5, 4], ground: [Float]? = nil,
        coefficients: (Int, Int, Int, Int) -> (V4, V4)
    ) throws -> SkylightField {
        var sky: [Half4] = [], sun: [Half4] = []
        for band in 0..<9 {
            for y in heights.indices {
                for z in 0..<count.y {
                    for x in 0..<count.x {
                        let (ambient, solar) = coefficients(band, x, y, z)
                        sky.append(Half4(ambient))
                        sun.append(Half4(solar))
                    }
                }
            }
        }
        let floor = ground ?? Array(repeating: 0, count: count.x * count.y)
        return try renderer.loader.makeSkylightField(
            low: low, spacing: spacing, count: count, heights: heights,
            ground: data(floor), sky: data(sky), sun: data(sun))
    }

    private func field(visibility: Float = 1, skyBounce: V3 = .zero, sunBounce: V3 = .zero) throws -> SkylightField {
        try grid { k, _, _, _ in
            let even: Float = k == 0 ? 0.5 / 0.2820947918 : 0
            let odd: Float = k == 2 ? 0.5 / 0.488602512 : 0
            return (V4(skyBounce * (even - odd), visibility * (even + odd)), V4(sunBounce * (even - odd), 0))
        }
    }

    private func scene(
        _ field: SkylightField?, at p: V3 = [0, 1, 0], facing n: V3 = [0, 1, 0], sun: Float = 0
    ) throws -> Scene {
        var material = Material(roughness: 1)
        material.specular = 0
        var surface = try renderer.makeModel(mesh: .box(size: [10, 10, 1]), material: material)
        surface.transform = Instance(position: p - 0.5 * n, rotation: simd_quatf(from: front, to: n))
        surface.castsShadow = false
        var scene = Scene(models: [surface], sun: Sun(azimuth: 0, elevation: 90, intensity: sun), haze: 0)
        scene.skylightField = field
        scene.environment = sky
        return scene
    }

    private func image(_ scene: Scene, at p: V3 = [0, 1, 0], facing n: V3 = [0, 1, 0]) throws -> Data {
        let camera = Camera(position: p + n * 4, target: p, fieldOfView: 45, far: 100)
        let image = try renderer.snapshot(scene, camera: camera, width: 65, height: 65)
        return try #require(image.dataProvider?.data) as Data
    }

    private func expectLight(
        _ scene: Scene, _ linear: V3, at p: V3 = [0, 1, 0], facing n: V3 = [0, 1, 0],
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        var reference = Scene()
        reference.environment = linear
        let actual = try image(scene, at: p, facing: n)
        let expected = try image(reference, at: p, facing: n)
        let center = (32 * 65 + 32) * 4
        for i in center..<(center + 3) {
            #expect(abs(Int(actual[i]) - Int(expected[i])) <= 2, sourceLocation: sourceLocation)
        }
    }

    private func panorama(above: V3, below: V3, width: Int = 128, height: Int = 64) throws -> EnvironmentMap {
        let pixels = (0..<(width * height)).map { $0 / width < height / 2 ? above : below }
        return try renderer.loader.makeEnvironment(pixels: pixels, width: width, height: height)
    }

    @Test func openFieldSeesOnlyTheUpperHemisphere() throws {
        let open = try field()
        let blackGround = try panorama(above: sky, below: .zero)
        var luminousGround = try panorama(above: sky * 2, below: [8, 1, 4])
        luminousGround.intensity = 0.5
        for normal in [up, front, -up, V3(0, -0.6, 0.8)] {
            var lit = try scene(open, facing: normal)
            let expected = sky * (0.5 + 0.5 * normal.y)
            try expectLight(lit, expected, facing: normal)
            lit.environmentMap = luminousGround
            try expectLight(lit, expected, facing: normal)
            lit.skylightField = nil
            lit.environmentMap = blackGround
            try expectLight(lit, expected, facing: normal)
        }
    }

    @Test func halfSkyDoesNotReduceTheSun() throws {
        var lit = try scene(field(visibility: 0.5))
        try expectLight(lit, sky * 0.5)
        lit.sun.intensity = 0.25
        try expectLight(lit, sky * 0.5 + sunColor * (0.25 * 1.42))
        lit.skylightField = try field(visibility: 0)
        try expectLight(lit, sunColor * (0.25 * 1.42))
    }

    @Test func smallAndOddPanoramasKeepTheHorizonOutOfTheGround() throws {
        var lit = try scene(field(), facing: front)
        lit.environmentMap = try panorama(above: sky, below: [6, 7, 8], width: 2, height: 2)
        try expectLight(lit, sky * 0.5, facing: front)
        let pixels = (0..<15).map { $0 < 10 ? sky : V3(8, 6, 4) }
        lit.environmentMap = try renderer.loader.makeEnvironment(pixels: pixels, width: 5, height: 3)
        try expectLight(lit, sky * 0.5, facing: front)
    }

    private func projectedSkyAlongZ(sun: Sun) throws -> V3 {
        let sky = renderer.sky.texture
        let rowBytes = sky.width * MemoryLayout<Half4>.stride
        let bytes = try #require(renderer.device.makeBuffer(length: rowBytes * sky.height, options: .storageModeShared))
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(
            from: sky, sourceSlice: 0, sourceLevel: 0, sourceOrigin: .init(),
            sourceSize: MTLSize(width: sky.width, height: sky.height, depth: 1), to: bytes,
            destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: bytes.length)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        let colors = bytes.contents().assumingMemoryBound(to: Half4.self)
        let azimuth = Double(sun.azimuth) * .pi / 180
        var total = SIMD3<Double>.zero
        for row in 0..<sky.height {
            let t = (Double(row) + 0.5) / Double(sky.height)
            let horizontal = sqrt(1 - t * t * t * t)
            for column in 0..<sky.width {
                let phi = (Double(column) + 0.5) * .pi / Double(sky.width)
                let pixel = colors[row * sky.width + column]
                let radiance = SIMD3<Double>(Double(pixel.x), Double(pixel.y), Double(pixel.z))
                for angle in [azimuth - phi, azimuth + phi] {
                    let z = horizontal * cos(angle)
                    let legendre2 = (3 * z * z - 1) / 2
                    let kernel = 1 + 2 * z + 1.25 * legendre2
                    total += radiance * (kernel * t)
                }
            }
        }
        return V3(total / Double(2 * sky.width * sky.height))
    }

    @Test func proceduralSkyFollowsAzimuthAndIntensityWithoutDirectSunOnTheReceiver() throws {
        var lit = try scene(field(), facing: front, sun: 0.8)
        lit.environment = nil
        lit.sun.elevation = 25
        lit.sun.azimuth = 180
        let away = try image(lit, facing: front)
        try expectLight(lit, projectedSkyAlongZ(sun: lit.sun), facing: front)
        lit.sun.azimuth = 100
        let across = try image(lit, facing: front)
        try expectLight(lit, projectedSkyAlongZ(sun: lit.sun), facing: front)
        #expect(across != away)
        lit.sun.azimuth = 180
        #expect(try image(lit, facing: front) == away)
        lit.sun.intensity = 0
        try expectLight(lit, .zero, facing: front)
    }

    @Test func groundReflectsSunlightWithPiOnlyOntoTheDownwardFace() throws {
        let green = V3(0, 0.125, 0)
        let light = try field(visibility: 0, sunBounce: green)
        let sun = sunColor * (0.25 * 1.42)
        try expectLight(scene(light, sun: 0.25), sun)
        try expectLight(scene(light, facing: -up, sun: 0.25), green * sun * .pi, facing: -up)
        try expectLight(scene(light, facing: -up), .zero, facing: -up)
        try expectLight(scene(light, facing: front, sun: 0.25), green * sun * (.pi * 0.5), facing: front)
    }

    @Test func vertexVisibilityReplacesTheGridRatioWithoutAttenuatingBounce() throws {
        for (alpha, ratio) in [(UInt8(128), Float(0.7)), (204, 0), (0, 1)] {
            var lit = try scene(field(visibility: ratio))
            let colors = [SIMD4<UInt8>](repeating: [255, 255, 255, alpha], count: 24)
            let visibility = Float(alpha) / 255
            lit.models[0].vertexColors = try renderer.loader.makeVertexColors(colors, alpha: .skyVisibility)
            try expectLight(lit, sky * visibility)
            lit.models[0].vertexColors?.alpha = .ignored
            try expectLight(lit, sky * ratio)
            let ambient = V3(0.1, 0.45, 0.2), solar = V3(0.025, 0.1, 0.05)
            lit = try scene(field(visibility: ratio, skyBounce: ambient, sunBounce: solar), facing: front, sun: 0.2)
            lit.models[0].vertexColors = try renderer.loader.makeVertexColors(colors, alpha: .skyVisibility)
            let bounce = ambient * sky + solar * sunColor * (.pi * 1.42 * 0.2)
            try expectLight(lit, (sky * visibility + bounce) * 0.5, facing: front)
        }
    }

    @Test func fadesOverOneCellBeyondEachBoundary() throws {
        let dark = try field(visibility: 0)
        for step in 0...8 {
            let t = Float(step) / 8
            let weight = t * t * (3 - 2 * t)
            for p: V3 in [[4 + t * 4, 1, 0], [0, 1, -4 - t * 4], [0, 4 + 2.5 * t, 0]] {
                try expectLight(scene(dark, at: p), sky * weight, at: p)
            }
        }
        let outside = V3(-12, 1, 2)
        for n in [up, front, -up] {
            var lit = try scene(dark, at: outside, facing: n, sun: 0.5)
            lit.environmentMap = try panorama(above: sky, below: [0.5, 0, 0.2])
            let withField = try image(lit, at: outside, facing: n)
            lit.skylightField = nil
            #expect(try image(lit, at: outside, facing: n) == withField)
        }
    }

    @Test func terrainRelativeHeightAndAllThreeAxesInterpolateInFileOrder() throws {
        let ground: [Float] = [0, 2, 4, 4, 6, 8]
        let heights: [Float] = [0.3, 1.5, 4, 9, 18, 28, 40]
        let grid = try grid(low: .zero, spacing: 4, count: [3, 2], heights: heights, ground: ground) { k, x, y, z in
            let rgb = V3(Float(x) * 0.3, Float(y) * 0.125, Float(z))
            return (k == 0 ? V4(rgb / 0.2820947918, 0) : .zero, .zero)
        }
        for (height, index): (Float, Float) in [(0, 0), (0.9, 0.5), (2.75, 1.5), (18, 4), (31, 5.25), (40, 6)] {
            let p = V3(5, 5.5 + height, 3)
            let expected = V3(1.25 * 0.3, index * 0.125, 0.75) * sky
            try expectLight(scene(grid, at: p), expected, at: p)
        }
    }

    @Test func aNearlyDownwardNormalCannotAmplifySkyRinging() throws {
        let light = try grid { k, _, _, _ in
            (k == 0 ? V4(0, 0, 0, 0.01 / 0.2820947918) : .zero, .zero)
        }
        let n = normalize(V3(0, -1, 0.002))
        try expectLight(scene(light, facing: n), .zero, facing: n)
    }

    @Test func translucentSurfaceReceivesBothHemispheresAndBothBounces() throws {
        let n = V3(0, 0.6, 0.8)
        let ambient = V3(0.3, 0.6, 0.2), solar = V3(0.1, 0.15, 0.04)
        let grid = try field(visibility: 0.7, skyBounce: ambient, sunBounce: solar)
        var lit = try scene(grid, facing: n, sun: 0.15)
        let sun = sunColor * (0.15 * 1.42)
        let bounce = sky * ambient + sun * solar * .pi
        let light = sky * (0.7 * 0.8) + bounce * 0.2 + sun * n.y
        let back = sky * (0.7 * 0.2) + bounce * 0.8
        try expectLight(lit, light, facing: n)
        let tint = V3(1, 0.5, 0.2)
        lit.models[0].material.translucency = 0.65
        lit.models[0].material.transmittedTint = tint
        try expectLight(lit, light + back * tint * 0.65, facing: n)
    }

    @Test func rotatingThePanoramaDoesNotRotateWorldSpaceBounce() throws {
        let east = V3(1, 0, 0)
        let light = try grid { k, _, _, _ in
            let x: Float = k == 1 ? 0.25 / 0.488602512 : 0
            let visibility: Float = k == 0 ? 0.5 / 0.2820947918 : 0
            return (V4(V3(repeating: x), visibility), .zero)
        }
        var lit = try scene(light, facing: east)
        let pixels: [V3] = (0..<(128 * 64)).map { i in
            if i / 128 >= 32 { return [4, 2, 8] }
            return i % 128 >= 64 ? sky : .zero
        }
        lit.environmentMap = try renderer.loader.makeEnvironment(pixels: pixels, width: 128, height: 64)
        try expectLight(lit, sky * (0.5 + 0.125), facing: east)
        lit.environmentMap?.rotation = 180
        try expectLight(lit, sky * 0.125, facing: east)
    }

    @Test func polishedAndRoughMetalUseTheReflectedDirection() throws {
        let level = V3(repeating: 0.25)
        let light = try grid { k, _, _, _ in
            let value: Float = k == 0 ? 1 / 0.2820947918 : k == 1 ? 1 / 0.488602512 : 0
            return (V4(V3(repeating: value), 0), .zero)
        }
        var lit = try scene(light, facing: front)
        lit.environmentMap = try panorama(above: level, below: level)
        lit.models[0].material.metallic = 1
        let left = V3(-0.6, 0, 0.8), right = V3(0.6, 0, 0.8)
        for filtered in [true, false] {
            lit.filtersReflections = filtered
            lit.models[0].material.roughness = 0.1
            let smooth: Float = filtered ? 0.945 : 0.95
            try expectLight(lit, level * smooth, facing: left)
            try expectLight(lit, level * (0.4 * smooth), facing: right)
            lit.models[0].material.roughness = 1
            let rough: Float = filtered ? 0.4524 : 0.5
            try expectLight(lit, level * (1.6 * rough), facing: left)
            try expectLight(lit, level * (0.4 * rough), facing: right)
        }
    }

    private func solid(_ rgb: V3) throws -> MTLTexture {
        let texture = try renderer.device.texture(
            "Test material", .rgba16Float, 1, 1, usage: .shaderRead, storage: .shared)
        var value = Half4(V4(rgb, 1))
        texture.replace(
            region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &value,
            bytesPerRow: MemoryLayout<Half4>.stride)
        return texture
    }

    @Test func staticVisibilityCoexistsWithCutoutsTransmissionMaterialAndBodyOcclusionAndStillShadows() throws {
        let ambient = V3(0.2, 0.4, 0.125), solar = V3(0.05, 0.12, 0.04)
        var lit = try scene(field(visibility: 0, skyBounce: ambient, sunBounce: solar), sun: 0.2)
        lit.models[0].visibleBeyond = 1
        lit.models[0].material.texture = try solid(.one)
        lit.models[0].material.alphaCutoff = 0.5
        lit.models[0].material.translucency = 0.5
        lit.models[0].material.surfaceMap = try solid([0.5, 1, 1])
        lit.models[0].vertexColors = try renderer.loader.makeVertexColors(
            Array(repeating: [255, 255, 255, 204], count: 24), alpha: .skyVisibility)
        let cap = Capsule(from: [0, 1.5, 0], to: [0, 1.5, 0], startRadius: 0.5, endRadius: 0.5)
        lit.occluders = [Occluder(capsules: [cap])]
        lit.bakedLight = BakedLight(fill: .one, lamps: [])
        lit.sun.shadowCenter = [100, 0, 0]
        let blocker = try renderer.makeModel(mesh: .box(), instances: [Instance(position: [0, 3, 0])])
        let command = try #require(renderer.commandQueue.makeCommandBuffer())
        let area = SunlitArea(center: point, halfSize: [12, 12])
        lit.sun.stillShadows = try [
            renderer.stillShadow(of: [blocker], over: area, from: lit.sun, size: 256, into: command)
        ]
        command.commit()
        let sunlight = sunColor * (1.42 * 0.2)
        let back = sky * ambient + solar * sunlight * .pi
        let expected = (sky * 0.8 + back * 0.5) * (0.5 * exp(-0.95))
        try expectLight(lit, expected)
        lit.sun.stillShadows = []
        try expectLight(lit, expected + sunlight)
    }

    @Test func singleProbeKeepsAllNineBandsSeparate() throws {
        let light = try grid(low: .zero, count: [1, 1], heights: [1]) { k, _, _, _ in
            (V4(0.07, 0.06, 0.05, 0) * (k == 0 ? 12 : Float(k) * 0.5), .zero)
        }
        let n = normalize(V3(1, 2, 3))
        var factor: Float = 12 * 0.2820947918
        factor += 0.488602512 * (0.5 * n.x + n.y + 1.5 * n.z)
        factor += 1.09254843 * (2 * n.x * n.y + 2.5 * n.y * n.z + 3.5 * n.x * n.z)
        factor += 0.315391565 * 3 * (3 * n.z * n.z - 1)
        factor += 0.546274215 * 4 * (n.x * n.x - n.y * n.y)
        try expectLight(scene(light, facing: n), sky * V3(0.07, 0.06, 0.05) * factor, facing: n)
    }

    @Test func removingTheFieldRestoresTheOriginalPipelinesAndPixels() throws {
        let camera = Camera(position: [0, 5, 0], target: point)
        var lit = try scene(nil)
        let original = try image(lit)
        let pipelines = renderer.pipelines
        #expect(RasterFeatures(lit, camera).isEmpty)
        #expect(RasterFeatures.skylightField.rawValue == 1 << 9)
        lit.skylightField = try field(visibility: 0.3)
        #expect(RasterFeatures(lit, camera) == .skylightField)
        #expect(try image(lit) != original)
        lit.skylightField = nil
        let features = RasterFeatures(lit, camera)
        #expect(try pipelines.lighting(features) === pipelines.lighting)
        #expect(try pipelines.pipeline(for: lit.models[0], shadows: false, features: features) === pipelines.geometry)
        #expect(try image(lit) == original)
    }

    @Test func rejectsPlatesAndTracing() throws {
        let camera = Camera(position: [0, 5, 0], target: point)
        var lit = try scene(field())
        if renderer.supportsPathTracing {
            #expect(throws: RenderError.invalidTrace) {
                try renderer.makePathTracer(lit, camera: camera, width: 32, height: 32)
            }
        }
        if renderer.supportsLiveTracing {
            #expect(throws: RenderError.invalidTrace) {
                try renderer.makeLiveTracer(lit, camera: camera, width: 128, height: 128)
            }
        }
        let texture = try solid(.one)
        let coefficients = try renderer.device.buffer(of: [V4](repeating: .zero, count: 9), label: "Plate")
        lit.plate = try Plate(
            lens: .init(
                eye: camera.position, right: camera.right, up: camera.up, forward: camera.forward,
                projection: .flat(halfWidth: 1, halfHeight: 1)),
            pictures: .init(light: texture, sunlight: texture, nearness: texture, shade: texture, reach: 1),
            lightGrid: .init(low: -.one, high: .one, counts: .one, coefficients: coefficients), shadow: .bodies)
        #expect(throws: RenderError.invalidResource) { try renderer.validate(lit) }
        lit.skylightField = nil
        try renderer.validate(lit)
    }

    @Test func rejectsWrongLengthsNonfiniteValuesAndInvalidDimensions() throws {
        let zero = data([Half4](repeating: .zero, count: 9))
        let flat = data([Float.zero])
        func make(
            low: SIMD2<Float> = .zero, spacing: Float = 1, count: SIMD2<Int> = .one,
            heights: [Float] = [0.3], ground: Data? = nil, sky: Data? = nil, sun: Data? = nil
        ) throws -> SkylightField {
            try renderer.loader.makeSkylightField(
                low: low, spacing: spacing, count: count, heights: heights, ground: ground ?? flat,
                sky: sky ?? zero, sun: sun ?? zero)
        }
        let valid = try make()
        #expect(valid.isValid(on: renderer.device))
        #if os(macOS)
        for other in MTLCopyAllDevices() where other !== renderer.device {
            #expect(!valid.isValid(on: other))
        }
        #endif
        #expect(throws: RenderError.invalidResource) { try make(low: [0, .nan]) }
        for spacing: Float in [0, -1, .infinity, .nan] {
            #expect(throws: RenderError.invalidResource) { try make(spacing: spacing) }
        }
        for count: SIMD2<Int> in [[0, 1], [1, -1], [Int.max, 2], [1, Int.max], [2, 1]] {
            #expect(throws: RenderError.invalidResource) { try make(count: count) }
        }
        for heights: [Float] in [[], [.nan], [.infinity], [1, 1], [2, 1]] {
            let bytes = Data(count: heights.count * zero.count)
            #expect(throws: RenderError.invalidResource) { try make(heights: heights, sky: bytes, sun: bytes) }
        }
        #expect(throws: RenderError.invalidResource) { try make(ground: data([Float.nan])) }
        #expect(throws: RenderError.invalidResource) { try make(ground: flat.dropLast()) }
        var bad = [Half4](repeating: .zero, count: 9)
        bad[8].w = .infinity
        for bytes in [zero.dropLast(), zero + Data([0]), data(bad)] {
            #expect(throws: RenderError.invalidResource) { try make(sky: bytes) }
            #expect(throws: RenderError.invalidResource) { try make(sun: bytes) }
        }
    }
}
