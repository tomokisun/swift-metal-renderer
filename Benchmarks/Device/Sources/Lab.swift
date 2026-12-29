import SwiftUI
import MetalKit
import MetalRenderer
import LandscapeScenes
import Observation
import QuartzCore

private final class Stage {
    let renderer: Renderer
    var world: World
    let live: LiveTracer?
    let still: PathTracer?
    let navigation: Navigation
    let aspect: Float

    init(device: MTLDevice, scene: Landscape, mode: RunMode, width: Int, height: Int) throws {
        renderer = try Renderer(device: device, quality: .fast)
        renderer.filmResponse = .cinema
        world = try scene.makeWorld(using: renderer.loader, quality: .fast)
        navigation = Navigation(camera: world.camera, scene: scene)
        aspect = Float(width) / Float(height)
        let camera = navigation.view(at: 0, moving: false, aspectRatio: aspect)
        if mode == .live {
            live = try renderer.makeLiveTracer(
                world.scene, camera: camera,
                width: width, height: height, scale: 0.5, maxDepth: 4)
        } else {
            live = nil
        }
        if mode == .still {
            still = try renderer.makePathTracer(
                world.scene, camera: camera, width: width, height: height,
                settings: TraceSettings(maxDepth: 8, radianceLimit: 30))
        } else {
            still = nil
        }
    }

    func draw(time: Float, drawable: CAMetalDrawable, completion: @escaping MTLCommandBufferHandler) throws {
        if let still {
            try still.draw(to: drawable, completion: completion)
        } else {
            let scene = world.scene(at: time)
            let camera = navigation.view(at: time, moving: false, aspectRatio: aspect)
            if let live {
                try live.draw(scene, camera: camera, time: time, to: drawable, completion: completion)
            } else {
                try renderer.draw(scene, camera: camera, time: time, to: drawable, completion: completion)
            }
        }
    }
}

private actor Factory {
    func prepare(device: MTLDevice, scene: Landscape, mode: RunMode, width: Int, height: Int) throws
        -> sending Stage
    {
        try Stage(device: device, scene: scene, mode: mode, width: width, height: height)
    }
}

@MainActor @Observable
final class Lab: NSObject, MTKViewDelegate {
    let options = Options(ProcessInfo.processInfo.arguments)
    private(set) var status = "測定モードを選んでください"
    private(set) var rows = [String]()
    private(set) var running = false
    @ObservationIgnored private weak var view: MTKView?
    @ObservationIgnored private var stage: Stage?
    @ObservationIgnored private var token = UUID()
    @ObservationIgnored private var frames = [Frame]()
    @ObservationIgnored private var submitted = 0
    @ObservationIgnored private var completed = 0
    @ObservationIgnored private var displayed = 0
    @ObservationIgnored private var failure: String?

    func connect(_ view: MTKView) {
        self.view = view
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        view.drawableSize = CGSize(width: options.width, height: options.height)
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.preferredFramesPerSecond = 60
        view.delegate = self
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Isolated GPU latency. Throughput runs leave multiple frames in flight.
        if options.serial && submitted != completed { return }
        guard let stage, submitted < frames.count, failure == nil, let drawable = view.currentDrawable else {
            return
        }
        let index = submitted
        let id = token
        guard drawable.texture.width == options.width && drawable.texture.height == options.height else {
            failure = "Unexpected drawable size"
            return
        }
        drawable.addPresentedHandler { [weak self] image in
            let stamp = image.presentedTime
            Task { @MainActor in
                guard let self, self.token == id else { return }
                self.frames[index].displayed = stamp
                self.displayed += 1
            }
        }
        do {
            try stage.draw(time: Float(index) / 60, drawable: drawable) { [weak self] command in
                let error = command.error?.localizedDescription
                let duration = (command.gpuEndTime - command.gpuStartTime) * 1000
                Task { @MainActor in
                    guard let self, self.token == id else { return }
                    if let error { self.failure = error }
                    self.frames[index].gpuMS = duration
                    self.completed += 1
                }
            }
            submitted += 1
            if submitted == frames.count { view.isPaused = true }
        } catch {
            failure = error.localizedDescription
            view.isPaused = true
        }
    }

