import Foundation
import Metal
import MetalRenderer
import LandscapeScenes
import ImageIO
import UniformTypeIdentifiers

struct Arguments {
    struct Invalid: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    var scenes = Landscape.allCases
    var model: URL?
    var skin = false
    var environment: URL?
    var eye, target: SIMD3<Float>?
    var fov, azimuth: Float?
    var lighting: CloudLighting?
    var exr = false
    var width = 1600
    var height = 900
    var time: Float = 0
    var output = URL(fileURLWithPath: "renders", isDirectory: true)
    var quality = RenderQuality.high
    var mode = RenderMode.shaded
    var frames = 0
    var samples = 0
    var live = false
    var scale: Float = 0.6
    var raySettings = TraceSettings()
    var denoise = true
    var saveLinear = false
    var elevation: Float?
    var exposure: Float?
    var coverage: Float?
    var cloudSeed: UInt32?
    var focalLength, fNumber, subjectDistance: Float?
    var shutterAngle: Float?
    var frameRate: Float = 24
    var handheld: Float = 0
    var intervals: Int?
    var film: FilmResponse? = .cinema

    static var usage: String {
        """
        swift run -c release render [\(Landscape.allCases.map(\.rawValue).joined(separator: "|"))|all]
          --model path.obj                Render a local asset instead of an example
          --skin                          Material study, or use skin shading on a local model
          --environment file.exr          Linear light probe, disables the sun unless --sun is given
          --eye x,y,z --target x,y,z      Camera position and look-at point
          --lens 35 --distance 2          Focal length in mm, distance to subject in meters
          --f-stop 2.8 --focus 2          Physical aperture and axial focus distance in meters
          --shutter-angle 180 --fps 24    Integrate moving objects and camera during exposure
          --intervals 8 --handheld 0.5    Time slices (must divide spp), operator movement
          --neutral                       Disable print response, grain and diffusion
          --grain 0.006 --diffusion 0.055 Override grain and lens scattering
          --fov 45 --azimuth 100          Degrees
          --scatter single|approximate|neural
          --size 1600x900                 Output size in pixels
          --time 0                        Fixed animation time in seconds
          --output renders                Destination directory
          --quality fast|balanced|high    Secondary pass quality
          --mode shaded|normals|depth|shadows|wireframe
          --sun 12                        Override sun elevation in degrees
          --clouds 0.5                    Cloud coverage between 0 and 1
          --cloud-seed 91                 Repeatable layout for convective clouds
          --exposure 0                    Override exposure in stops
          --samples 64                    Enable progressive Metal path tracing
          --live                          Animated rays with MetalFX denoising
          --scale 0.6                     Live input scale, 0.5 to 1.0
          --depth 6                       Maximum path length
          --aperture 0                    Thin lens radius in world units
          --focus 5                       Distance to the focal plane
          --noise 0                       Relative adaptive stopping threshold
          --exr                           Write scene-linear OpenEXR with --samples
          --raw                           Save unfiltered linear RGB as a .pfm file
          --no-denoise                    Disable the edge-aware output filter
          --benchmark 120                 Measure GPU time after warm-up
        """
    }

