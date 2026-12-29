import Argent
import Foundation
import MetalKit
import Observation
import RainScene
import UniformTypeIdentifiers
import SwiftUI
import Workshop
import simd

/// Keep the original photographic series and the optical controls independently measurable.
enum StudioShot: Hashable, Identifiable, Sendable, CaseIterable, RawRepresentable {
    case still(Shoot)
    case glass(OpticalStudy)
    case rain

    static let standard = Shoot.allCases.map(StudioShot.still)
    static let experiments = OpticalStudy.allCases.map(StudioShot.glass)
    static let allCases = standard + experiments + [.rain]
    var id: String { rawValue }
    var rawValue: String {
        switch self {
        case .still(let shot): shot.rawValue
        case .glass(let scene): scene.rawValue
        case .rain: "rain"
        }
    }
    init?(rawValue: String) {
        if rawValue == "rain" {
            self = .rain
        } else if let photo = Shoot(rawValue: rawValue) {
            self = .still(photo)
        } else if let scene = OpticalStudy(rawValue: rawValue) {
            self = .glass(scene)
        } else {
            return nil
        }
    }
    var title: String {
        switch self {
        case .still(let shot): shot.title
        case .glass(let scene): scene.title
        case .rain: "雨の窓"
        }
    }
    var lighting: Lighting {
        if case .still(let photo) = self { return photo.lighting }
        return .studio
    }
    var optical: Bool {
        if case .glass = self { return true }
        return false
    }
    func framed(_ pose: Camera, aspect: Float) -> Camera {
        if case .glass(let object) = self { return object.framed(pose, aspect: aspect) }
        return pose.fitting(aspect: aspect)
    }

    var sameGlass: Bool {
        switch self {
        case .glass(.fluted), .glass(.water), .glass(.tea), .glass(.iced): true
        default: false
        }
    }
}

struct Selection: Hashable, Sendable {
    var subject = StudioShot.still(.desk)
    var dispersion = true
    var focusLight = true
    var weather = Weather.midnight
    var rainfall: Double = 1.79
    var instant = -1
    var light = Lighting.window
    var opening = 48
    var milk = true
    var steam = true
    #if os(iOS)
        var full = false
    #else
        var full = true
    #endif
}

private struct Prepared {
    let model: Model
    let camera: Camera
    let exposure: Exposure
}

/// Compilation and BVH builds must not occupy a display callback.
private actor Builder {
    private var engines = [Bool: Engine]()
    func build(_ choice: Selection, device: MTLDevice, forExport: Bool = false) throws -> sending Prepared {
        try Task.checkCancellation()
        let lite = !choice.full
        let engine =
            try engines[lite] ?? Engine(device: device, splitGlass: !lite, library: device.makeDefaultLibrary())
        engines[lite] = engine
        var scene: Composition
        switch choice.subject {
        case .rain:
            let instant: Double? = choice.instant >= 0 && choice.rainfall > 0 ? Double(choice.instant) : nil
            let window = try RainScene(
                weather: choice.weather, seed: 52, density: choice.rainfall, lite: lite, time: instant)
            var pose = window.camera
            pose.eye = [0, 0, 314]
            pose.aim = [0, 0, -3.8]
            pose.focusMM = 316.45
            pose.fStop = 5.6
            pose.rollDegrees = 1.3
            var development = window.development
            if choice.weather == .midnight { development.ev = -1.1 }
            scene = Composition(stage: window.scene, camera: pose, exposure: development)
        case .still(let shot):
            scene = shot.compose(
                light: choice.light, lite: lite, opening: Float(choice.opening) * 0.01, milk: choice.milk)
            if !choice.steam { scene.stage.vapor = nil }
        case .glass(let experiment):
            scene = try experiment.compose(dispersion: choice.dispersion, lite: lite)
            if !choice.focusLight { scene.stage.caustics = nil }
            #if os(iOS)
                let side = forExport ? 1152 : (lite ? 480 : 768)
                let count = forExport ? 26 : (lite ? 22 : 24)
            #else
                let side = forExport ? 2304 : (lite ? 768 : 1344)
                let count = forExport ? 28 : (lite ? 24 : 26)
            #endif
            scene.stage.caustics?.size = RenderSize(side, side * 2 / 3)
            scene.stage.caustics?.photons = 1 << count
        }
        try Task.checkCancellation()
        let model = try engine.prepare(scene.stage)
        return Prepared(model: model, camera: scene.camera, exposure: scene.exposure)
    }
    func capture(
        _ choice: Selection, pose: Camera, options: CaptureOptions, raw: Bool,
        device: MTLDevice, update: @Sendable (Double) -> Void
    ) throws -> PhotoDocument {
        var selection = choice
        selection.full = true
        let scene = try build(selection, device: device, forExport: true)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".exr")
        defer { if raw { try? FileManager.default.removeItem(at: file) } }
        var last = -1
        let print = try scene.model.photograph(pose, options: options, exr: raw ? file : nil) { amount in
            let step = Int(amount * 500)
            if step != last {
                last = step
                update(amount)
            }
        }
        try Task.checkCancellation()
        if raw { return try PhotoDocument(exr: file) }
        return try PhotoDocument(image: print.image)
    }

}

