import Foundation
import Darwin

extension Data {
    fileprivate mutating func put<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
    fileprivate mutating func name(_ text: String) { append(contentsOf: text.utf8); append(0) }
    fileprivate mutating func attribute(_ key: String, _ type: String, _ value: Data) {
        name(key)
        name(type)
        put(UInt32(value.count))
        append(value)
    }
}

/// One optional, transactional scanline stream for uniform and tiled captures.
/// Each tile writes its own segment in the final B/G/R channel planes.
final class EXRStore {
    private let path: URL
    private let scratch: URL
    private let writer: FileHandle
    private let fullPrecision: Bool
    private let dataStart: Int
    private let size: RenderSize
    private var finished = false

    init(path: URL, size: RenderSize, fullPrecision: Bool) throws {
        guard path.isFileURL, !path.hasDirectoryPath else { throw ArgentError.invalid("EXR出力先") }
        self.path = path
        self.size = size
        self.fullPrecision = fullPrecision
        scratch = path.deletingLastPathComponent().appending(path: ".argent-" + UUID().uuidString + ".tmp")
        let w = size.width, h = size.height
        let bytes = w * 3 * (fullPrecision ? 4 : 2)
        var file = Data()
        file.put(UInt32(20_000_630))
        file.put(UInt32(2))
        var channels = Data()
        for name in ["B", "G", "R"] {
            channels.name(name)
            channels.put(UInt32(fullPrecision ? 2 : 1))
            channels.put(UInt32(0))
            channels.put(UInt32(1))
            channels.put(UInt32(1))
        }
        channels.append(0)
        file.attribute("channels", "chlist", channels)
        file.attribute("compression", "compression", Data([0]))
        var window = Data()
        for i in [0, 0, w - 1, h - 1] { window.put(UInt32(i)) }
        file.attribute("dataWindow", "box2i", window)
        file.attribute("displayWindow", "box2i", window)
        file.attribute("lineOrder", "lineOrder", Data([0]))
        var one = Data()
        one.put(Float(1).bitPattern)
        file.attribute("pixelAspectRatio", "float", one)
        file.attribute("screenWindowCenter", "v2f", Data(count: 8))
        file.attribute("screenWindowWidth", "float", one)
        var chromaticities = Data()
        for value: Float in [0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290] {
            chromaticities.put(value.bitPattern)
        }
        file.attribute("chromaticities", "chromaticities", chromaticities)
        file.append(0)
        let dataOffset = file.count + h * 8
        for y in 0..<h { file.put(UInt64(dataOffset + y * (bytes + 8))) }
        dataStart = dataOffset
        try file.write(to: scratch, options: .withoutOverwriting)
        do {
            writer = try FileHandle(forWritingTo: scratch)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
    }

    deinit {
        if !finished {
            try? writer.close()
            try? FileManager.default.removeItem(at: scratch)
        }
    }

    func write(pixels: [Color], stride: Int, source: SIMD2<Int>, destination: SIMD2<Int>, area: RenderSize) throws {
        let precision = fullPrecision ? 4 : 2
        let rowBytes = size.width * 3 * precision
        var line = Data(count: area.width * precision)
        for row in 0..<area.height {
            let y = destination.y + row
            let offset = dataStart + y * (rowBytes + 8)
            if destination.x == 0 {
                var header = Data()
                header.put(UInt32(y))
                header.put(UInt32(rowBytes))
                try writer.seek(toOffset: UInt64(offset))
                try writer.write(contentsOf: header)
            }
            let start = (source.y + row) * stride + source.x
            for k in 0..<3 {
                line.withUnsafeMutableBytes { raw in
                    if fullPrecision {
                        let output = raw.bindMemory(to: UInt32.self)
                        for i in 0..<area.width {
                            output[i] = pixels[start + i][2 - k].bitPattern.littleEndian
                        }
                    } else {
                        let output = raw.bindMemory(to: UInt16.self)
                        for i in 0..<area.width {
                            let value = pixels[start + i][2 - k]
                            output[i] = Float16(min(65504, max(-65504, value))).bitPattern.littleEndian
                        }
                    }
                }
                let channel = offset + 8 + (k * size.width + destination.x) * precision
                try writer.seek(toOffset: UInt64(channel))
                try writer.write(contentsOf: line)
            }
        }
    }

    func commit() throws {
        let bytes = size.width * 3 * (fullPrecision ? 4 : 2)
        let expected = UInt64(dataStart + size.height * (bytes + 8))
        let length = try writer.seekToEnd()
        guard length == expected else { throw ArgentError.resource("EXR scanlines") }
        try writer.close()
        guard rename(scratch.path, path.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        finished = true
    }
}

extension Sensor {
    /// Writes single-part, uncompressed OpenEXR with increasing scanlines.
    /// Values are scene-linear RGB in sRGB primaries, before display filtering.
    public func writeEXR(_ url: URL, fullPrecision: Bool = false) throws {
        let store = try EXRStore(path: url, size: size, fullPrecision: fullPrecision)
        try store.write(pixels: linearRGB(), stride: size.width, source: .zero, destination: .zero, area: size)
        try store.commit()
    }
}
