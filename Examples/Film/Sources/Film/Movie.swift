import AVFoundation
import Foundation
import LandscapeScenes
import Metal
import MetalRenderer
import simd

private struct Shot {
    let scene: Landscape
    let seconds: Int
    let focalLength: Float
    let stop: Float
    let intervals: Int
    let spp: Int

    init(_ scene: Landscape, _ seconds: Int, _ mm: Float, _ f: Float, _ intervals: Int, _ spp: Int) {
        self.scene = scene
        self.seconds = seconds
        focalLength = mm
        stop = f
        self.intervals = intervals
        self.spp = spp
    }

    func sample(_ world: inout World, seconds t: Float) -> ExposureSample {
        let home = world.camera
        let duration = Float(seconds)
        let moment = max(0, min(duration, t))
        let phase = moment / duration
        var start = home, end = home
        var strength: Float = 0.14, animation = moment
        var focus: Float?
        func orbit(_ angle: Float, _ from: Float, _ to: Float) {
            let offset = normalize(home.position - home.target)
            start.position = home.target + simd_quatf(angle: -angle / 2, axis: [0, 1, 0]).act(offset) * from
            end.position = home.target + simd_quatf(angle: angle / 2, axis: [0, 1, 0]).act(offset) * to
        }
        switch scene {
        case .alpine:
            orbit(0.117, 5500, 5030)
            start.position.y -= 75
            end.position.y += 94
            animation *= 2.2
            strength = 0.08
        case .cumulus:
            start.position += [-82, 26, 98]
            start.target += [89, 0, 66]
            end.position += [82, 97, -98]
            end.target += [-180, -56, -85]
            strength = 0.12
        case .lagoon:
            let delta = SIMD3<Float>(0.62, -0.32, -0.85)
            start.position -= delta
            start.target -= delta
            end.position += delta
            end.target += delta
            start.target.y += 1.36
            end.target.y += 0.1
            strength = 0.66
        case .meadow:
            start.position.x -= 0.22
            end.position.x += 0.26
            end.position.y += 0.13
            end.target.x += 3.5
            strength = 0.85
        case .gravel:
            orbit(-0.24, 1.38, 1.24)
            focus = Lens.focus(from: 1.58, to: 1.1, fraction: (phase - 0.12) / 0.7)
            strength = 0.5
        case .armillary:
            if focalLength > 100 {
                orbit(0.115, 6.13, 5.65)
                start.target = [0.14, 1.84, 0]
                end.target = [-0.1, 1.91, 0]
                let d = 6.13 - CameraMove.ease(phase) * 0.48
                focus = d - Lens.focus(from: 1.29, to: 0.51, fraction: phase * 1.3)
                animation += 2
                strength = 0.105
            } else {
                orbit(-0.24, 10.32, 9.72)
                strength = 0.16
            }
        case .impact:
            orbit(-0.18, 17.6, 14.5)
            start.target.y = 1.52
            end.target.y = 1.35
            animation = 0.85 + 0.51 * moment
            strength = 0.24
        }
        let move = CameraMove(from: start, to: end, duration: duration, handheld: strength)
        let camera = move.camera(at: moment)
        let lens = Lens(focalLength: focalLength, fNumber: stop, focusDistance: focus)
        return ExposureSample(scene: world.scene(at: animation), camera: camera, time: animation, lens: lens)
    }
}

