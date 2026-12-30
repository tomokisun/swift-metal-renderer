import Foundation
import Testing
import simd
import MetalRenderer

struct OccluderTests {
    let renderer: Renderer
    let camera = Camera(position: [0, 6, 0.01], target: .zero)

    init() throws { renderer = try Renderer(quality: .fast) }

    private func ball(at place: SIMD3<Float>, radius: Float = 0.5) -> Occluder {
        Occluder(capsules: [Capsule(from: place, to: place, startRadius: radius, endRadius: radius)])
    }

    private func ground(_ occluders: [Occluder], change: (inout Scene) throws -> Void = { _ in }) throws -> [UInt8] {
        let floor = try renderer.makeModel(
            mesh: .box(size: [20, 1, 20]), material: Material(color: [0.5, 0.5, 0.5], roughness: 1),
            instances: [Instance(position: [0, -0.5, 0])])
        var scene = Scene(models: [floor], haze: 0)
        scene.environment = [0.5, 0.5, 0.5]
        scene.sun.intensity = 0
        scene.occluders = occluders
        try change(&scene)
        let image = try renderer.snapshot(scene, camera: camera, width: 128, height: 128)
        return Array(try #require(image.dataProvider?.data) as Data)
    }

    private func level(_ pixels: [UInt8], x: Int = 64, y: Int = 64) -> Int { Int(pixels[(y * 128 + x) * 4 + 1]) }

    @Test func noCapsulesLeaveEveryPixelUnchanged() throws {
        #expect(try ground([]) == ground([Occluder(capsules: [])]))
    }

    @Test func shadeFadesAsTheBodyRises() throws {
        let clear = level(try ground([]))
        let levels = try [0.5, 1, 2, 4].map { level(try ground([ball(at: [0, $0, 0])])) }
        #expect(levels[0] < levels[1] && levels[1] < levels[2] && levels[2] < levels[3])
        #expect(levels[3] == clear)
    }

    @Test func shadeFadesAwayFromTheBody() throws {
        let pixels = try ground([ball(at: [0, 0.6, 0])])
        #expect(level(pixels, x: 64) < level(pixels, x: 80))
        #expect(level(pixels, x: 80) < level(pixels, x: 120))
    }

    @Test func directSunlightIgnoresTheBody() throws {
        func sunlit(_ scene: inout Scene) {
            scene.environment = .zero
            scene.sun = Sun(azimuth: 0, elevation: 60)
        }
        #expect(try ground([], change: sunlit) == ground([ball(at: [0, 0.6, 0])], change: sunlit))
    }

    @Test func bodyDoesNotDimItsOwnSkin() throws {
        let place = SIMD3<Float>(0, 2, 0)
        let shell = try renderer.makeModel(mesh: .sphere(radius: 0.52), instances: [Instance(position: place)])
        func shown(_ occluders: [Occluder]) throws -> Int {
            level(try ground(occluders) { $0.models.append(shell) })
        }
        #expect(try shown([]) == shown([ball(at: place)]))
        #expect(try shown([ball(at: [0, 3, 0])]) < shown([]))
    }

    @Test func shadeFallsOnTheSideFacingAwayFromTheLight() throws {
        let width = 64, height = 32
        let panorama = (0..<width * height).map { index -> SIMD3<Float> in
            (24..<40).contains(index % width) ? [4, 4, 4] : [0.1, 0.1, 0.1]
        }
        let map = try renderer.loader.makeEnvironment(pixels: panorama, width: width, height: height)
        let lit = try ground([ball(at: [0, 0.6, 0])]) { $0.environmentMap = map }
        let clear = try ground([]) { $0.environmentMap = map }
        let towardLight = level(clear, y: 44) - level(lit, y: 44), beyond = level(clear, y: 84) - level(lit, y: 84)
        #expect(beyond > towardLight)
    }

    @Test func rejectsTooManyAndMalformedBodies() throws {
        let body = ball(at: [0, 1, 0])
        #expect(throws: RenderError.invalidResource) { try ground(Array(repeating: body, count: 33)) }
        #expect(throws: RenderError.invalidResource) {
            try ground([Occluder(capsules: Array(repeating: body.capsules[0], count: 129))])
        }
        #expect(throws: RenderError.invalidResource) { try ground([ball(at: [0, 1, 0], radius: -1)]) }
        #expect(throws: RenderError.invalidResource) { try ground([ball(at: [.nan, 1, 0])]) }
    }
}