struct PhotoDocument: FileDocument, Sendable {
    static let exrType =
        UTType(filenameExtension: "exr") ?? UTType(importedAs: "com.ilm.openexr-image", conformingTo: .image)
    static let readableContentTypes: [UTType] = [.png, exrType]
    var type = UTType.png
    var content: Data

    init(image: CGImage) throws {
        let data = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ArgentError.resource("PNG")
        }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw ArgentError.resource("PNG") }
        content = data as Data
    }

    init(exr: URL) throws {
        content = try Data(contentsOf: exr)
        type = Self.exrType
    }

    init(configuration: ReadConfiguration) throws {
        type = configuration.contentType
        guard let file = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        content = file
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: content)
    }
}

@MainActor @Observable
final class Session: NSObject, MTKViewDelegate {
    var choice = Selection()
    var camera = Camera(eye: [0, 0, 300], aim: .zero)
    var printSettings = Exposure()
    var filter = true
    var isFront = true
    var maximum = 256
    var progress = 0
    var dimensions = RenderSize(1, 1)
    var triangleCount = 0
    var photonBytes = 0
    var photonSeconds: Double = 0
    var milliseconds: Double = 0
    var loading = true
    var error: String?
    var stopped = false
    var exportProgress: Double?
    var exportName = ""
    @ObservationIgnored private var exportTask: Task<Void, Never>?
    var focusPoint: CGPoint?
    var hold = false
    private(set) var adjusting = false

    @ObservationIgnored private var preview: Sensor?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private var orbitFrames = 0
    @ObservationIgnored private var previewIndex: UInt32 = 0

    @ObservationIgnored private var meter = ExposureMeter(arguments: CommandLine.arguments)
    @ObservationIgnored private var builder = Builder()
    @ObservationIgnored private weak var view: MTKView?
    @ObservationIgnored private var model: Model?
    @ObservationIgnored private var original: Camera?
    @ObservationIgnored private var sensor: Sensor?
    @ObservationIgnored private var inFlight = 0
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var requiresPrint = false
    @ObservationIgnored private var presentationID = 0
    @ObservationIgnored private var repeatCount = 0
    @ObservationIgnored private var repeatTask: Task<Void, Never>?
    @ObservationIgnored private var focusIndicator: Task<Void, Never>?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var loaded: Selection?

    var distanceMM: Float { distance(camera.eye, camera.aim) }
    var focusLimits: ClosedRange<Float> {
        let d = distanceMM
        return max(camera.focalMM + 4, d * 0.38)...max(camera.focalMM + 50, d * 1.41)
    }
    var focalRange: ClosedRange<Float> { 20...min(145, max(21, camera.focus - 4)) }

