import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Benchmark preprocessing only. The two arms must have the same dimensions,
// color profile, center crop, encoding, and no source metadata or filenames.
enum PreparationError: Error {
    case badArguments, source(URL), encoding(URL)
}

func decode(_ file: URL, maxEdge: Int) throws -> CGImage {
    let settings: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxEdge,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let input = CGImageSourceCreateWithURL(file as CFURL, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(input, 0, settings as CFDictionary)
    else { throw PreparationError.source(file) }
    return image
}

func canvas(_ width: Int, _ height: Int) -> CGContext {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
}

func place(_ image: CGImage, context: CGContext, rect: CGRect) {
    let w = CGFloat(image.width), h = CGFloat(image.height)
    let scale = max(rect.width / w, rect.height / h)
    context.saveGState()
    context.interpolationQuality = .high
    context.clip(to: rect)
    context.draw(
        image,
        in: CGRect(
            x: rect.midX - 0.5 * w * scale, y: rect.midY - 0.5 * h * scale,
            width: w * scale, height: h * scale))
    context.restoreGState()
}

func save(_ context: CGContext, to file: URL) throws {
    guard let image = context.makeImage(),
        let destination = CGImageDestinationCreateWithURL(file as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw PreparationError.encoding(file) }
    CGImageDestinationAddImage(
        destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw PreparationError.encoding(file) }
}

let args = Array(CommandLine.arguments.dropFirst())
guard args.count > 1 else { throw PreparationError.badArguments }
if args[0] == "--inspect" {
    let files = args.dropFirst(2)
    let cols = 5, rows = (files.count + cols - 1) / cols
    let context = canvas(cols * 202, rows * 115)
    for (index, path) in files.enumerated() {
        try autoreleasepool {
            let image = try decode(URL(filePath: path), maxEdge: 480)
            place(
                image, context: context,
                rect: CGRect(
                    x: index % cols * 202, y: (rows - 1 - index / cols) * 115,
                    width: 200, height: 113))
        }
    }
    try save(context, to: URL(filePath: args[1]))
} else {
    guard args.count.isMultiple(of: 2) else { throw PreparationError.badArguments }
    for index in stride(from: 0, to: args.count, by: 2) {
        try autoreleasepool {
            let source = URL(filePath: args[index]), target = URL(filePath: args[index + 1])
            let input = try decode(source, maxEdge: 2560)
            guard input.width >= 960 && input.height >= 540 else { throw PreparationError.source(source) }
            let context = canvas(960, 540)
            place(input, context: context, rect: CGRect(x: 0, y: 0, width: 960, height: 540))
            try save(context, to: target)
        }
    }
}
