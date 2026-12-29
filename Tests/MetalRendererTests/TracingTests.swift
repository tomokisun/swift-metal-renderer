import Foundation
import Testing
import Metal
import simd
@testable import MetalRenderer
import LandscapeScenes

private func ownsTracing() -> Bool {
    #if targetEnvironment(simulator)
        return false
    #else
        return MTLCreateSystemDefaultDevice()?.supportsRaytracing == true
    #endif
}

private func darkStudio() -> Scene {
    var scene = Scene(sun: Sun(intensity: 0), haze: 0)
    scene.environment = .zero
    return scene
}

private let headOn = Camera(position: [0, 0, 4], target: .zero)

struct TracingTests {
    @Test(.enabled(if: ownsTracing()))
    func cameraCanSeeASkyWithoutAnyGeometry() throws {
        let r = try Renderer(quality: .fast)
        var sky = darkStudio()
        sky.environment = [0.075, 0.31, 0.6]
        let tracer = try r.makePathTracer(sky, camera: headOn, width: 46, height: 25)
        try tracer.refine(samples: 2)
        let pixels = try tracer.linearPixels()
        #expect(pixels.allSatisfy { $0 == SIMD3<Float>(0.075, 0.31, 0.6) })
    }

    @Test(.enabled(if: ownsTracing()))
    func lambertianEnergyAndCameraReset() throws {
        let r = try Renderer(quality: .fast)
        var diffuse = Material(color: [0.125, 0.5, 0.75])
        diffuse.specular = 0
        let m = try r.makeModel(mesh: .box(size: [12, 12, 0.2]), material: diffuse)
        var s = darkStudio()
        s.models = [m]
        s.environment = [2, 1, 0.5]
        let tracer = try r.makePathTracer(
            s, camera: headOn, width: 40, height: 24, settings: TraceSettings(maxDepth: 2))
        #expect(throws: RenderError.invalidTrace) { try tracer.snapshot() }
        try tracer.refine(samples: 4)
        let first = try tracer.linearPixels()
        #expect(tracer.samples == 4)
        let expected: SIMD3<Float> = [0.25, 0.5, 0.375]
        #expect(first.allSatisfy { distance($0, expected) < 0.0003 })
        let lookingAway = Camera(position: [0, 0, 4], target: [0, 0, 5])
        tracer.reset(camera: lookingAway)
        #expect(tracer.samples == 0)
        try tracer.refine(samples: 1)
        let background = try tracer.linearPixels()
        #expect(background[0] == SIMD3<Float>(2, 1, 0.5))
        tracer.reset(camera: headOn)
        try tracer.refine(samples: 4)
        let again = try tracer.linearPixels()
        #expect(first.elementsEqual(again))
    }

    @Test(.enabled(if: ownsTracing()))
    func constantPanoramaConservesEnergyWithMIS() throws {
        let r = try Renderer(quality: .fast)
        var material = Material(color: [0.5, 0.25, 0.75])
        material.specular = 0
        var scene = darkStudio()
        scene.models = [try r.makeModel(mesh: .box(size: [12, 12, 0.1]), material: material)]
        let light: SIMD3<Float> = [1.5, 2, 0.25]
        scene.environmentMap = try r.loader.makeEnvironment(
            pixels: Array(repeating: light, count: 32 * 16), width: 32, height: 16)
        scene.environmentMap?.rotation = 71
        let tracer = try r.makePathTracer(
            scene, camera: headOn, width: 40, height: 24, settings: TraceSettings(maxDepth: 2))
        try tracer.refine(samples: 64)
        let pixels = try tracer.linearPixels()
        let mean = pixels.reduce(.zero, +) / Float(pixels.count)
        #expect(distance(mean, light * material.color) < 0.006)
        let raster = try r.snapshot(scene, camera: headOn, width: 40, height: 24)
        #expect(raster.width == 40)
    }

