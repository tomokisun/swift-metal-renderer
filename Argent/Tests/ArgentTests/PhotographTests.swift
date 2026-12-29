import Foundation
import Metal
import Testing
import simd
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct PhotographTests {
    enum Filtering: CaseIterable, Sendable { case none, regular, adaptive }
    @Test(arguments: Development.allCases, Filtering.allCases)
    func tilesMatchOnePass(process: Development, filtering: Filtering) throws {
        let denoise = filtering != .none
        let engine = try Fixture.gpu.get()
        var scene = Stage()
        let wood = scene.register(Substance(.walnut, [0.34, 0.105, 0.044], roughness: 0.55))
        let sphere = scene.register(Substance(.turned, [0.7, 0.64, 0.399], roughness: 0.21, metal: 0.86))
        scene.square(z: 0, r: 120, material: wood)
        try scene.place(.sphere(radius: 5, segments: 42), surface: sphere, at: [-1.3, 1.2, 7])
        scene.ambient = [0.07, 0.09, 0.15]
        scene.panels = [Fixture.lamp(offset: 8, power: [1.4, 1.35, 1.25])]
        let subject = try engine.prepare(scene)
        let size = RenderSize(93, 61)
        var pose = Fixture.camera(gate: 35)
        pose.fStop = 5.6
        pose.focusMM = 91
        pose.distortion = -0.016
        pose.aberration = 0.0004
        var end = pose
        end.eye.x += 1.44
        end.aim.y -= 0.36
        let film = try subject.camera(pose, size: size, maxBounces: 4)
        try film.reset(pose, shutterEnd: end)
        film.grainFrame = 7
        film.denoise = denoise
        film.adaptiveDenoising = filtering == .adaptive
        film.printSettings = Exposure(ev: 0.43, iso: 160, halo: 0.109, development: process)
        try film.expose(samples: 17)
        let photo = try film.snapshot()
        let expected = try #require(photo.dataProvider?.data) as Data
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let left = folder.appending(path: "one.exr")
        let right = folder.appending(path: "tile.exr")
        try film.writeEXR(left, fullPrecision: true)
        var options = CaptureOptions(size: size, samples: 17, tileSide: 31)
        options.maxBounces = 4
        options.shutterEnd = end
        options.grainFrame = 7
        options.exposure = film.printSettings
        options.denoise = denoise
        options.adaptiveDenoising = film.adaptiveDenoising
        var updates = [Double]()
        let result = try subject.photograph(pose, options: options, exr: right, fullPrecision: true) {
            updates.append($0)
        }
        let actual = try #require(result.image.dataProvider?.data) as Data
        #expect(result.tileCount == 6)
        #expect(result.gpuSeconds >= 0)
        #expect(updates == updates.sorted())
        #expect(updates.first == 0 && updates.last == 1)
        #expect(result.image.width == size.width && result.image.height == size.height)
        let difference = zip(expected, actual).map { abs(Int($0) - Int($1)) }
        #expect(difference.max() == 0)
        let reference = try Data(contentsOf: left)
        let tiled = try Data(contentsOf: right)
        #expect(reference.elementsEqual(tiled))
    }

    @Test func canceledCaptureLeavesDestinationUntouched() throws {
        struct Canceled: Error {}
        let output = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: output) }
        let image = output.appending(path: "previous.exr")
        let original = Data("previous".utf8)
        try original.write(to: image)
        let subject = try Fixture.gpu.get().prepare(Fixture.field())
        let config = CaptureOptions(size: RenderSize(127, 89), samples: 11, tileSide: 32)
        #expect(throws: Canceled.self) {
            try subject.photograph(Fixture.camera(), options: config, exr: image) { fraction in
                if fraction > 0.27 { throw Canceled() }
            }
        }
        #expect(try Data(contentsOf: image) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == ["previous.exr"])
    }

    @Test func badTileSizeFailsBeforeRendering() throws {
        let options = CaptureOptions(size: RenderSize(63, 62), samples: 2, tileSide: 0)
        #expect(throws: ArgentError.self) { try options.validate() }
    }
}