    init(_ args: [String]) throws {
        var i = 0
        var selectedExample = false
        while i < args.count {
            let key = args[i]
            i += 1
            if key == "--exr" { exr = true; continue }
            if key == "--skin" { skin = true; continue }
            if key == "--live" { live = true; continue }
            if key == "--no-denoise" { denoise = false; continue }
            if key == "--neutral" { film = nil; continue }
            if key == "--raw" { saveLinear = true; continue }
            if key == "all" { scenes = Landscape.allCases; selectedExample = true; continue }
            if let scene = Landscape(rawValue: key) { scenes = [scene]; selectedExample = true; continue }
            guard i < args.count else { throw Invalid(message: key) }
            let value = args[i]
            let invalid = Invalid(message: "\(key) \(value)")
            i += 1
            switch key {
            case "--model": model = URL(fileURLWithPath: value)
            case "--lens":
                guard let n = Float(value), (4...1000).contains(n) else { throw invalid }
                focalLength = n
            case "--distance":
                guard let n = Float(value), n.isFinite, n > 0 else { throw invalid }
                subjectDistance = n
            case "--f-stop":
                guard let n = Float(value), (0.3...128).contains(n) else { throw invalid }
                fNumber = n
            case "--shutter-angle":
                guard let n = Float(value), (0...360).contains(n) else { throw invalid }
                shutterAngle = n
            case "--fps":
                guard let n = Float(value), (1...1000).contains(n) else { throw invalid }
                frameRate = n
            case "--intervals":
                guard let n = Int(value), (1...4096).contains(n) else { throw invalid }
                intervals = n
            case "--handheld":
                guard let n = Float(value), (0...10).contains(n) else { throw invalid }
                handheld = n
            case "--grain":
                guard let n = Float(value), (0...0.2).contains(n) else { throw invalid }
                film?.grain = n
            case "--diffusion":
                guard let n = Float(value), (0...1).contains(n) else { throw invalid }
                film?.diffusion = n
            case "--cloud-seed":
                guard let seed = UInt32(value) else { throw invalid }
                cloudSeed = seed
            case "--environment": environment = URL(fileURLWithPath: value)
            case "--eye", "--target":
                let values = value.components(separatedBy: ",").compactMap(Float.init)
                guard values.count == 3, values.allSatisfy({ $0.isFinite }) else { throw invalid }
                if key == "--eye" { eye = SIMD3(values) } else { target = SIMD3(values) }
            case "--scatter":
                guard let c = CloudLighting.allCases.first(where: { String(describing: $0) == value }) else {
                    throw invalid
                }
                lighting = c
            case "--fov":
                guard let a = Float(value), (1...150).contains(a) else { throw invalid }
                fov = a
            case "--azimuth":
                guard let a = Float(value), a.isFinite else { throw invalid }
                azimuth = a
            case "--size":
                let tokens = value.components(separatedBy: "x")
                let parts = tokens.compactMap(Int.init)
                guard tokens.count == 2, parts.count == 2, parts.allSatisfy({ (1...16384).contains($0) }),
                    parts[0] * parts[1] <= 40_000_000
                else { throw invalid }
                width = parts[0]
                height = parts[1]
            case "--scale":
                guard let s = Float(value), (0.5...1).contains(s) else { throw invalid }
                scale = s
            case "--samples":
                guard let n = Int(value), (1...1_000_000).contains(n) else { throw invalid }
                samples = n
            case "--depth":
                guard let n = Int(value), (1...32).contains(n) else { throw invalid }
                raySettings.maxDepth = n
            case "--aperture":
                guard let r = Float(value), r.isFinite, r >= 0 else { throw invalid }
                raySettings.aperture = r
            case "--focus":
                guard let f = Float(value), f.isFinite, f > 0 else { throw invalid }
                raySettings.focusDistance = f
            case "--noise":
                guard let threshold = Float(value), threshold.isFinite, threshold >= 0 else { throw invalid }
                raySettings.noiseThreshold = threshold
            case "--time":
                guard let t = Float(value), t.isFinite else { throw invalid }
                time = t
            case "--quality":
                guard let q = RenderQuality(rawValue: value) else { throw invalid }
                quality = q
            case "--mode":
                guard let m = RenderMode.allCases.first(where: { String(describing: $0) == value }) else {
                    throw invalid
                }
                mode = m
            case "--output":
                output = URL(fileURLWithPath: value, isDirectory: true)
            case "--benchmark":
                guard let count = Int(value), count > 0 else { throw invalid }
                frames = count
            case "--sun":
                guard let angle = Float(value), (-5...90).contains(angle) else { throw invalid }
                elevation = angle
            case "--clouds":
                guard let value = Float(value), (0...1).contains(value) else { throw invalid }
                coverage = value
            case "--exposure":
                guard let ev = Float(value), (-10...10).contains(ev) else { throw invalid }
                exposure = ev
            default: throw invalid
            }
        }
        if selectedExample && (model != nil || skin) {
            throw Invalid(message: "Choose a model, a study or a built-in scene.")
        }
        if focalLength != nil && (fov != nil || raySettings.aperture != 0) {
            throw Invalid(message: "Use --lens on its own or with --f-stop and --focus.")
        }
        if fNumber != nil && (focalLength == nil || samples == 0) {
            throw Invalid(message: "Use --f-stop with --lens and --samples.")
        }
        if (intervals != nil || args.contains("--fps")) && shutterAngle == nil {
            throw Invalid(message: "Specify --shutter-angle with --intervals or --fps.")
        }
        if shutterAngle != nil
            && (samples == 0 || raySettings.noiseThreshold != 0 || samples % (intervals ?? 1) != 0)
        {
            throw Invalid(message: "Use a fixed --samples count divisible by --intervals.")
        }
        if film == nil && (args.contains("--grain") || args.contains("--diffusion")) {
            throw Invalid(message: "Remove --neutral to adjust grain or diffusion.")
        }
        guard samples == 0 || (mode == .shaded && frames == 0) else {
            throw Invalid(message: "Use --samples with shaded mode and without --benchmark.")
        }
        if live && (mode != .shaded || samples > 0) {
            throw Invalid(message: "Use --live in shaded mode without --samples.")
        }
        if samples == 0 && (exr || saveLinear || !denoise) { throw Invalid(message: "Specify --samples.") }
    }
}

