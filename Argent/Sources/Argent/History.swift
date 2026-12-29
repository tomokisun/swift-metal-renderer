import Foundation
import Metal

/// Two private buffers let the GPU read the last developed pose without
/// feeding back partially written pixels. All updates use the engine queue.
final class History {
    private struct Pixel {
        var valueCount: Quad
        var normalDepth: SIMD4<Float16>
        var tintMoment: SIMD4<Float16>
    }

    var input, output: MTLBuffer
    var previous: LensState?
    var pending = true

    init(size: RenderSize, device: MTLDevice) throws {
        let bytes = MemoryLayout<Pixel>.stride * size.width * size.height
        guard bytes <= device.maxBufferLength,
            let read = device.makeBuffer(length: bytes, options: .storageModePrivate),
            let write = device.makeBuffer(length: bytes, options: .storageModePrivate)
        else { throw ArgentError.resource("Temporal reconstruction") }
        read.label = "Prior view"
        write.label = "New view"
        input = read
        output = write
    }

    func advance(to lens: LensState) {
        if !pending { return }
        swap(&input, &output)
        previous = lens
        pending = false
    }

    func invalidate() {
        previous = nil
        pending = true
    }
}