    private func measure(_ scene: Landscape, mode: RunMode, view: MTKView, device: MTLDevice) async throws
        -> RenderRun
    {
        try checkThermalState()
        status = "\(scene.title) · \(mode.rawValue)"
        print("LAB START \(mode.rawValue) \(scene.rawValue) \(thermal())")
        stage = try await Factory().prepare(
            device: device, scene: scene, mode: mode,
            width: options.width, height: options.height)
        defer { view.isPaused = true; token = UUID(); stage = nil }
        let before = thermal()
        submitted = 0
        completed = 0
        displayed = 0
        failure = nil
        frames = Array(repeating: Frame(), count: options.frames + options.warmup)
        let deadline = CACurrentMediaTime() + max(30, Double(frames.count) * 0.65)
        view.isPaused = false
        while completed < frames.count || displayed < frames.count {
            try await Task.sleep(for: .milliseconds(40))
            if let failure { throw LabError.failure(failure) }
            try checkThermalState()
            if CACurrentMediaTime() > deadline {
                throw LabError.failure("Timeout · \(submitted) submitted, \(completed) GPU, \(displayed) display")
            }
        }
        guard let stage, let origin = frames.first(where: { ($0.displayed ?? 0) > 0 })?.displayed,
            frames.allSatisfy({ ($0.gpuMS ?? 0) > 0 })
        else { throw LabError.failure("Invalid GPU or display timestamps") }
        // Store relative timestamps only, in seconds. Zero remains reserved for dropped frames.
        for i in frames.indices where (frames[i].displayed ?? 0) > 0 {
            frames[i].displayed = 1 + (frames[i].displayed! - origin)
        }
        return RenderRun(
            scene: scene.rawValue, width: options.width, height: options.height,
            traceScale: mode == .live ? 0.5 : 1,
            triangles: stage.world.scene.models.reduce(0) { $0 + $1.triangleCount }, warmup: options.warmup,
            thermalBefore: before, thermalAfter: thermal(), frames: Array(frames.dropFirst(options.warmup)))
    }

    func run(_ mode: RunMode) async {
        guard !running else { return }
        guard let view, let device = view.device else { status = "Metal を初期化できません"; return }
        running = true
        rows = []
        let initial = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer { running = false; UIApplication.shared.isIdleTimerDisabled = initial }
        var report = LabReport(mode: mode, gpu: device.name, serial: options.serial)
        do {
            try report.save()
            if mode == .physics {
                let processor = PhysicsLab()
                status = "準備中 · Swift / Rapier"
                _ = try await processor.measure(round: 0, secondFirst: options.secondFirst)
                for round in 0..<options.rounds {
                    status = "物理演算 · \(round + 1) / \(options.rounds)"
                    let trial = try await processor.measure(round: round, secondFirst: options.secondFirst)
                    report.physics += trial
                    try report.save()
                }
                func median(_ data: [Double]) -> Double {
                    let a = data.sorted()
                    return (a[(a.count - 1) / 2] + a[a.count / 2]) * 0.5
                }
                for fixture in Fixture.allCases {
                    let results = report.physics.filter { $0.fixture == fixture.name }
                    let swift = median(results.map { $0.swift.microseconds })
                    let rust = median(results.map { $0.rapier.microseconds })
                    let row = String(
                        format: "%@   %.2f / %.2f µs   %.2f×", String(describing: fixture), swift, rust,
                        rust / swift)
                    rows.append(row)
                    print("LAB " + row)
                }
            } else {
                guard !options.scenes.isEmpty else { throw LabError.failure("No matching scene") }
                for scene in options.scenes {
                    let result = try await measure(scene, mode: mode, view: view, device: device)
                    report.render.append(result)
                    rows.append(result.statistics)
                    print("LAB " + result.statistics + " " + result.thermalAfter)
                    try report.save()
                }
            }
            report.finished = true
            try report.save()
            status = "\(mode.rawValue) · 完了 · \(thermal())"
            print("LAB DONE \(mode.rawValue)")
        } catch {
            report.error = error.localizedDescription
            try? report.save()
            status = error.localizedDescription
            print("LAB ERROR " + status)
        }
    }
}
