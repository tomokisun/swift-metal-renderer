import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

// Colorimetric print of Argent's own 76 channels. Never reads the reference
// archive. The EXR files contain wavelengths packed in groups of three.
typealias Triple = SIMD3<Double>

enum BenchError: Error { case arguments, input, writer }

func spectrum(_ folder: URL, _ colors: URL) throws -> [Triple] {
    let table = try String(contentsOf: colors, encoding: .utf8)
    var bars = [Int: Triple]()
    for line in table.split(whereSeparator: \.isNewline) {
        let f = line.split(separator: ",")
        guard f.count == 4, let nm = Int(f[0]), let x = Double(f[1]), let y = Double(f[2]),
            let z = Double(f[3]), x.isFinite, y.isFinite, z.isFinite
        else { throw BenchError.input }
        bars[nm] = Triple(x, y, z)
    }
    let file = folder.appending(path: "Exposure.csv")
    let lines = try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline)
    guard lines.count == 77 else { throw BenchError.input }
    var white = Triple.zero, integrals = [Triple]()
    for (index, row) in lines.dropFirst().enumerated() {
        let fields = row.split(separator: ",")
        guard fields.count == 5, let w = Int(fields[0]), w == 400 + 4 * index, let xy = bars[w],
            let power = Double(fields[4]), power > 0, power.isFinite
        else { throw BenchError.input }
        let weight = (w == 400 || w == 700 ? 2.0 : 4.0) * xy
        white += weight * power
        integrals.append(weight)
    }
    let cone = simd_double3x3(rows: [
        [0.8951, 0.2664, -0.1614], [-0.7502, 1.7135, 0.0367], [0.0389, -0.0685, 1.0296],
    ])
    let d65 = Triple(0.95047, 1, 1.08883)
    let toDisplay = simd_double3x3(rows: [
        [3.2404542, -1.5371385, -0.4985314], [-0.969266, 1.8760108, 0.041556], [0.0556434, -0.2040259, 1.0572252],
    ])
    guard white.min() > 0, (cone * white).min() > 0 else { throw BenchError.input }
    let conversion = toDisplay * cone.inverse * simd_double3x3(diagonal: (cone * d65) / (cone * white)) * cone
    return integrals.map { conversion * $0 }
}

func accumulate(_ folder: URL, _ weights: [Triple]) throws -> [Triple] {
    let pixels = 512 * 512
    var sum = [Triple](repeating: .zero, count: pixels)
    for i in stride(from: 0, to: weights.count, by: 3) {
        let file = folder.appending(path: "bands-\(400+4*i).exr")
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(filePath: "/usr/bin/env")
        task.arguments = [
            "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", file.path, "-frames:v", "1",
            "-pix_fmt", "gbrpf32le", "-f", "rawvideo", "-",
        ]
        task.standardOutput = pipe
        try task.run()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        task.waitUntilExit()
        guard task.terminationStatus == 0, data.count == pixels * 12 else { throw BenchError.input }
        try data.withUnsafeBytes { bytes in
            for j in 0..<min(3, weights.count - i) {
                let plane = [2, 0, 1][j] * pixels
                for p in 0..<pixels {
                    let signal = bytes.loadUnaligned(fromByteOffset: (plane + p) * 4, as: Float.self)
                    guard signal.isFinite, signal >= 0 else { throw BenchError.input }
                    sum[p] += Double(signal) * weights[i + j]
                }
            }
        }
    }
    return sum
}

func write(_ linear: [Triple], to url: URL) throws {
    var rgba = Data(capacity: 4 * linear.count)
    for rgb in linear {
        for i in 0..<3 {
            let v = max(0, min(1, 16 * rgb[i]))
            let code = v < 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
            rgba.append(UInt8(clamping: Int((code * 255).rounded())))
        }
        rgba.append(255)
    }
    guard let provider = CGDataProvider(data: rgba as CFData),
        let srgb = CGColorSpace(name: CGColorSpace.sRGB),
        let frame = CGImage(
            width: 512, height: 512, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 512 * 4,
            space: srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
        let sink = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw BenchError.writer }
    CGImageDestinationAddImage(sink, frame, nil)
    guard CGImageDestinationFinalize(sink) else { throw BenchError.writer }
}

func run() throws {
    let a = CommandLine.arguments
    guard a.count == 4 else { throw BenchError.arguments }
    let folder = URL(filePath: a[1], directoryHint: .isDirectory)
    let weights = try spectrum(folder, URL(filePath: a[2]))
    try write(accumulate(folder, weights), to: URL(filePath: a[3]))
}

do { try run() } catch {
    FileHandle.standardError.write(Data("box_color BANDS_DIRECTORY CIE_TABLE.csv OUTPUT.png\n\(error)\n".utf8))
    exit(1)
}