func benchmark(_ renderer: Renderer, _ world: World, _ args: Arguments) throws {
    var world = world
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm_srgb,
        width: args.width, height: args.height, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .private
    guard let texture = renderer.device.makeTexture(descriptor: desc) else {
        throw RenderError.allocation("Benchmark")
    }
    var samples = [Double]()
    for i in -5..<args.frames {
        let time = args.time + Float(i) / 60
        let cmd = try renderer.render(world.scene(at: time), camera: world.camera, time: time, to: texture)
        cmd.waitUntilCompleted()
        if let e = cmd.error { throw e }
        if i >= 0 { samples.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000) }
    }
    samples.sort()
    print(
        String(
            format: "  GPU (n=%d) median %.2f ms, p95 %.2f ms", args.frames, samples[args.frames / 2],
            samples[Int(Double(args.frames - 1) * 0.95)]))
}

func temporal(_ renderer: Renderer, _ source: World, _ args: Arguments) throws -> CGImage {
    var world = source
    let tracer = try renderer.makeLiveTracer(
        world.scene, camera: world.camera, width: args.width, height: args.height,
        scale: args.scale, maxDepth: args.raySettings.maxDepth)
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm_srgb,
        width: args.width, height: args.height, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = .private
    guard let target = renderer.device.makeTexture(descriptor: desc) else {
        throw RenderError.allocation("Live target")
    }
    var times = [Double]()
    let count = max(1, args.frames)
    for i in -24..<count {
        try autoreleasepool {
            let t = max(0, args.time + Float(i) / 60)
            let command = try tracer.render(world.scene(at: t), camera: world.camera, time: t, to: target)
            command.waitUntilCompleted()
            if let error = command.error { throw error }
            if i >= 0 { times.append((command.gpuEndTime - command.gpuStartTime) * 1000) }
        }
    }
    times.sort()
    print(
        String(
            format: "  Live GPU (n=%d) median %.2f ms, p95 %.2f ms", count, times[count / 2],
            times[Int(Double(count - 1) * 0.95)]))
    return try tracer.snapshot()
}

