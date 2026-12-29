import Foundation
import Metal
import Testing
import simd
@testable import MetalRenderer
import LandscapeScenes

struct PhotographyTests {
    let head = Camera(position: [0, 0, 2], target: .zero)

    @Test func filmGateAndPupil() throws {
        var angle: Float = 180
        for mm in Lens.focalLengths {
            let lens = Lens(focalLength: mm, fNumber: 2.8)
            let c = try lens.frame(head, aspectRatio: 1.5)
            #expect(c.position == head.position)
            #expect(c.fieldOfView < angle)
            angle = c.fieldOfView
            #expect(abs(2 * atan(12 * (1 - mm / 2000) / mm) - angle * .pi / 180) < 1e-6)
            #expect(abs(lens.apertureRadius * 2.8 * 2000 - mm) < 0.0001)
        }
        let close = try Lens(focusDistance: 0.3).frame(head, aspectRatio: 1.5)
        let far = try Lens(focusDistance: 20).frame(head, aspectRatio: 1.5)
        #expect(close.fieldOfView < far.fieldOfView)
        #expect(throws: RenderError.invalidTrace) { try Lens(fNumber: 0).frame(head, aspectRatio: 1) }
        #expect(throws: RenderError.invalidTrace) { try Lens(focusDistance: 0.02).frame(head, aspectRatio: 1) }
        #expect(abs(Lens.focus(from: 1, to: 4, fraction: 0.5) - 1.6) < 0.0001)
    }

    @Test func cameraMotionIsContinuousAndCadenceIndependent() throws {
        let end = Camera(position: [1, 1, 1], target: .zero)
        let motion = CameraMove(from: head, to: end, duration: 2)
        #expect(motion.camera(at: -1).position == head.position)
        #expect(motion.camera(at: 2.5).position == end.position)
        #expect(distance(motion.camera(at: 1).position, [0.5, 0.5, 1.5]) < 1e-6)
        #expect(distance(motion.camera(at: 0.01).position, head.position) < 1e-5)
        let moving = CameraMove(from: head, to: end, duration: 2, handheld: 1)
        let a = moving.camera(at: 12 / 24.0)
        let b = moving.camera(at: 30 / 60.0)
        #expect(a.position == b.position)
        #expect(a.right == b.right)
        #expect(abs(dot(a.up, a.right)) < 1e-6)
        #expect(abs(length(a.up) - 1) < 1e-6)
        #expect(abs(dot(a.up, a.forward)) < 1e-6)
    }

    @Test func shutterAndSubFrameRigidBodyMotion() throws {
        let shutter = Shutter(frameRate: 24, angle: 180)
        #expect(abs(shutter.duration - 1 / 48.0) < 1e-7)
        let t = try shutter.sampleTimes(center: 1, count: 24)
        #expect(t == t.sorted())
        #expect(abs(t.reduce(0, +) / Float(t.count) - 1) < 1e-6)
        #expect(throws: RenderError.invalidTrace) { try Shutter(angle: 361).sampleTimes(center: 1, count: 2) }
        let r = try Renderer(quality: .fast)
        var world = try Landscape.impact.makeWorld(using: r.loader, quality: .fast)
        let z = t.map { world.scene(at: $0).models.last!.transform.position.z }
        #expect(Set(z).count == t.count)
        for (a, b) in zip(z, z.dropFirst()) {
            #expect(abs((a - b) - 10.1 * shutter.duration / 24) < 0.00001)
        }
    }

    @Test func movingExposureAveragesRadianceAndRejectsStaleFrames() throws {
        let r = try Renderer(quality: .fast)
        guard r.supportsPathTracing else { return }
        var scene = Scene(sun: Sun(intensity: 0), haze: 0)
        scene.environment = .zero
        let recorder = try r.makeExposureRenderer(scene, camera: head, width: 24, height: 16)
        try recorder.expose(center: 0, intervals: 4, samplesPerInterval: 2) { t in
            scene.environment = t < 0 ? [2, 0, 0] : [0, 1, 0.5]
            return ExposureSample(scene: scene, camera: head, time: t)
        }
        #expect(recorder.samples == 8)
        let raw = try recorder.linearPixels()
        #expect(raw.allSatisfy { distance($0, [1, 0.5, 0.25]) < 1e-5 })
        r.filmResponse = .cinema
        _ = try recorder.snapshot()
        #expect(try recorder.linearPixels() == raw)
        #expect(throws: RenderError.invalidTrace) {
            try recorder.expose(center: 0, intervals: 3) { _ in
                ExposureSample(scene: scene, camera: head, time: .nan)
            }
        }
        #expect(recorder.samples == 0)
        #expect(throws: RenderError.invalidTrace) { try recorder.snapshot() }
    }

    @Test func motionBlurPreservesStaticRadiance() throws {
        let r = try Renderer(quality: .fast)
        guard r.supportsPathTracing else { return }
        let block = try r.makeModel(mesh: .box(size: [0.65, 0.4, 0.4]))
        let scene = Scene(models: [block], sun: Sun(azimuth: 33, elevation: 57))
        let normal = try r.makePathTracer(scene, camera: head, width: 48, height: 32)
        try normal.refine(samples: 8)
        let recorder = try r.makeExposureRenderer(scene, camera: head, width: 48, height: 32)
        try recorder.expose(center: 0, shutter: Shutter(angle: 0), intervals: 4, samplesPerInterval: 2) { t in
            ExposureSample(scene: scene, camera: head, time: t)
        }
        let a = try normal.linearPixels(), b = try recorder.linearPixels()
        #expect(zip(a, b).allSatisfy { distance($0, $1) < 1e-4 })
    }

    @Test func repeatAddressingAndDisplacementOrientation() throws {
        let map = try DisplacementMap(width: 2, height: 2, samples: [0, 1, 2, 3])
        #expect(map.sample(at: [0.25, 0.75]) == 0)
        #expect(map.sample(at: [0.75, 0.25]) == 3)
        #expect(map.sample(at: [1.75, -0.75]) == 3)
        #expect(map.sample(at: [0, 0]) == 1.5)
        #expect(map.sample(at: [0.5, 0.5]) == 1.5)
        #expect(throws: RenderError.invalidResource) {
            try DisplacementMap(width: 1, height: 1, samples: [.nan])
        }
    }

    @Test func opticalResponseOnSmallAndOddTargets() throws {
        let r = try Renderer(quality: .fast)
        r.filmResponse = .cinema
        for count in [1, 2, 5, 51, 128] {
            let c = try r.snapshot(Scene(), camera: head, width: count, height: count + 1)
            #expect(c.width == count && c.height == count + 1)
        }
        r.filmResponse?.saturation = .nan
        #expect(throws: RenderError.invalidResource) { try r.snapshot(Scene(), camera: head, width: 8, height: 8) }
    }
}
