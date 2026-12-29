import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Argent

@Suite(.serialized, .enabled(if: Fixture.available))
struct FilmFileTests {
    @Test(arguments: [false, true])
    func exrHasOrderedScanlinesAndLinearValues(full: Bool) throws {
        let s = try Fixture.record(
            Fixture.field(color: [0.375, 0.25, 0.125], sky: [4, 1, 0.5]), width: 9, height: 7)
        try s.expose(samples: 3)
        s.printSettings = Exposure(ev: 3.1, channel: .roughness)
        let source = try s.linearRGB()
        let name = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".exr")
        defer { try? FileManager.default.removeItem(at: name) }
        try s.writeEXR(name, fullPrecision: full)
        let data = try Data(contentsOf: name)
        func read<T: FixedWidthInteger>(_ type: T.Type, _ index: Int) throws -> T {
            try #require(index >= 0 && index + MemoryLayout<T>.size <= data.count)
            return data.withUnsafeBytes { raw in
                T(littleEndian: raw.loadUnaligned(fromByteOffset: index, as: T.self))
            }
        }
        let magic = try read(UInt32.self, 0)
        let version = try read(UInt32.self, 4)
        #expect(magic == 20_000_630)
        #expect(version == 2)
        var i = 8
        var keys = Set<String>()
        while try read(UInt8.self, i) != 0 {
            let end = try #require(data[i...].firstIndex(of: 0))
            let key = String(decoding: data[i..<end], as: UTF8.self)
            keys.insert(key)
            let typeEnd = try #require(data[(end + 1)...].firstIndex(of: 0))
            let count = Int(try read(UInt32.self, typeEnd + 1))
            i = typeEnd + 5
            if key == "channels" {
                for c in 0..<3 {
                    let code = try read(UInt8.self, i + c * 18)
                    let kind = try read(UInt32.self, i + c * 18 + 2)
                    #expect(code == [UInt8(66), 71, 82][c])
                    #expect(kind == (full ? 2 : 1))
                }
            }
            i += count
        }
        #expect(
            keys.isSuperset(of: [
                "channels", "chromaticities", "dataWindow", "displayWindow", "compression", "lineOrder",
            ]))
        let width = s.size.width, height = s.size.height
        let bytes = (full ? 4 : 2)
        let line = width * 3 * bytes
        for y in 0..<height {
            let offset = Int(try read(UInt64.self, i + 1 + y * 8))
            let row = Int(try read(UInt32.self, offset))
            let stride = Int(try read(UInt32.self, offset + 4))
            #expect(row == y)
            #expect(stride == line)
            #expect(offset == i + 1 + height * 8 + (line + 8) * y)
            for k in 0..<3 {
                let location = offset + 8 + (k * width + 4) * bytes
                let expected = source[y * width + 4][2 - k]
                if full {
                    let v = Float(bitPattern: try read(UInt32.self, location))
                    #expect(v == expected)
                } else {
                    let v = Float16(bitPattern: try read(UInt16.self, location))
                    #expect(v == Float16(expected))
                }
            }
        }
        #expect(source[0].x > 1)
        #expect(data.count == i + 1 + height * (16 + line))
    }

    @Test func pngIsUprightAndOpaque() throws {
        var stage = Stage()
        stage.ambient = .one
        let red = stage.register(Substance(.plain, [0.8, 0.01, 0.01], specular: 0))
        let blue = stage.register(Substance(.plain, [0.01, 0.01, 0.7], specular: 0))
        stage.square(z: -3, material: blue)
        stage.triangle([-50, 0, 0], [50, 0, 0], [0, 100, 0], surface: red)
        let back = try Fixture.record(stage, Fixture.camera(gate: 28), width: 72, height: 61)
        back.printSettings = Exposure(iso: 0, halo: 0)
        try back.expose(samples: 4)
        let name = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: name) }
        try back.savePNG(name)
        let loader = try #require(CGImageSourceCreateWithURL(name as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(loader, 0, nil))
        #expect(image.width == 72)
        #expect(image.height == 61)
        #expect(image.colorSpace?.model == .rgb)
        let size = 72 * 61 * 4
        var bytes = [UInt8](repeating: 0, count: size)
        try bytes.withUnsafeMutableBytes { buffer in
            let ctx = try #require(
                CGContext(
                    data: buffer.baseAddress, width: 72, height: 61, bitsPerComponent: 8,
                    bytesPerRow: 72 * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 72, height: 61))
        }
        let upper = 4 * (36 + 72 * 7), lower = 4 * (36 + 72 * 54)
        #expect(Int(bytes[upper]) > Int(bytes[upper + 2]) + 120)
        #expect(Int(bytes[lower + 2]) > Int(bytes[lower]) + 120)
        #expect(stride(from: 3, to: size, by: 4).allSatisfy { bytes[$0] == 255 })
    }
}