func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.contains("--help") { print(Arguments.usage); return }
    let args = try Arguments(arguments)
    try FileManager.default.createDirectory(at: args.output, withIntermediateDirectories: true)
    let renderer = try Renderer(quality: args.quality)
    renderer.filmResponse = args.film
    renderer.mode = args.mode
    print("\(renderer.device.name) • \(args.width) × \(args.height) • \(args.quality)")
    let inputs: [Landscape?] = args.model == nil && !args.skin ? args.scenes.map(Optional.some) : [nil]
    for choice in inputs {
        try autoreleasepool {
            let aspect = Float(args.width) / Float(args.height)
            let name: String
            var world: World
            if let url = args.model {
                let asset = try renderer.loader.loadAsset(at: url)
                let sun = Sun(
                    azimuth: 321, elevation: 34, shadowCenter: asset.center, shadowRadius: asset.radius * 1.08)
                var setup = Scene(models: asset.models, sun: sun, haze: 0, exposure: -0.12)
                if args.skin {
                    for i in setup.models.indices {
                        setup.models[i].material.surface = .skin
                        setup.models[i].material.metallic = 0
                        setup.models[i].material.specular = 0.69
                        setup.models[i].material.roughness = 0.42
                    }
                }
                world = World(scene: setup, camera: asset.camera(aspectRatio: aspect))
                name = url.deletingPathExtension().lastPathComponent
            } else if args.skin {
                world = try World.skinStudy(using: renderer.loader)
                name = "skin"
            } else if let choice {
                world = try choice.makeWorld(using: renderer.loader, quality: args.quality)
                let framing = Navigation(camera: world.camera, scene: choice)
                world.camera = framing.view(at: args.time, moving: false, aspectRatio: aspect)
                name = choice.rawValue
            } else {
                throw RenderError.invalidResource
            }
            if let eye = args.eye { world.camera.position = eye }
            if let target = args.target { world.camera.target = target }
            if let fov = args.fov { world.camera.fieldOfView = fov }
            if let d = args.subjectDistance {
                world.camera.position = world.camera.target - world.camera.forward * d
            }
            let pose = world.camera
            var settings = args.raySettings
            let lens = args.focalLength.map {
                Lens(focalLength: $0, fNumber: args.fNumber ?? 2.8, focusDistance: settings.focusDistance)
            }
            if let lens {
                world.camera = try lens.frame(pose, aspectRatio: aspect)
                settings = lens.applying(to: settings)
            }
            world.camera = CameraMove.handheldPose(world.camera, seconds: args.time, strength: args.handheld)
            if let azimuth = args.azimuth { world.scene.sun.azimuth = azimuth }
            if let url = args.environment {
                world.scene.environmentMap = try renderer.loader.loadEnvironment(at: url)
                world.scene.clouds = nil
                if args.elevation == nil { world.scene.sun.intensity = 0 }
            }
            if let lighting = args.lighting { world.scene.clouds?.lighting = lighting }
            if let seed = args.cloudSeed { world.scene.clouds?.seed = seed }
            if let angle = args.elevation { world.scene.sun.elevation = angle }
            if let coverage = args.coverage { world.scene.clouds?.coverage = coverage }
            if let ev = args.exposure { world.scene.exposure = ev }
            let scene = world.scene(at: args.time)
            let rendered: CGImage
            var suffix = args.mode == .shaded ? "" : "-\(args.mode)"
            if args.live {
                rendered = try temporal(renderer, world, args)
                suffix = "-live"
            } else if let angle = args.shutterAngle {
                let shutter = Shutter(frameRate: args.frameRate, angle: angle)
                let count =
                    args.intervals ?? (1...min(8, args.samples)).last(where: { args.samples % $0 == 0 }) ?? 1
                let recorder = try renderer.makeExposureRenderer(
                    scene, camera: pose, width: args.width, height: args.height, settings: settings)
                recorder.denoise = args.denoise
                try recorder.expose(
                    center: args.time, shutter: shutter, intervals: count,
                    samplesPerInterval: args.samples / count
                ) { t in
                    let camera = CameraMove.handheldPose(pose, seconds: t, strength: args.handheld)
                    return ExposureSample(scene: world.scene(at: t), camera: camera, time: t, lens: lens)
                }
                rendered = try recorder.snapshot()
                suffix = "-motion-\(args.samples)"
                print(
                    String(
                        format: "  %d intervals, %.2f ms open, trace GPU %.3f s",
                        count, shutter.duration * 1000, recorder.lastGPUTime))
                if args.exr {
                    try recorder.writeEXR(to: args.output.appendingPathComponent(name + suffix + ".exr"))
                }
                if args.saveLinear {
                    try recorder.writePFM(to: args.output.appendingPathComponent(name + suffix + ".pfm"))
                }
            } else if args.samples > 0 {
                let start = DispatchTime.now().uptimeNanoseconds
                let tracer = try renderer.makePathTracer(
                    scene, camera: world.camera, time: args.time,
                    width: args.width, height: args.height, settings: settings)
                tracer.denoise = args.denoise
                try tracer.refine(samples: args.samples)
                rendered = try tracer.snapshot()
                let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
                print(
                    String(
                        format: "  %d spp • trace GPU %.3f s • setup + trace + resolve %.3f s",
                        args.samples, tracer.lastGPUTime, elapsed))
                suffix = "-pt-\(args.samples)"
                if args.exr { try tracer.writeEXR(to: args.output.appendingPathComponent(name + suffix + ".exr")) }
                if args.saveLinear {
                    try tracer.writePFM(to: args.output.appendingPathComponent(name + suffix + ".pfm"))
                }
            } else {
                rendered = try renderer.snapshot(
                    scene, camera: world.camera, time: args.time, width: args.width, height: args.height)
            }
            let file = args.output.appendingPathComponent(name + suffix + ".png")
            guard
                let dst = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)
            else {
                throw RenderError.allocation("PNG")
            }
            CGImageDestinationAddImage(dst, rendered, nil)
            guard CGImageDestinationFinalize(dst) else { throw RenderError.execution("PNG \(file.path)") }
            print("\(file.path) • \(world.scene.models.reduce(0) { $0 + $1.triangleCount }) triangles")
            if args.frames > 0 && !args.live { try benchmark(renderer, world, args) }
        }
    }
}

do {
    try run()
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n\(Arguments.usage)\n".utf8))
    exit(EXIT_FAILURE)
}
