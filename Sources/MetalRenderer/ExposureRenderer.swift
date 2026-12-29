import CoreGraphics
import Foundation
import Metal

/// World state at one instant within an exposure. Geometry buffers are shared
/// with the original scene. Parent transforms, lights, wind and lens may move.
public struct ExposureSample {
    /// Scene at this instant.
    public var scene: Scene
    /// Uncropped camera pose at this instant.
    public var camera: Camera
    /// Animation time used by the simulated water, wind and sky.
    public var time: Float
    /// Optional physical lens to apply to this pose.
    public var lens: Lens?

    /// Creates a subframe. Lens parameters override the tracer's pinhole or aperture.
    public init(scene: Scene, camera: Camera, time: Float, lens: Lens? = nil) {
        self.scene = scene
        self.camera = camera
        self.time = time
        self.lens = lens
    }
}

extension Renderer {
    /// Creates a reusable path tracer for real shutter integration. Object identity
    /// is fixed for a shot. Recreate the recorder when changing meshes or textures.
    public func makeExposureRenderer(
        _ scene: Scene, camera: Camera, width: Int, height: Int,
        settings: TraceSettings = TraceSettings()
    ) throws -> ExposureRenderer {
        // Adaptive termination would discard later shutter times selectively.
        guard settings.noiseThreshold == 0 else { throw RenderError.invalidTrace }
        let tracer = try buildTracer(
            scene, camera: camera, time: 0, width: width, height: height,
            settings: settings, refittable: true)
        return ExposureRenderer(tracer)
    }
}

/// A sequence of individually exposed frames. A new exposure discards the last image.
/// All methods must run on the same serial drawing context as the owning renderer.
public final class ExposureRenderer {
    private let film: PathTracer
    private var ready = false

    fileprivate init(_ tracer: PathTracer) { film = tracer }

    /// Whether to apply an edge-aware filter to the display image.
    public var denoise: Bool {
        get { film.denoise }
        set { film.denoise = newValue }
    }

    /// Number of paths per pixel in the completed frame.
    public var samples: Int { ready ? film.samples : 0 }

    /// Total GPU time spent integrating the last frame, in seconds.
    public var lastGPUTime: Double { film.lastGPUTime }

    /// Integrates light before display filtering and tone mapping. The sample
    /// function is invoked in increasing time order to support fixed-step animation.
    public func expose(
        center: Float, shutter: Shutter = Shutter(), intervals: Int = 8,
        samplesPerInterval: Int = 8, sample: (Float) throws -> ExposureSample
    ) throws {
        ready = false
        let times = try shutter.sampleTimes(center: center, count: intervals)
        guard samplesPerInterval > 0, samplesPerInterval <= 1_000_000 / intervals else {
            throw RenderError.invalidTrace
        }
        for (index, time) in times.enumerated() {
            let pose = try sample(time)
            if index == 0 {
                film.reset(camera: pose.camera)
                film.exposure = pose.scene.exposure
            }
            try film.integrate(pose, paths: samplesPerInterval)
        }
        ready = true
    }

    /// Writes a display image to a BGRA8 sRGB render target.
    @discardableResult
    public func render(to texture: MTLTexture) throws -> MTLCommandBuffer {
        guard ready else { throw RenderError.invalidTrace }
        return try film.render(to: texture)
    }

    /// Returns a display-referred snapshot of the current frame.
    public func snapshot() throws -> CGImage {
        guard ready else { throw RenderError.invalidTrace }
        return try film.snapshot()
    }

    /// Returns scene-linear radiance averaged across all subframes.
    public func linearPixels() throws -> [SIMD3<Float>] {
        guard ready else { throw RenderError.invalidTrace }
        return try film.linearPixels()
    }

    /// Exports the integrated scene-linear exposure to an OpenEXR file.
    public func writeEXR(to url: URL) throws {
        guard ready else { throw RenderError.invalidTrace }
        try film.writeEXR(to: url)
    }

    /// Exports the integrated scene-linear exposure to a PFM file.
    public func writePFM(to url: URL) throws {
        guard ready else { throw RenderError.invalidTrace }
        try film.writePFM(to: url)
    }
}
