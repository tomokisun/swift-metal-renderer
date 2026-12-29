import Foundation
import ImageIO
import MetalKit
import MetalRenderer
import LandscapeScenes
import Observation
import SwiftUI
import simd
import UniformTypeIdentifiers

// Keep large mesh generation out of SwiftUI's display callbacks. Serial work also
// bounds peak memory when a user changes scenes several times during a load.
private struct LiveSetup {
    let renderer: Renderer
    let world: World
    let tracer: LiveTracer
}

enum Technique: Int {
    case raster, live, still
}

private actor SceneLoader {
    func live(_ choice: Landscape, device: MTLDevice, quality: RenderQuality, size: CGSize) throws
        -> sending LiveSetup
    {
        try Task.checkCancellation()
        let renderer = try Renderer(device: device, quality: quality)
        let world = try choice.makeWorld(using: renderer.loader, quality: quality)
        try Task.checkCancellation()
        let scale: Float = quality == .high ? 0.83 : (quality == .fast ? 0.5 : 0.7)
        let tracer = try renderer.makeLiveTracer(
            world.scene, camera: world.camera, width: Int(size.width),
            height: Int(size.height), scale: scale)
        return LiveSetup(renderer: renderer, world: world, tracer: tracer)
    }

    func prepare(device: MTLDevice, quality: RenderQuality) throws -> sending Renderer {
        try Renderer(device: device, quality: quality)
    }

    func build(_ choice: Landscape, loader: MeshLoader, quality: RenderQuality) throws -> sending World {
        try Task.checkCancellation()
        return try choice.makeWorld(using: loader, quality: quality)
    }
}

@MainActor @Observable
final class Gallery: NSObject, MTKViewDelegate {
    #if os(macOS)
        var quality: RenderQuality = .balanced
    #else
        var quality: RenderQuality = .fast
    #endif
    var selection = Landscape.alpine
    var elevation: Float = 10
    var azimuth: Float = 45
    var exposure: Float = 0
    var cloudCover: Float = 0
    var scattering = CloudLighting.neural
    var mode: RenderMode = .shaded
    var playing = true
    var moving = false
    private(set) var technique = Technique.raster
    var usePathTracing: Bool { technique == .still }
    private(set) var hasLiveTracing = false
    @ObservationIgnored private var live: LiveTracer?
    @ObservationIgnored private var lastPhysicsTime: Float = 0
    var loadID: String {
        let size = technique == .live ? "-\(resolution.width)-\(resolution.height)" : ""
        return selection.rawValue + quality.rawValue + size
    }
    var denoise = true
    var focalLength: Float = 0
    var fNumber: Float = 2.8
    var focusScale: Float = 1
    var dollyScale: Float = 1
    var operatorSway = false
    var cinema = true
    var grain = FilmResponse.cinema.grain
    var diffusion = FilmResponse.cinema.diffusion
    var subjectDistance: Float {
        guard let view = navigation?.camera else { return 0 }
        return simd_distance(view.target, view.position) * dollyScale
    }
    var focusDistance: Float { max(0.16, subjectDistance * focusScale) }
    var passLimit = 128
    private(set) var hasRayTracing = false
    private(set) var passes = 0
    var playbackTime: Float = 0
    @ObservationIgnored private var tracer: PathTracer?
    @ObservationIgnored private var resumeAfter: CFTimeInterval = 0
    var isActive = true
    var failure: String?
    private(set) var isLoading = true
    private(set) var hasClouds = false
    private(set) var triangles = 0
    private(set) var fps: Double = 0
    private(set) var gpuTime: Double = 0
    private(set) var resolution: CGSize = .zero

    @ObservationIgnored private let loader = SceneLoader()
    @ObservationIgnored private var world: World?
    @ObservationIgnored private var renderer: Renderer?
    @ObservationIgnored private var navigation: Navigation?
    @ObservationIgnored private var time: Float = 0
    @ObservationIgnored private var lastTime: CFTimeInterval?
    @ObservationIgnored private var sampleStart: CFTimeInterval = 0
    @ObservationIgnored private var frameCount = 0
    @ObservationIgnored private weak var display: MTKView?

    func connect(_ view: MTKView) {
        display = view
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.framebufferOnly = true
        view.autoResizeDrawable = false
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        view.preferredFramesPerSecond = 60
    }

