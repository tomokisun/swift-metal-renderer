import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer
import LandscapeScenes

struct LiveSamplingTests {
    @Test func linearEnergyOfDimDiffuseContinuations() throws {
        let r = try Renderer(quality: .fast)
        guard r.supportsPathTracing else { return }
        var paint = Material(color: [0.10, 0.08, 0.06])
        paint.specular = 0
        let card = try r.makeModel(mesh: .box(size: [20, 20, 0.2]), material: paint)
        var scene = Scene(models: [card], sun: Sun(intensity: 0), haze: 0)
        scene.environment = .one
        let camera = Camera(position: [0, 0, 2], target: .zero)
        let w = 256, h = 128
        let tracer = try r.makePathTracer(
            scene, camera: camera, width: w, height: h, settings: TraceSettings(maxDepth: 4))
        try tracer.refine(samples: 1)
        let offline = try tracer.linearPixels()
        #expect(offline.allSatisfy { distance($0, paint.color) < 0.0001 })
        tracer.uniforms.counts.w = 1
        let features = TracePipelines.features(scene)
        var mean = SIMD3<Double>.zero
        var error = 0.0
        let seedCount = 8
        for t in 0..<seedCount {
            let command = try tracer.commandBuffer()
            try tracer.trace(command, index: t, layer: nil, features: features)
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            for signal in try tracer.linearPixels() {
                let c = SIMD3<Double>(signal)
                mean += c
                error += pow(c.x - Double(paint.color.x), 2)
            }
        }
        let n = Double(w * h * seedCount)
        mean /= n
        let rmse = sqrt(error / n)
        print("LIVE_DIFFUSE n=\(Int(n)) mean=\(mean) redRMSE=\(rmse)")
        #expect(distance(mean, SIMD3<Double>(paint.color)) < 0.002)
        #expect(rmse < 0.0001)
    }

    @Test func indirectBounceMatchesUntruncatedMean() throws {
        let r = try Renderer(quality: .fast)
        guard r.supportsPathTracing else { return }
        var paint = Material(color: [0.42, 0.46, 0.38])
        paint.specular = 0
        let front = try r.makeModel(mesh: .box(size: [7, 6, 0.2]), material: paint)
        var back = front
        back.transform.position.z = 3.5
        var scene = Scene(models: [front, back], sun: Sun(intensity: 0), haze: 0)
        scene.environment = [0.5, 0.75, 1]
        let film = try r.makePathTracer(
            scene, camera: Camera(position: [0, 0, 2], target: .zero),
            width: 192, height: 108, settings: TraceSettings(maxDepth: 4))
        try film.refine(samples: 32)
        let reference = try film.linearPixels().reduce(SIMD3<Double>.zero) { $0 + SIMD3<Double>($1) } / (192 * 108)
        film.uniforms.counts.w = 1
        var total = SIMD3<Double>.zero
        for t in 0..<24 {
            let command = try film.commandBuffer()
            try film.trace(command, index: t, layer: nil, features: TracePipelines.features(scene))
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            for signal in try film.linearPixels() { total += SIMD3<Double>(signal) }
        }
        let mean = total / (192 * 108 * 24)
        print("LIVE_INDIRECT reference=\(reference) mean=\(mean)")
        #expect(distance(reference, mean) < 0.003)
    }

    @Test func changingSceneFeaturesSelectsValidKernels() throws {
        let r = try Renderer(quality: .fast)
        guard r.supportsLiveTracing else { return }
        let camera = Camera(position: [0, 1, 2], target: .zero)
        let shape = try r.makeModel(mesh: .sphere(radius: 0.5), material: Material(color: [0.35, 0.3, 0.2]))
        var scene = Scene(models: [shape])
        let live = try r.makeLiveTracer(scene, camera: camera, width: 320, height: 192)
        let dst = try r.device.texture("Feature changes", .bgra8Unorm_srgb, 320, 192)
        func step() throws {
            let cmd = try live.render(scene, camera: camera, time: 0, to: dst)
            cmd.waitUntilCompleted()
            if let problem = cmd.error { throw problem }
        }
        let start = TracePipelines.features(scene)
        try step()
        try step()
        scene.ocean = Ocean(level: -0.2)
        scene.clouds = CloudLayer(base: 800, thickness: 1300, seed: 111)
        #expect(start != TracePipelines.features(scene))
        try step()
        scene.models[0].material.surface = .satin
        scene.models[0].transform.position.x = 0.3
        try step()
        try step()
        scene.clouds = nil
        scene.ocean = nil
        scene.models[0] = shape
        #expect(start == TracePipelines.features(scene))
        try step()
        #expect(live.frameIndex == 6)
    }
}
