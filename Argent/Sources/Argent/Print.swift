import Metal
import CoreGraphics
import Foundation

extension Engine {
    // Optical operations run exactly once on the entire reconstructed image.
    // This keeps mip levels, Bayer phase, vignetting and grain independent of tile size.
    func encodePrint(
        on cmd: MTLCommandBuffer, to target: MTLTexture, radiance source: MTLTexture,
        secondary: MTLTexture?, settings: ViewUniforms
    ) throws {
        var constants = settings
        let mosaic = constants.detector.x > 0
        if source.mipmapLevelCount > 1 && (mosaic || constants.film.z > 0) && constants.path.w == 0 {
            guard let blit = cmd.makeBlitCommandEncoder() else { throw ArgentError.resource("Halo") }
            blit.generateMipmaps(for: source)
            blit.endEncoding()
        }
        var display = source
        if mosaic {
            guard let destination = secondary else { throw ArgentError.resource("Bayer scratch") }
            var steps = [(capture, source, destination), (decode, destination, source)]
            if source.width != target.width || source.height != target.height {
                // Filter sensor chroma once per source pixel. Only the final
                // radiance is interpolated at the drawable's pixel centers.
                steps.append((chroma, source, destination))
                display = destination
                constants.detector.w = 1
            }
            for (pipeline, input, output) in steps {
                guard let encoder = cmd.makeComputeCommandEncoder() else { throw ArgentError.resource("Bayer") }
                encoder.setComputePipelineState(pipeline)
                encoder.setBytes(&constants, length: MemoryLayout<ViewUniforms>.stride, index: 0)
                encoder.setTexture(input, index: 0)
                encoder.setTexture(output, index: 1)
                let w = pipeline.threadExecutionWidth
                let h = max(1, min(4, pipeline.maxTotalThreadsPerThreadgroup / w))
                encoder.dispatchThreads(
                    MTLSize(width: input.width, height: input.height, depth: 1),
                    threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
                encoder.endEncoding()
            }
        }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let render = cmd.makeRenderCommandEncoder(descriptor: pass) else {
            throw ArgentError.resource("Print")
        }
        render.setRenderPipelineState(finish)
        render.setFragmentBytes(&constants, length: MemoryLayout<ViewUniforms>.stride, index: 0)
        render.setFragmentTexture(display, index: 0)
        render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        render.endEncoding()
    }

    func printBuffer(size: RenderSize) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb,
            width: size.width, height: size.height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .renderTarget
        guard let target = device.makeTexture(descriptor: descriptor) else {
            throw ArgentError.resource("Print buffer")
        }
        return target
    }

    func readImage(_ target: MTLTexture) throws -> CGImage {
        let size = RenderSize(target.width, target.height)
        var bytes = Data(count: size.width * size.height * 4)
        bytes.withUnsafeMutableBytes { p in
            target.getBytes(
                p.baseAddress!, bytesPerRow: size.width * 4,
                from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
        }
        let alpha = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let provider = CGDataProvider(data: bytes as CFData),
            let img = CGImage(
                width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size.width * 4, space: space, bitmapInfo: alpha.union(.byteOrder32Little),
                provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw ArgentError.resource("CGImage") }
        return img
    }

}