    @Test(.enabled(if: ownsTracing()))
    func areaLightAndIndirectColorBleed() throws {
        let r = try Renderer(quality: .fast)
        var mat = Material(color: [0.9, 0.9, 0.9])
        mat.specular = 0
        let wall = try r.makeModel(mesh: .box(size: [10, 10, 0.1]), material: mat)
        var s = darkStudio()
        s.models = [wall]
        s.areaLights = [
            AreaLight(center: [0, 2, 2], halfU: [1, 0, 0], halfV: [0, -0.4, 0], radiance: [12, 2, 0.1])
        ]
        let pt = try r.makePathTracer(
            s, camera: headOn, width: 24, height: 16, settings: TraceSettings(maxDepth: 1))
        try pt.refine(samples: 32)
        let lit = try pt.linearPixels()[8 * 24 + 12]
        #expect(lit.x > 0.1)
        #expect(abs(lit.x / lit.y - 6) < 0.001)
        s.areaLights[0].halfV *= -1
        let back = try r.makePathTracer(s, camera: headOn, width: 24, height: 16)
        try back.refine(samples: 4)
        #expect(try back.linearPixels()[8 * 24 + 12] == SIMD3<Float>.zero)
    }

    @Test(.enabled(if: ownsTracing()))
    func exrRoundTripPreservesLinearRangeAndOrientation() throws {
        let r = try Renderer(quality: .fast)
        var s = darkStudio()
        let model = try r.makeModel(mesh: .box())
        s.models = [model]
        let stripe = (0..<16).flatMap { y in
            Array(repeating: y < 8 ? SIMD3<Float>(4.5, 0.25, 0.5) : SIMD3<Float>(0.125, 0.5, 3.5), count: 32)
        }
        s.environmentMap = try r.loader.makeEnvironment(pixels: stripe, width: 32, height: 16)
        let view = Camera(position: [0, 0, 3], target: [0, 0, 4], fieldOfView: 95)
        let pt = try r.makePathTracer(s, camera: view, width: 32, height: 16)
        try pt.refine(samples: 4)
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".exr")
        defer { try? FileManager.default.removeItem(at: path) }
        try pt.writeEXR(to: path)
        s.environmentMap = try r.loader.loadEnvironment(at: path)
        let again = try r.makePathTracer(s, camera: view, width: 32, height: 16)
        try again.refine(samples: 4)
        let values = try again.linearPixels()
        #expect(distance(values[16], [4.5, 0.25, 0.5]) < 0.03)
        #expect(distance(values[15 * 32 + 16], [0.125, 0.5, 3.5]) < 0.03)
    }

    @Test(.enabled(if: ownsTracing()))
    func sceneWithGlassUsesTheExitInterface() throws {
        let r = try Renderer(quality: .fast)
        var glass = Material(color: [0.125, 1, 1], roughness: 0.001)
        glass.refractionIndex = 1.5
        var s = darkStudio()
        s.models = [try r.makeModel(mesh: .box(size: [6, 6, 1]), material: glass)]
        s.environment = .one
        let pt = try r.makePathTracer(
            s, camera: headOn, width: 32, height: 16, settings: TraceSettings(maxDepth: 8))
        try pt.refine(samples: 48)
        let pixels = try pt.linearPixels()
        let mean = pixels.reduce(.zero, +) / Float(pixels.count)
        #expect(mean.x < 0.25 && mean.x > 0.08)
        #expect(abs(mean.y - 1) < 0.01)
        #expect(abs(mean.z - 1) < 0.01)
    }

    @Test(.enabled(if: ownsTracing()))
    func liveGeometryAndCameraCut() throws {
        let r = try Renderer(quality: .fast)
        guard r.supportsLiveTracing else { return }
        var s = darkStudio()
        var red = Material()
        red.emission = [1, 0, 0]
        s.models = [try r.makeModel(mesh: .box(size: [2, 2, 2]), material: red)]
        let live = try r.makeLiveTracer(s, camera: headOn, width: 480, height: 288, scale: 0.625)
        let dst = try r.device.texture("Motion check", .bgra8Unorm_srgb, 480, 288)
        func draw(_ scene: Scene) throws -> UInt8 {
            for _ in 0..<8 {
                let command = try live.render(scene, camera: headOn, time: 0, to: dst)
                command.waitUntilCompleted()
                if let error = command.error { throw error }
            }
            let output = try live.snapshot()
            let bytes = try #require(output.dataProvider?.data)
            return (bytes as Data)[(144 * 480 + 240) * 4 + 2]
        }
        let before = try draw(s)
        #expect(before > 130)
        #expect(live.frameIndex == 8)
        s.models[0].transform.position = [5, 0, 0]
        live.resetHistory()
        #expect(live.frameIndex == 0)
        let after = try draw(s)
        #expect(after < 32)
    }
}