    func load() async {
        let selected = selection
        let preset = quality
        failure = nil
        tracer = nil
        live = nil
        passes = 0
        isLoading = true
        syncDisplay()
        do {
            guard let device = display?.device ?? MTLCreateSystemDefaultDevice() else {
                throw RenderError.unavailable
            }
            let built: World
            if technique == .live, let size = display?.drawableSize, min(size.width, size.height) >= 64 {
                // Debounce interactive window resizing before recreating the scaler.
                try await Task.sleep(for: .milliseconds(130))
                let setup = try await loader.live(selected, device: device, quality: preset, size: size)
                try Task.checkCancellation()
                live = setup.tracer
                renderer = setup.renderer
                built = setup.world
            } else {
                if renderer == nil {
                    let prepared = try await loader.prepare(device: device, quality: preset)
                    try Task.checkCancellation()
                    renderer = prepared
                }
                guard let renderer else { throw RenderError.unavailable }
                built = try await loader.build(selected, loader: renderer.loader, quality: preset)
                try Task.checkCancellation()
            }
            guard let renderer else { throw RenderError.unavailable }
            renderer.quality = preset
            hasLiveTracing = renderer.supportsLiveTracing
            hasRayTracing = renderer.supportsPathTracing
            let preserve = loadedScene == selected
            loadedScene = selected
            world = built
            if !preserve { reset() }
            hasClouds = built.scene.clouds != nil
            triangles = built.scene.models.reduce(0) { $0 + $1.triangleCount }
            isLoading = false
            sampleStart = CACurrentMediaTime()
            frameCount = 0
            gpuTime = 0
            syncDisplay()
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription; isLoading = false }
        }
    }
    @ObservationIgnored private var loadedScene: Landscape?

    func reset() {
        guard let world else { return }
        navigation = Navigation(camera: world.camera, scene: selection)
        elevation = world.scene.sun.elevation
        azimuth = world.scene.sun.azimuth
        exposure = world.scene.exposure
        cloudCover = world.scene.clouds?.coverage ?? 0
        scattering = world.scene.clouds?.lighting ?? .neural
        mode = .shaded
        focalLength = 0
        fNumber = 2.8
        focusScale = 1
        dollyScale = 1
        operatorSway = false
        playbackTime = 0
        time = 0
        lastTime = nil
        invalidateFilm(rebuild: true)
    }

    func setTechnique(_ value: Technique) {
        guard value == .raster || hasRayTracing else { return }
        if value == .live && !hasLiveTracing { return }
        technique = value
        if value != .live { live = nil }
        if value == .still {
            playing = false
            mode = .shaded
            playbackTime = time.truncatingRemainder(dividingBy: 9)
        } else if value == .live {
            mode = .shaded
            playing = true
        }
        invalidateFilm(rebuild: true)
        syncDisplay()
    }

    func togglePlayback() {
        if usePathTracing { setTechnique(.raster) }
        playing.toggle()
        if !playing { playbackTime = time.truncatingRemainder(dividingBy: 9) }
    }

    func seek(_ value: Float) {
        playing = false
        time = value
        playbackTime = value
        invalidateFilm(rebuild: true)
    }

    func invalidateFilm(rebuild: Bool = false) {
        if rebuild {
            tracer = nil
            live?.resetHistory()
        }
        if usePathTracing {
            passes = 0
            resumeAfter = CACurrentMediaTime() + 0.12
            if !isLoading && isActive { display?.isPaused = false }
        } else {
            redraw()
        }
    }

    func syncDisplay() {
        guard let view = display else { return }
        let shouldAnimate =
            usePathTracing
            ? passes < passLimit : playing && (technique == .live || selection != .gravel || moving || operatorSway)
        view.isPaused = !isActive || !shouldAnimate || isLoading || failure != nil
        lastTime = nil
        if !isActive || !shouldAnimate { fps = 0 }
        sampleStart = CACurrentMediaTime()
        frameCount = 0
        resize(view)
        redraw()
    }

    func resize(_ view: MTKView) {
        #if os(macOS)
            let scale = view.window?.backingScaleFactor ?? 2
        #else
            let scale = view.traitCollection.displayScale
        #endif
        let w = view.bounds.width * scale, h = view.bounds.height * scale
        guard w > 0, h > 0 else { return }
        let maxPixels: CGFloat
        switch quality {
        case .fast: maxPixels = 1280 * 720
        case .balanced: maxPixels = 1920 * 1080
        case .high: maxPixels = 2880 * 1620
        }
        let factor = min(1, sqrt(maxPixels / (w * h)))
        let size = CGSize(width: max(1, (w * factor).rounded()), height: max(1, (h * factor).rounded()))
        if size != view.drawableSize {
            view.drawableSize = size
            invalidateFilm(rebuild: true)
        }
    }

    func turn(_ delta: CGSize) {
        guard let size = display?.bounds.size, min(size.width, size.height) > 0 else { return }
        navigation?.turn(horizontal: Float(delta.width / size.width), vertical: Float(delta.height / size.height))
        invalidateFilm()
    }

    func zoom(_ factor: CGFloat) {
        if focalLength != 0 {
            dollyScale = min(2, max(0.5, dollyScale / Float(factor)))
        } else {
            navigation?.zoom(by: Float(factor))
            invalidateFilm()
        }
    }

    func move(right: Float, forward: Float) {
        navigation?.move(right: right, forward: forward)
        invalidateFilm()
    }

    func redraw() {
        guard let display, display.isPaused, isActive, !isLoading, failure == nil else { return }
        display.draw()
    }

    private func frame() -> (MetalRenderer.Scene, Camera)? {
        guard var scene = world?.scene(at: time), let navigation else { return nil }
        scene.sun.elevation = elevation
        scene.sun.azimuth = azimuth
        scene.exposure = exposure
        scene.clouds?.coverage = cloudCover
        scene.clouds?.lighting = scattering
        let size = display?.drawableSize ?? .zero
        let aspect = Float(size.width / max(1, size.height))
        var camera = navigation.view(at: time, moving: moving, aspectRatio: aspect)
        camera.position = camera.target + (camera.position - camera.target) * dollyScale
        if focalLength > 0 {
            let lens = Lens(focalLength: focalLength, fNumber: fNumber, focusDistance: focusDistance)
            if let framed = try? lens.frame(camera, aspectRatio: aspect) { camera = framed }
        }
        if operatorSway { camera = CameraMove.handheldPose(camera, seconds: time, strength: 0.75) }
        return (scene, camera)
    }

    private func applyFilm(to renderer: Renderer) {
        renderer.filmResponse = cinema ? FilmResponse(diffusion: diffusion, grain: grain) : nil
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        Task { @MainActor in resolution = size }
    }

    func draw(in view: MTKView) {
        guard let renderer, !isLoading, isActive, failure == nil else { return }
        let now = CACurrentMediaTime()
        if playing && !usePathTracing, let lastTime { time += Float(min(0.1, now - lastTime)) }
        lastTime = now
        guard let (scene, camera) = frame(), let drawable = view.currentDrawable else { return }
        do {
            renderer.mode = mode
            applyFilm(to: renderer)
            frameCount += 1
            let elapsed = now - sampleStart
            let shouldReport = elapsed >= 0.75 || view.isPaused
            if shouldReport {
                fps = view.isPaused ? 0 : Double(frameCount) / max(elapsed, 0.001)
                frameCount = 0
                sampleStart = now
                resolution = view.drawableSize
            }
            let completed: MTLCommandBufferHandler = { [weak self] command in
                let error = command.error?.localizedDescription
                guard error != nil || shouldReport else { return }
                let gpu = (command.gpuEndTime - command.gpuStartTime) * 1000
                Task { @MainActor in
                    self?.gpuTime = gpu
                    if let error { self?.failure = error; self?.syncDisplay() }
                }
            }
            if usePathTracing && now >= resumeAfter {
                if tracer == nil {
                    let size = view.drawableSize
                    var settings = TraceSettings(maxDepth: 8, radianceLimit: 30)
                    if focalLength > 0 {
                        settings = Lens(focalLength: focalLength, fNumber: fNumber, focusDistance: focusDistance)
                            .applying(to: settings)
                    }
                    tracer = try renderer.makePathTracer(
                        scene, camera: camera, time: time,
                        width: Int(size.width), height: Int(size.height),
                        settings: settings)
                } else if passes == 0 {
                    tracer?.reset(camera: camera)
                }
                if let tracer {
                    tracer.exposure = exposure
                    tracer.denoise = denoise
                    try tracer.draw(to: drawable, sampling: passes < passLimit, completion: completed)
                    passes = tracer.samples
                    if passes >= passLimit { view.isPaused = true; fps = 0 }
                }
            } else if technique == .live, let live,
                live.width == drawable.texture.width, live.height == drawable.texture.height
            {
                let current = time.truncatingRemainder(dividingBy: 9)
                if selection == .impact && current < lastPhysicsTime { live.resetHistory() }
                lastPhysicsTime = current
                try live.draw(scene, camera: camera, time: time, to: drawable, completion: completed)
            } else {
                try renderer.draw(scene, camera: camera, time: time, to: drawable, completion: completed)
            }
        } catch {
            failure = error.localizedDescription
            view.isPaused = true
        }
    }

    func png() throws -> PNGDocument {
        if technique == .live, let live, live.frameIndex > 0 { return try PNGDocument(image: live.snapshot()) }
        if usePathTracing, let tracer, passes > 0 { return try PNGDocument(image: tracer.snapshot()) }
        guard let renderer, let (scene, camera) = frame(), let size = display?.drawableSize else {
            throw RenderError.unavailable
        }
        renderer.mode = mode
        applyFilm(to: renderer)
        let image = try renderer.snapshot(
            scene, camera: camera, time: time, width: Int(size.width), height: Int(size.height))
        return try PNGDocument(image: image)
    }
}

struct PNGDocument: FileDocument {
    static let readableContentTypes = [UTType.png]
    let data: Data

    init(image: CGImage) throws {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else {
            throw RenderError.allocation("PNG")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.execution("PNG") }
        data = bytes as Data
    }

    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = contents
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
