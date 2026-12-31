import Foundation
import Testing
import simd
import MetalRenderer

struct FocusTests {
    let renderer: Renderer
    let camera = Camera(position: .zero, target: [0, 0, -1], fieldOfView: 30)

    init() throws { renderer = try Renderer(quality: .balanced) }

    private func post(at place: SIMD3<Float>, width: Float) throws -> Model {
        var glow = Material(color: .zero, roughness: 1)
        glow.emission = [0.6, 0.6, 0.6]
        glow.specular = 0
        return try renderer.makeModel(
            mesh: .box(size: [width, 40, 0.01]), material: glow, instances: [Instance(position: place)])
    }

    private func row(_ models: [Model], focus: Focus?) throws -> [Int] {
        var scene = Scene(models: models, haze: 0)
        scene.environment = .zero
        scene.sun.intensity = 0
        scene.focus = focus
        let image = try renderer.snapshot(scene, camera: camera, width: 256, height: 256)
        let pixels = Array(try #require(image.dataProvider?.data) as Data)
        return (0..<256).map { Int(pixels[(128 * 256 + $0) * 4 + 1]) }
    }

    private func edge(_ levels: [Int]) -> Int { levels.count { (40..<190).contains($0) } }

    @Test func closedApertureKeepsEveryPixel() throws {
        let posts = try [post(at: [-1, 0, -5], width: 1), post(at: [4, 0, -40], width: 6)]
        #expect(try row(posts, focus: nil) == row(posts, focus: Focus(distance: 5, apertureRadius: 0)))
    }

    @Test(arguments: [RenderShortcuts(), .halfPrecisionDefocus])
    func onlyTheFocusedPostStaysSharp(taking shortcuts: RenderShortcuts) throws {
        renderer.shortcuts = shortcuts
        let near = try post(at: [0, 0, -5], width: 1), far = try post(at: [0, 0, -40], width: 8)
        let onNear = Focus(distance: 5, apertureRadius: 0.03), onFar = Focus(distance: 40, apertureRadius: 0.03)
        #expect(try edge(row([near], focus: onNear)) <= 4)
        #expect(try edge(row([far], focus: onFar)) <= 4)
        #expect(try edge(row([far], focus: onNear)) >= 6)
        #expect(try edge(row([near], focus: onFar)) >= 6)
    }

    @Test(arguments: [RenderShortcuts(), .halfPrecisionDefocus, .all])
    func blurryBackgroundDoesNotSpillOverASharpPost(taking shortcuts: RenderShortcuts) throws {
        renderer.shortcuts = shortcuts
        let wall = try post(at: [0, 0, -40], width: 80)
        var dark = try post(at: [0, 0, -5], width: 1)
        dark.material.emission = .zero
        let shown = try row([dark, wall], focus: Focus(distance: 5, apertureRadius: 0.03))
        #expect(shown[118..<138].allSatisfy { $0 < 12 })
    }

    @Test func rejectsImpossibleFocus() throws {
        let wall = try post(at: [0, 0, -40], width: 80)
        #expect(throws: RenderError.invalidResource) {
            try row([wall], focus: Focus(distance: 0, apertureRadius: 0.03))
        }
        #expect(throws: RenderError.invalidResource) {
            try row([wall], focus: Focus(distance: 5, apertureRadius: -1))
        }
    }
}