    override init() {
        super.init()
        #if os(iOS)
            maximum = 96
        #endif
        let args = CommandLine.arguments
        if args.contains("--measure-optics") { choice = Selection(subject: .glass(.prism), light: .studio) }
        if let i = args.firstIndex(of: "--shot"), args.indices.contains(i + 1),
            let shot = StudioShot(rawValue: args[i + 1])
        {
            choice = Selection(subject: shot, light: shot.lighting)
        }
        if let i = args.firstIndex(of: "--weather"), args.indices.contains(i + 1),
            let weather = Weather(rawValue: args[i + 1])
        {
            choice.weather = weather
        }
        if let i = args.firstIndex(of: "--second"), args.indices.contains(i + 1), let t = Int(args[i + 1]),
            (0...4).contains(t)
        {
            choice.instant = t
        }
        if args.contains("--dry") { choice.rainfall = 0 }
        if args.contains("--no-dispersion") { choice.dispersion = false }
        if args.contains("--pt") { choice.focusLight = false }
        if args.contains("--full") { choice.full = true }
        if args.contains("--lite") { choice.full = false }
        if let i = args.firstIndex(of: "--samples"), args.indices.contains(i + 1), let n = Int(args[i + 1]),
            [32, 96, 256, 1024, 4096].contains(n)
        {
            maximum = n
        }
    }

    func connect(_ view: MTKView) {
        traceViewer("connected")
        self.view = view
        view.isPaused = true
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.autoResizeDrawable = false
        view.colorPixelFormat = .bgra8Unorm_srgb
        view.delegate = self
    }

    func reload() async {
        let request = choice
        traceViewer("preparing " + choice.subject.rawValue)
        guard let device = view?.device ?? MTLCreateSystemDefaultDevice() else {
            error = ArgentError.rayTracingUnavailable.localizedDescription; loading = false; return
        }
        traceViewer("meter enabled \(meter != nil)")
        meter?.prepare()
        loading = true
        view?.isPaused = true
        error = nil
        revision += 1
        progress = 0
        repeatTask?.cancel()
        repeatCount = 0
        photonBytes = 0
        photonSeconds = 0
        focusPoint = nil
        settleTask?.cancel()
        preview = nil
        sensor = nil
        model = nil
        do {
            let ready = try await builder.build(request, device: device)
            try Task.checkCancellation()
            guard request == choice else { return }
            traceViewer("compiled")
            model = ready.model
            triangleCount = ready.model.triangleCount
            photonBytes = ready.model.causticBytes
            photonSeconds = ready.model.causticGPUSeconds
            original = ready.camera
            let keepLens = loaded?.subject.sameGlass == true && request.subject.sameGlass
            if loaded?.subject != request.subject && !keepLens {
                camera = request.subject.framed(ready.camera, aspect: dimensions.aspect)
                printSettings = ready.exposure
            } else if request.subject == .rain && loaded?.weather != request.weather {
                printSettings.ev = ready.exposure.ev
            }
            loaded = request
            loading = false
            hold = false
            stopped = false
            rebuild()
        } catch is CancellationError {
        } catch {
            if request == choice && !Task.isCancelled {
                self.error = error.localizedDescription
                meter?.stop()
                loading = false
            }
        }
    }

    func home() {
        if let original {
            camera = choice.subject.framed(original, aspect: dimensions.aspect)
            invalidate()
        }
    }

    func select(_ shot: StudioShot) {
        if shot == choice.subject { home(); return }
        var updated = choice
        updated.subject = shot
        updated.light = shot.lighting
        choice = updated
    }

