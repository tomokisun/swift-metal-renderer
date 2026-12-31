import CoreGraphics
import Foundation
import Metal
import simd

/// The one surface a picture's light is added up on. Keep it between pictures of the same size.
public struct GatheringSurface: ~Copyable {
    /// The sum of the samples: radiance in RGB, and in alpha how many of them came through their veils.
    public let light: MTLTexture

    /// Starts a picture. The output is written once, together with the last sample.
    public consuming func open(_ count: SampleCount, onto output: MTLTexture) -> OpenPicture {
        OpenPicture(surface: self, output: output, samples: count.samples[...])
    }
}

/// A picture still waiting for samples. Drawing one takes the picture and gives it back for the next,
/// so none can be repeated, skipped or developed early.
public struct OpenPicture: ~Copyable {
    fileprivate let surface: GatheringSurface
    fileprivate let output: MTLTexture
    fileprivate let samples: ArraySlice<PictureSample>

    /// The sample to draw next.
    public var sample: PictureSample { samples[samples.startIndex] }

    /// Gives up the picture and keeps its surface. The output stays as it was.
    public consuming func abandon() -> GatheringSurface { surface }

    fileprivate consuming func afterDrawing() -> OpenPicture {
        OpenPicture(surface: surface, output: output, samples: samples.dropFirst())
    }
}

/// What one submitted sample leaves to be done.
public enum GatheringStep: ~Copyable {
    /// More samples are needed. The command draws the one that was given.
    case next(OpenPicture, MTLCommandBuffer)
    /// The command draws the last sample and develops the picture.
    case developed(GatheringSurface, MTLCommandBuffer)
}

extension Renderer {
    /// Allocates the surface for pictures of one size.
    public func makeGatheringSurface(width: Int, height: Int) throws -> GatheringSurface {
        guard (1...16384).contains(width), (1...16384).contains(height) else { throw RenderError.invalidResource }
        return try GatheringSurface(light: device.texture("Gathered light", .rgba16Float, width, height))
    }

    /// Submits one sample of a picture. Pass the scene and the camera as they are at the sample's place in the
    /// shutter. The renderer moves the pixel, the lens of `Scene.focus` and the sun's disc by itself.
    ///
    /// A veil is something laid over the developed picture, such as dust. Its closure runs once the renderer's
    /// `depth` and `matte` hold this sample, and returns a texture whose alpha is the share of light it hides.
    public func render(
        _ scene: Scene, camera: Camera, time: Float, through picture: consuming OpenPicture,
        behind veil: ((MTLCommandBuffer) throws -> MTLTexture?)? = nil
    ) throws -> GatheringStep {
        let sample = picture.sample
        let method: DrawMethod =
            sample.count == .one
            ? .once : .gathering(GatheringTurn(sample: sample, light: picture.surface.light, veil: veil))
        let command = try encode(scene, camera: camera, time: time, to: picture.output, by: method)
        command.commit()
        return sample.isLast ? .developed(picture.abandon(), command) : .next(picture.afterDrawing(), command)
    }

    /// Averages a still from `count` draws and waits for readback.
    public func snapshot(
        gathering count: SampleCount, width: Int, height: Int, moment: (PictureSample) throws -> ExposureSample
    ) throws -> CGImage {
        let output = try device.texture(
            "Snapshot", .bgra8Unorm_srgb, width, height, usage: .renderTarget, storage: .shared)
        var picture = try makeGatheringSurface(width: width, height: height).open(count, onto: output)
        while true {
            let given = try moment(picture.sample)
            switch try render(given.scene, camera: given.camera, time: given.time, through: picture) {
            case let .next(rest, command):
                try command.finish()
                picture = rest
            case let .developed(_, command):
                try command.finish()
                return try output.sRGBImage()
            }
        }
    }
}

enum DrawMethod {
    case once
    case rebuilding(TemporalUpscaler)
    case gathering(GatheringTurn)

    var upscaler: TemporalUpscaler? {
        guard case let .rebuilding(upscaler) = self else { return nil }
        return upscaler
    }

    func canDevelop(onto format: MTLPixelFormat) -> Bool {
        switch self {
        case .once, .gathering: [.bgra8Unorm_srgb, .rgba16Float].contains(format)
        case .rebuilding: format == .bgra8Unorm_srgb
        }
    }

    var turn: GatheringTurn? {
        guard case let .gathering(turn) = self else { return nil }
        return turn
    }
}

struct GatheringTurn {
    private static let goldenTurn: Float = 2 * .pi * 0.618_034
    private static let timesWhite: Float = 16
    private static let brightestDraw: Float = 128
    private static let sharpestBias: Float = -1

    let sample: PictureSample
    let light: MTLTexture
    let veil: ((MTLCommandBuffer) throws -> MTLTexture?)?

    var load: MTLLoadAction { sample.index == 0 ? .clear : .load }

    func lit(_ scene: Scene) -> Scene {
        var scene = scene
        scene.sun = sample.sunlight(from: scene.sun)
        scene.sun.shadowBlur = nil
        scene.focus = nil
        return scene
    }

    func frame(_ still: FrameUniforms, of scene: Scene, seenFrom camera: Camera, litBy sun: Sun) -> FrameUniforms {
        var frame = still
        let size = SIMD2(Float(light.width), Float(light.height))
        var shift = sample.pixel / size
        if let focus = scene.focus {
            let offset = sample.lens * focus.apertureRadius
            let step = camera.right * offset.x + camera.up * offset.y
            var eye = camera
            eye.position += step
            eye.target += step
            frame.viewProjection = eye.viewProjection(aspectRatio: size.x / size.y)
            frame.camera += V4(step, 0)
            let halfHeight = camera.verticalSlope * focus.distance
            shift += SIMD2(offset.x * size.y / size.x, -offset.y) / (2 * halfHeight)
        }
        frame.shift(by: shift)
        frame.shadowMatrix = sun.shadowMatrix
        let samplesPerSide = Float(sample.count.value).squareRoot()
        frame.sampling = [
            max(Self.sharpestBias, -log2(samplesPerSide)),
            min(Self.brightestDraw, Self.timesWhite / frame.atmosphere.y), Float(sample.index) * Self.goldenTurn,
            Float(sample.index % 2),
        ]
        return frame
    }
}

extension MTLCommandBuffer {
    fileprivate func finish() throws {
        waitUntilCompleted()
        if let error { throw RenderError.execution(error.localizedDescription) }
    }
}
