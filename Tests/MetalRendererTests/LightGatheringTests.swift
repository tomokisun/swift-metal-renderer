import CoreGraphics
import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer

struct LightGatheringTests {
    let renderer: Renderer
    let size = SIMD2(240, 160)
    let sun = Sun(azimuth: 60, elevation: 34, shadowRadius: 9, angularRadius: 0.27)

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func levels(_ image: CGImage) throws -> [Float] {
        let pixels = Array(try #require(image.dataProvider?.data) as Data)
        return stride(from: 1, to: pixels.count, by: 4).map { Float(pixels[$0]) }
    }

    private func error(_ a: [Float], _ b: [Float]) -> Float {
        (zip(a, b).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Float(a.count)).squareRoot()
    }

    private func gathered(
        _ count: SampleCount, _ scene: Scene, _ camera: Camera, size: SIMD2<Int>? = nil
    ) throws -> [Float] {
        let size = size ?? self.size
        return try levels(
            renderer.snapshot(gathering: count, width: size.x, height: size.y) { _ in
                ExposureSample(scene: scene, camera: camera, time: 0)
            })
    }

    private func railings() throws -> Scene {
        let post = try renderer.makeModel(
            mesh: .box(size: [0.03, 1, 0.03]), material: Material(color: [0.8, 0.8, 0.75]),
            instances: (0..<40).map {
                Instance(
                    position: [Float($0) * 0.21 - 4, 0.5, 0], rotation: simd_quatf(angle: 0.12, axis: [0, 0, 1]))
            })
        let floor = try renderer.makeModel(
            mesh: .heightField(size: [16, 16], columns: 2, rows: 2) { _, _ in 0 },
            material: Material(color: [0.1, 0.2, 0.06]))
        return Scene(models: [floor, post], sun: sun)
    }

    private let overlook = Camera(position: [0, 2, 6], target: [0, 0.4, 0], fieldOfView: 40)

    private func supersampled(_ scene: Scene, _ camera: Camera) throws -> [Float] {
        let fine = try levels(renderer.snapshot(scene, camera: camera, width: size.x * 8, height: size.y * 8))
        func linear(_ level: Float) -> Float { pow(level / 255, 2.2) }
        return (0..<size.x * size.y).map { index in
            let x = index % size.x * 8, y = index / size.x * 8
            var sum: Float = 0
            for row in y..<y + 8 { for column in x..<x + 8 { sum += linear(fine[row * size.x * 8 + column]) } }
            return 255 * pow(sum / 64, 1 / 2.2)
        }
    }

    @Test func fineLinesComeCloserToTheSupersampledPictureWithEverySample() throws {
        let scene = try railings(), fine = try supersampled(scene, overlook)
        let single = try error(
            levels(renderer.snapshot(scene, camera: overlook, width: size.x, height: size.y)), fine)
        let errors = try [4, 16, 64].map { try error(gathered(#require(SampleCount($0)), scene, overlook), fine) }
        #expect(errors[0] < single)
        #expect(errors[1] < errors[0] && errors[1] < 0.6 * single)
        #expect(errors[2] < errors[1])
    }

    @Test func aSingleSampleIsAnOrdinaryDraw() throws {
        var scene = try railings()
        scene.focus = Focus(distance: 6, apertureRadius: 0.05)
        scene.sun.shadowBlur = ShadowBlur(metersPerMeterOfDrop: 0.02, widestMeters: 0.2)
        renderer.filmResponse = .cinema
        renderer.shortcuts = .all
        let plain = try levels(renderer.snapshot(scene, camera: overlook, width: size.x, height: size.y))
        #expect(try gathered(.one, scene, overlook) == plain)
    }

    @Test func thePictureIsTheSameEveryTimeAndLeavesOrdinaryDrawsAlone() throws {
        let scene = try railings()
        renderer.filmResponse = .cinema
        renderer.shortcuts = .all
        let plain = try levels(renderer.snapshot(scene, camera: overlook, width: size.x, height: size.y))
        let first = try gathered(.sixteen, scene, overlook)
        #expect(try levels(renderer.snapshot(scene, camera: overlook, width: size.x, height: size.y)) == plain)
        #expect(try gathered(.sixteen, scene, overlook) == first)
    }

    private func developed(_ count: SampleCount, _ scene: Scene, onto format: MTLPixelFormat) throws -> MTLTexture {
        let output = try renderer.device.texture(
            "Developed", format, size.x, size.y, usage: .renderTarget, storage: .shared)
        var picture = try renderer.makeGatheringSurface(width: size.x, height: size.y).open(count, onto: output)
        while true {
            switch try renderer.render(scene, camera: overlook, time: 0, through: picture) {
            case let .next(rest, command):
                command.waitUntilCompleted()
                #expect(command.status == .completed)
                picture = rest
            case let .developed(_, command):
                command.waitUntilCompleted()
                #expect(command.status == .completed)
                return output
            }
        }
    }

    @Test(arguments: [1, 16])
    func aHalfFloatOutputKeepsThePictureBeforeItIsRoundedToEightBits(count: Int) throws {
        let scene = try railings(), count = try #require(SampleCount(count))
        renderer.filmResponse = .cinema
        renderer.shortcuts = .all
        let rounded = try levels(developed(count, scene, onto: .bgra8Unorm_srgb).sRGBImage())
        let output = try developed(count, scene, onto: .rgba16Float)
        var light = [Float16](repeating: 0, count: 4 * size.x * size.y)
        light.withUnsafeMutableBytes {
            output.getBytes(
                $0.baseAddress!, bytesPerRow: 8 * size.x, from: MTLRegionMake2D(0, 0, size.x, size.y),
                mipmapLevel: 0)
        }
        let fine = stride(from: 1, to: light.count, by: 4).map { index in
            let linear = Float(light[index])
            return 255 * (linear <= 0.003_130_8 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055)
        }
        #expect(zip(fine, rounded).allSatisfy { abs($0 - $1) < 0.6 })
        #expect(Set(fine).count > 4 * Set(rounded).count)
    }

    private func glow(_ radiance: Float, at place: SIMD3<Float>, width: Float) throws -> Model {
        var glow = Material(color: .zero, roughness: 1)
        glow.emission = SIMD3(repeating: radiance)
        glow.specular = 0
        return try renderer.makeModel(
            mesh: .box(size: [width, 40, 0.01]), material: glow, instances: [Instance(position: place)])
    }

    private func dark(_ models: [Model]) -> Scene {
        var scene = Scene(models: models, haze: 0)
        scene.environment = .zero
        scene.sun.intensity = 0
        return scene
    }

    private let ahead = Camera(position: .zero, target: [0, 0, -1], fieldOfView: 30)

    @Test func lightIsAveragedBeforeTheToneCurve() throws {
        let bright = try gathered(.sixteen, dark([glow(1.2, at: [0, 0, -5], width: 40)]), ahead)
        let half = try gathered(.sixteen, dark([glow(0.6, at: [0, 0, -5], width: 40)]), ahead)
        let wall = try glow(1.2, at: [0, 0, -5], width: 40)
        var turn = 0
        let blinking = try levels(
            renderer.snapshot(gathering: .sixteen, width: size.x, height: size.y) { sample in
                turn += 1
                return ExposureSample(
                    scene: dark(sample.index.isMultiple(of: 2) ? [wall] : []), camera: ahead, time: 0)
            })
        #expect(turn == 16)
        #expect(error(blinking, half) < 0.6)
        #expect(error(blinking, bright.map { $0 / 2 }) > 10)
    }

    @Test(arguments: [Float(0), 2])
    func aGlareInASingleSampleCountsNoMoreThanSixteenTimesWhite(exposure: Float) throws {
        let glare = try glow(1000, at: [0, 0, -5], width: 40), gain = exp2(exposure)
        var steady = try dark([glow(0.25 / gain, at: [0, 0, -5], width: 40)])
        steady.exposure = exposure
        let blinked = try levels(
            renderer.snapshot(gathering: .most, width: size.x, height: size.y) { sample in
                var scene = dark(sample.index == 40 ? [glare] : [])
                scene.exposure = exposure
                return ExposureSample(scene: scene, camera: ahead, time: 0)
            })
        #expect(try error(blinked, gathered(.most, steady, ahead)) < 0.6)
    }

    @Test func samplesShareOutTheOcclusionTapsWithoutChangingTheShadeInACorner() throws {
        var paper = Material(color: SIMD3(repeating: 0.6), roughness: 1)
        paper.specular = 0
        let walls = try renderer.makeModel(
            mesh: .box(size: [1, 1, 1]), material: paper,
            instances: [Instance(position: [0, -0.5, 0]), Instance(position: [0, 0.5, -1])])
        var corner = Scene(models: [walls], haze: 0)
        corner.sun.intensity = 0
        corner.environment = SIMD3(repeating: 0.4)
        let camera = Camera(position: [0, 1, 1.6], target: [0, 0.1, -0.4], fieldOfView: 30)
        let whole = try levels(renderer.snapshot(corner, camera: camera, width: size.x, height: size.y))
        let shared = try gathered(.sixteen, corner, camera)
        let middle = (size.y / 4..<size.y * 3 / 4).map { $0 * size.x + size.x / 2 }
        let gap = middle.map { abs(whole[$0] - shared[$0]) }
        #expect(middle.map { whole[$0] }.max()! > 1.2 * middle.map { whole[$0] }.min()!)
        #expect(gap.reduce(0, +) / Float(gap.count) < 2, "\(gap)")
    }

    @Test func texturesAreReadOneLevelFinerWhereSamplesShareAPixel() throws {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 240, height: 240, mipmapped: true)
        descriptor.storageMode = .shared
        let shades = try #require(renderer.device.makeTexture(descriptor: descriptor))
        for level in 0..<shades.mipmapLevelCount {
            let side = max(1, 240 >> level), shade = UInt8(200 >> min(level, 3))
            shades.replace(
                region: MTLRegionMake2D(0, 0, side, side), mipmapLevel: level,
                withBytes: [UInt8](repeating: shade, count: side * side * 4), bytesPerRow: side * 4)
        }
        var paper = Material(color: .one, roughness: 1)
        paper.specular = 0
        paper.texture = shades
        let scene = try Scene(
            models: [renderer.makeModel(mesh: .box(size: [2, 2, 0.01]), material: paper)], haze: 0)
        var lit = scene
        lit.sun.intensity = 0
        lit.environment = SIMD3(repeating: 0.3)
        let camera = Camera(position: [0, 0, 5], target: .zero, fieldOfView: 30)
        let middle = size.x * size.y / 2 + size.x / 2
        let single = try levels(renderer.snapshot(lit, camera: camera, width: size.x, height: size.y))[middle]
        let shared = try gathered(.sixteen, lit, camera)[middle]
        #expect(shared > 1.25 * single)
    }

    @Test func somethingMovingWhileTheShutterIsOpenIsSmearedEvenly() throws {
        let post = try glow(0.5, at: [0, 0, -5], width: 0.2)
        let row = try levels(
            renderer.snapshot(gathering: .most, width: size.x, height: size.y) { sample in
                var moved = post
                moved.transform.position.x = sample.shutter
                return ExposureSample(scene: dark([moved]), camera: ahead, time: 0)
            })[(size.x * size.y / 2)..<(size.x * (size.y / 2 + 1))]
        let pixelsPerMeter = Float(size.y) / 2 / (5 * tan(.pi / 12))
        let middle = row.startIndex + size.x / 2, reach = Int(0.35 * pixelsPerMeter)
        let inside = row[(middle - reach)...(middle + reach)]
        #expect(inside.min()! > 0.6 * inside.max()!)
        #expect(row[middle] < 0.7 * 188)
        #expect(row[middle + Int(0.65 * pixelsPerMeter)] < 8 && row[middle - Int(0.65 * pixelsPerMeter)] < 8)
    }

    private func edge(_ levels: [Float]) -> Int {
        levels[(size.x * size.y / 2)..<(size.x * (size.y / 2 + 1))].count { (10..<180).contains($0) }
    }

    @Test func theLensGathersWhatIsOutOfFocus() throws {
        let post = try glow(0.4, at: [0, 0, -40], width: 8), aperture: Float = 0.06
        var scene = dark([post])
        scene.focus = Focus(distance: 40, apertureRadius: aperture)
        #expect(try edge(gathered(.most, scene, ahead)) <= 4)
        scene.focus = Focus(distance: 5, apertureRadius: aperture)
        let width = Float(edge(try gathered(.most, scene, ahead)))
        let expected = 2 * 2 * aperture * (1 / 5 - 1 / 40) * Float(size.y) / 2 / tan(.pi / 12)
        #expect(width > 0.6 * expected && width < 1.1 * expected)
    }

    @Test func shadowEdgesWidenWithTheHeightTheyFallFrom() throws {
        func penumbra(from height: Float) throws -> Int {
            let gray = Material(color: [0.5, 0.5, 0.5], roughness: 1)
            let slab = try renderer.makeModel(
                mesh: .box(size: [2, 0.05, 6]), material: gray,
                instances: [Instance(position: [height, height, 0])])
            let floor = try renderer.makeModel(
                mesh: .box(size: [40, 1, 40]), material: gray, instances: [Instance(position: [0, -0.5, 0])])
            var scene = Scene(models: [slab, floor], haze: 0)
            scene.environment = [0.02, 0.02, 0.02]
            scene.sun = Sun(azimuth: 90, elevation: 45, shadowRadius: 8, angularRadius: 2)
            let above = Camera(position: [-1, 9, 0.01], target: [-1, 0, 0], fieldOfView: 30)
            let row = try gathered(.most, scene, above)[(size.x * size.y / 2)..<(size.x * (size.y / 2 + 1))]
            let high = row.max()!, low = row.min()!
            return row.count { $0 > low + 0.1 * (high - low) && $0 < low + 0.9 * (high - low) }
        }
        #expect(try penumbra(from: 4) > 3 * penumbra(from: 0.2))
    }

    @Test func anUnfinishedPictureLeavesNothingBehind() throws {
        let scene = try railings(), whole = try gathered(.sixteen, scene, overlook)
        let output = try renderer.device.texture(
            "Canvas", .bgra8Unorm_srgb, size.x, size.y, usage: .renderTarget, storage: .shared)
        var surface = try renderer.makeGatheringSurface(width: size.x, height: size.y)
        var picture = surface.open(.most, onto: output)
        for _ in 0..<5 {
            guard case let .next(rest, _) = try renderer.render(ahead: scene, overlook, through: picture) else {
                Issue.record("The picture finished early")
                return
            }
            picture = rest
        }
        surface = picture.abandon()
        picture = surface.open(.sixteen, onto: output)
        var drawn = 0
        while true {
            #expect(picture.sample.index == drawn)
            drawn += 1
            switch try renderer.render(ahead: scene, overlook, through: picture) {
            case let .next(rest, _): picture = rest
            case let .developed(_, command):
                command.waitUntilCompleted()
                #expect(drawn == 16)
                #expect(try levels(output.sRGBImage()) == whole)
                return
            }
        }
    }

    private func veil(of hidden: Float) throws -> MTLTexture {
        let veil = try renderer.device.texture(
            "Veil", .rgba16Float, 1, 1, usage: .shaderRead, storage: .shared)
        var texel = SIMD4<Float16>(0, 0, 0, Float16(hidden))
        veil.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &texel, bytesPerRow: 8)
        return veil
    }

    @Test func aSampleCountsOnlyAsFarAsItsVeilLetsItThrough() throws {
        let output = try renderer.device.texture(
            "Canvas", .bgra8Unorm_srgb, size.x, size.y, usage: .renderTarget, storage: .shared)
        let lit = dark([try glow(1.2, at: [0, 0, -5], width: 40)]),
            half = dark([try glow(0.3, at: [0, 0, -5], width: 40)])
        let expected = try gathered(.sixteen, half, ahead)
        var picture = try renderer.makeGatheringSurface(width: size.x, height: size.y).open(.sixteen, onto: output)
        while true {
            let isLit = picture.sample.index.isMultiple(of: 2), veil = try veil(of: isLit ? 0.75 : 0.25)
            var depthSeen = false
            let step = try renderer.render(isLit ? lit : dark([]), camera: ahead, time: 0, through: picture) { _ in
                depthSeen = renderer.depth?.width == size.x
                return veil
            }
            #expect(depthSeen)
            switch consume step {
            case let .next(rest, _): picture = rest
            case let .developed(surface, command):
                command.waitUntilCompleted()
                #expect(surface.light.width == size.x)
                #expect(try error(levels(output.sRGBImage()), expected) < 0.6)
                return
            }
        }
    }

    @Test func impossiblePicturesAreRefused() throws {
        let scene = try railings()
        let output = try renderer.device.texture(
            "Canvas", .bgra8Unorm_srgb, size.x, size.y, usage: .renderTarget, storage: .shared)
        #expect(throws: RenderError.invalidResource) {
            let small = try renderer.makeGatheringSurface(width: 16, height: 16)
            _ = try renderer.render(ahead: scene, overlook, through: small.open(.sixteen, onto: output))
        }
        #expect(throws: RenderError.invalidResource) { _ = try renderer.makeGatheringSurface(width: 0, height: 16) }
        #expect(throws: RenderError.invalidResource) {
            var level = overlook
            level.orthographicHeight = 4
            _ = try gathered(.sixteen, scene, level)
        }
        renderer.mode = .normals
        #expect(throws: RenderError.invalidResource) { _ = try gathered(.sixteen, scene, overlook) }
    }
}

extension Renderer {
    fileprivate func render(ahead scene: Scene, _ camera: Camera, through picture: consuming OpenPicture) throws
        -> GatheringStep
    {
        try render(scene, camera: camera, time: 0, through: picture)
    }
}