    func layout(_ display: MTKView) {
        guard display.bounds.width >= 8, display.bounds.height >= 8 else { return }
        #if os(macOS)
            let density = display.window?.backingScaleFactor ?? 2
            let pixels: CGFloat = 2_560 * 1_600
        #else
            let density = display.traitCollection.displayScale
            let pixels: CGFloat = 1_280 * 960
        #endif
        let base = display.bounds.size
        let scale = min(density, sqrt(pixels / (base.width * base.height)))
        let target = CGSize(width: (base.width * scale).rounded(), height: (base.height * scale).rounded())
        if display.drawableSize == target && dimensions.width == Int(target.width)
            && dimensions.height == Int(target.height)
        {
            return
        }
        display.isPaused = true
        display.drawableSize = target
        resizeTask?.cancel()
        resizeTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let old = self.dimensions
            self.dimensions = RenderSize(Int(target.width), Int(target.height))
            if let pose = self.original,
                old.width <= 1 || self.camera == self.choice.subject.framed(pose, aspect: old.aspect)
            {
                self.camera = self.choice.subject.framed(pose, aspect: self.dimensions.aspect)
            }
            self.rebuild()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func rebuild() {
        guard let model, let view, !loading, dimensions.width >= 8,
            Int(view.drawableSize.width) == dimensions.width, Int(view.drawableSize.height) == dimensions.height
        else { return }
        do {
            sensor = try model.camera(camera, size: dimensions, maxBounces: choice.subject.optical ? 24 : 16)
            if choice.subject.optical { sensor?.radianceLimit = 110 }
            if choice.subject == .rain {
                sensor?.radianceLimit = 116
                sensor?.adaptiveDenoising = true
            }
            #if os(iOS)
                let pixels: Float = 129_600
            #else
                let pixels: Float = 850_000
            #endif
            let scale = min(1, sqrt(pixels / Float(dimensions.width * dimensions.height)))
            let target = RenderSize(
                max(1, Int((Float(dimensions.width) * scale).rounded())),
                max(1, Int((Float(dimensions.height) * scale).rounded())))
            preview = try model.camera(camera, size: target, maxBounces: 9)
            invalidate()
        } catch { self.error = error.localizedDescription }
    }

    var integrationSize: RenderSize {
        if meter?.orbit == true && meter?.nativeMotion == false { return preview?.size ?? dimensions }
        return dimensions
    }

    func invalidate(interactive: Bool = false) {
        guard let sensor else { return }
        settleTask?.cancel()
        repeatTask?.cancel()
        repeatCount = 0
        adjusting = interactive && meter == nil
        do {
            if adjusting {
                // Reuse the same small backing during a gesture. The settling
                // exposure is always captured afresh at full drawable size.
                settleTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(105)) } catch { return }
                    guard let self else { return }
                    self.invalidate()
                }
            } else {
                try sensor.reset(camera)
                preview?.clearTracking()
                orbitFrames = 0
                meter?.restart(samples: maximum)
            }
            revision += 1
            progress = 0
            milliseconds = 0
            stopped = false
            requiresPrint = true
            wake()
        } catch { self.error = error.localizedDescription }
    }

    func wake() {
        guard let view, sensor != nil else { return }
        view.isPaused =
            exportProgress != nil || !isFront || loading || error != nil
            || (!requiresPrint && (progress >= maximum || stopped))
    }

    func redisplay() {
        repeatTask?.cancel()
        repeatCount = 0
        requiresPrint = true
        wake()
    }

    func orbit(_ delta: CGSize) {
        guard let bounds = view?.bounds, bounds.width > 0, bounds.height > 0 else { return }
        let old = camera
        camera.orbit(
            yaw: Float(-delta.width / bounds.width) * 3.6, pitch: Float(delta.height / bounds.height) * 2.48)
        if camera.eye.y < 7 { camera = old; return }
        invalidate(interactive: true)
    }

    func zoom(_ factor: CGFloat) {
        camera.focalMM = min(focalRange.upperBound, max(focalRange.lowerBound, camera.focalMM * Float(factor)))
        invalidate(interactive: true)
    }

    func focus(_ p: CGPoint) {
        guard let frame = view?.bounds, let sensor, frame.width > 0, frame.height > 0,
            let distance = try? sensor.focusDistance(at: [Float(p.x / frame.width), Float(p.y / frame.height)])
        else { return }
        camera.focusMM = min(focusLimits.upperBound, max(focusLimits.lowerBound, distance))
        focusPoint = p
        focusIndicator?.cancel()
        focusIndicator = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { self.focusPoint = nil }
        }
        invalidate()
    }

    func export(measured: Bool = false) throws -> PhotoDocument {
        let previewFrame = measured && meter?.orbit == true && meter?.nativeMotion == false
        guard !adjusting, let active = previewFrame ? preview : sensor else {
            throw ArgentError.invalid("画像を準備中")
        }
        return try PhotoDocument(image: active.snapshot())
    }

    /// Keep the photographic gate, lens and pose exactly as composed.
    var fullSize: RenderSize {
        let scale = 3840.0 / Double(max(dimensions.width, dimensions.height))
        return RenderSize(
            max(1, Int((Double(dimensions.width) * scale).rounded())),
            max(1, Int((Double(dimensions.height) * scale).rounded())))
    }

    func stopExport() { exportTask?.cancel() }

    func suspend() {
        traceViewer("suspend")
        stopExport()
        meter?.stop()
        meter = nil
    }

    func renderPrint(raw: Bool, completion: @escaping @MainActor (Result<PhotoDocument, Error>) -> Void) {
        guard let device = view?.device, exportTask == nil, !loading, error == nil else { return }
        exportProgress = 0
        exportName = raw ? "OpenEXR" : "PNG"
        view?.isPaused = true
        let subject = choice, pose = camera
        var settings = CaptureOptions(size: fullSize, samples: maximum)
        settings.exposure = printSettings
        settings.denoise = filter
        settings.maxBounces = choice.subject.optical ? 24 : 18
        if choice.subject.optical { settings.radianceLimit = 110 }
        if choice.subject == .rain {
            settings.radianceLimit = 116
            settings.adaptiveDenoising = true
        }
        #if os(iOS)
            settings.tileSide = 416
            let prior = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        #else
            settings.tileSide = 896
        #endif
        let options = settings
        exportTask = Task { @MainActor in
            defer {
                #if os(iOS)
                    UIApplication.shared.isIdleTimerDisabled = prior
                #endif
                self.exportProgress = nil
                self.exportTask = nil
                self.wake()
            }
            do {
                let file = try await self.builder.capture(
                    subject, pose: pose, options: options, raw: raw, device: device
                ) { [weak self] value in
                    Task { @MainActor in
                        if let self, let previous = self.exportProgress {
                            self.exportProgress = max(value, previous)
                        }
                    }
                }
                try Task.checkCancellation()
                completion(.success(file))
            } catch is CancellationError {
            } catch { completion(.failure(error)) }
        }
    }

    private func exportProbeIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--measure-export"), args.indices.contains(i + 1),
            ["exr", "png"].contains(args[i + 1])
        else { return }
        let ext = args[i + 1]
        renderPrint(raw: ext == "exr") { result in
            do {
                let document = try result.get()
                let url = URL.documentsDirectory.appending(path: "ArgentMeasurements/Export." + ext)
                try document.content.write(to: url, options: .atomic)
                FileHandle.standardOutput.write(Data("Argent export complete\n".utf8))
            } catch {
                FileHandle.standardError.write(
                    Data(("Argent export error " + error.localizedDescription + "\n").utf8))
            }
        }
    }

    private func report() {
        guard let meter, meter.complete, let device = view?.device else { return }
        do {
            if let next = try meter.finishIfReady(for: self, device: device) {
                select(next)
            } else {
                self.meter = nil
                if meter.orbit { invalidate() } else { exportProbeIfRequested() }
            }
        } catch {
            meter.stop()
            self.meter = nil
            self.error = error.localizedDescription
        }
    }

    /// A drawable can be dropped even if its command buffer succeeds.
    /// Re-develop the already converged film, without adding an exposure.
    /// Never resubmit animation frames or count repeats as separate samples.
    private func retryDisplay(_ number: Int, id: Int, revision token: Int) -> Bool {
        guard number == maximum, id == presentationID, repeatCount < 5, !adjusting,
            !loading, error == nil
        else { return false }
        repeatCount += 1
        traceViewer("redisplay final frame \(number), try \(repeatCount)")
        meter?.repeatedPresentation(number, count: repeatCount)
        let delay = 25 * (1 << (repeatCount - 1))
        repeatTask?.cancel()
        repeatTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, token == revision, id == presentationID, !loading else { return }
            requiresPrint = true
            wake()
        }
        return true
    }

    private func cadence(moving: Bool, progress: Int) -> Int {
        #if os(iOS)
            switch ProcessInfo.processInfo.thermalState {
            case .serious: return moving || progress < 6 ? 30 : 5
            case .critical: return moving ? 15 : 2
            default: break
            }
        #endif
        return 60
    }

    func draw(in view: MTKView) {
        guard isFront, !loading, error == nil, exportProgress == nil, let sensor, let preview, inFlight < 2,
            Int(view.drawableSize.width) == sensor.size.width, Int(view.drawableSize.height) == sensor.size.height
        else { return }
        let orbitTrial = meter?.orbit == true
        let moving = adjusting || orbitTrial
        let small = moving && meter?.nativeMotion != true
        let active = small ? preview : sensor
        let accumulated = orbitTrial ? orbitFrames : (adjusting ? 0 : sensor.sampleCount)
        if accumulated == 0 { traceViewer("first sample") }
        let remaining = maximum - accumulated
        if (stopped || remaining <= 0) && !requiresPrint {
            view.isPaused = true
            return
        }
        let frequency = cadence(moving: moving, progress: accumulated)
        if view.preferredFramesPerSecond != frequency {
            view.preferredFramesPerSecond = frequency
        }
        guard let drawable = view.currentDrawable else { return }
        #if os(macOS)
            let quota = moving || hold ? 1 : (accumulated < 4 ? 2 : 4)
        #else
            let quota = 1
        #endif
        let count = stopped && accumulated > 0 ? 0 : max(0, min(quota, remaining))
        let token = revision
        let after = accumulated + count
        active.printSettings = printSettings
        active.denoise = filter
        if moving {
            var lens = camera
            if orbitTrial {
                lens = camera.inspectionOrbit(frame: orbitFrames, count: maximum)
            }
            do {
                if small {
                    try active.track(
                        lens.viewfinder(), seed: 211 &+ previewIndex, referenceWavelength: choice.subject.optical)
                } else {
                    try active.reset(lens, seed: 211 &+ previewIndex)
                }
            } catch {
                self.error = error.localizedDescription
                view.isPaused = true
                return
            }
            previewIndex &+= 1
            active.radianceLimit = small ? 12 : 60
            active.printSettings.halo = 0
            active.printSettings.iso = 0
        }
        presentationID += 1
        let id = presentationID
        let final = !moving && after == maximum
        if count > 0 { meter?.submit(after) }
        if (meter != nil && count > 0) || final {
            drawable.addPresentedHandler { [weak self] image in
                let moment = image.presentedTime
                Task { @MainActor in
                    guard let self, self.revision == token else { return }
                    if final && moment == 0 && self.retryDisplay(after, id: id, revision: token) { return }
                    if final && moment > 0 { self.repeatCount = 0 }
                    self.meter?.presented(after, at: moment)
                    self.report()
                }
            }
        }
        do {
            try active.draw(samples: count, to: drawable, scaled: small) { [weak self] cmd in
                let error = cmd.error?.localizedDescription
                let time = (cmd.gpuEndTime - cmd.gpuStartTime) * 1000
                let completed = CACurrentMediaTime()
                Task { @MainActor in
                    guard let self else { return }
                    self.inFlight -= 1
                    guard self.revision == token else { return }
                    if let error {
                        self.error = error
                        self.view?.isPaused = true
                        self.meter?.stop()
                    } else {
                        if !self.adjusting { self.progress = max(self.progress, after) }
                        self.milliseconds = time
                        if after >= self.maximum { traceViewer("reached sample target") }
                        if count > 0 {
                            self.meter?.completed(after, gpuMS: time, at: completed)
                            self.report()
                        }
                    }
                }
            }
            if count > 0 { repeatCount = 0 }
            if orbitTrial { orbitFrames = after }
            inFlight += 1
            requiresPrint = false
            if after >= maximum || stopped || adjusting { view.isPaused = true }
        } catch {
            self.error = error.localizedDescription
            meter?.stop()
            view.isPaused = true
        }
    }
}