@main struct Film {
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.contains("--help") {
            print("Film output.mp4 [--quick] [--proof]")
            return
        }
        let draft = args.contains("--quick")
        let proof = args.contains("--proof")
        let width = draft ? 960 : 1920, height = draft ? 540 : 1080
        let fps: Int32 = 24
        let shutter = Shutter(frameRate: Float(fps), angle: 180)
        // Sequence in meters. The same film response is used for every cut.
        let shots = [
            Shot(.alpine, 4, 35, 8, 4, 36),
            Shot(.cumulus, 4, 24, 8, 4, 32),
            Shot(.lagoon, 3, 24, 6.3, 8, 96),
            Shot(.meadow, 3, 24, 8, 4, 48),
            Shot(.gravel, 3, 85, 3.2, 6, 96),
            Shot(.armillary, 2, 50, 4, 8, 96),
            Shot(.armillary, 2, 135, 2, 8, 128),
            Shot(.impact, 4, 50, 3.2, 16, 96),
        ]
        let url = URL(fileURLWithPath: args.first(where: { !$0.hasPrefix("--") }) ?? "Ridgeline.mp4")
        guard !FileManager.default.fileExists(atPath: url.path) else { throw CocoaError(.fileWriteFileExists) }
        let renderer = try Renderer(quality: draft ? .balanced : .high)
        renderer.filmResponse = .cinema
        guard renderer.supportsPathTracing else { throw RenderError.rayTracingUnavailable }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: draft ? 7_000_000 : 30_000_000,
                AVVideoExpectedSourceFrameRateKey: Int(fps), AVVideoMaxKeyFrameIntervalKey: Int(fps),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        guard writer.canAdd(input) else { throw RenderError.invalidResource }
        var attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
            size: .init(width: width, height: height), compatibility: .metalTexture)
        attributes.backing = .ioSurface
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        guard let pool = receiver.pixelBufferPool else { throw RenderError.allocation("Encoder pixel pool") }
        let frames = try FrameEncoder(renderer: renderer, width: width, height: height, pool: pool)
        var frameID: Int64 = 0
        do {
            for shot in shots {
                var world = try shot.scene.makeWorld(using: renderer.loader, quality: renderer.quality)
                let recorder = try renderer.makeExposureRenderer(
                    world.scene, camera: world.camera, width: width, height: height,
                    settings: TraceSettings(maxDepth: shot.scene == .armillary ? 8 : 6, radianceLimit: 35))
                let count = proof ? 3 : Int(fps) * shot.seconds
                for index in 0..<count {
                    let center = proof ? Float(index) * Float(shot.seconds) / 2 : (Float(index) + 0.5) / Float(fps)
                    let frame = try autoreleasepool {
                        try recorder.expose(
                            center: center, shutter: shutter, intervals: draft ? 2 : shot.intervals,
                            samplesPerInterval: draft ? 2 : shot.spp / shot.intervals
                        ) { t in
                            shot.sample(&world, seconds: t)
                        }
                        return try frames.prepare(recorder)
                    }
                    try await receiver.append(frame, with: CMTime(value: frameID, timescale: fps))
                    frameID += 1
                    if index % Int(fps) == 0 || index == count - 1 {
                        let line = "\(shot.scene.rawValue) \(index+1)/\(count), frame \(frameID)\n"
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                }
            }
            receiver.finish()
            writer.endSession(atSourceTime: CMTime(value: frameID, timescale: fps))
            await writer.finishWriting()
            if let error = writer.error { throw error }
            print(url.path, frameID, "frames")
        } catch {
            writer.cancelWriting()
            throw error
        }
    }
}

private final class FrameEncoder {
    private let width, height: Int
    private let pool: CVMutablePixelBuffer.Pool
    private let cache: CVMetalTextureCache

    init(renderer: Renderer, width: Int, height: Int, pool: CVMutablePixelBuffer.Pool) throws {
        self.width = width
        self.height = height
        self.pool = pool
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, renderer.device, nil, &cache) == kCVReturnSuccess, let cache
        else {
            throw RenderError.allocation("CVMetalTextureCache")
        }
        self.cache = cache
    }

    func prepare(_ film: ExposureRenderer) throws -> CVReadOnlyPixelBuffer {
        let frame = try pool.makeMutablePixelBuffer()
        try frame.withUnsafeBuffer { buffer in
            var cv: CVMetalTexture?
            let attributes = [kCVMetalTextureUsage: MTLTextureUsage.renderTarget.rawValue] as CFDictionary
            let status = CVMetalTextureCacheCreateTextureFromImage(
                nil, cache, buffer, attributes, .bgra8Unorm_srgb,
                width, height, 0, &cv)
            guard status == kCVReturnSuccess, let cv, let target = CVMetalTextureGetTexture(cv) else {
                throw RenderError.allocation("Video frame")
            }
            try withExtendedLifetime(cv) {
                let cmd = try film.render(to: target)
                cmd.waitUntilCompleted()
                if let error = cmd.error { throw error }
            }
        }
        return CVReadOnlyPixelBuffer(frame)
    }
}
