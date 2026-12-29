import Argent
import Foundation
import simd

/// Observe a uniform field to detect lost coverage and measure the angle-dependent
/// throughput. No external chart, reference photograph or display curve is involved.
func checkField(_ folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var scene = Stage()
    scene.ambient = .one
    let hidden = scene.register(Substance(.plain, .zero))
    scene.triangle([710, 0, 0], [712, 0, 0], [710, 3, 0], surface: hidden)
    let camera = try Engine().prepare(scene)
    let w = 192, h = 128
    var lines = ["objective,focalMM,fStop,focus,centerG,cornerG,coverage,falloffStops"]
    for (name, lens) in [("standard", Objective.standard), ("macro", Objective.macro), ("wide", Objective.wide)] {
        for mm: Float in [24, 35, 50, 85, 135] {
            for aperture: Float in [max(2.8, ceil(lens.minimumFStop * 10) / 10), 5.6, 11] {
                try autoreleasepool {
                    var pose = Camera(eye: [0, 0, mm * 8], aim: .zero, focalMM: mm, fStop: aperture)
                    pose.objective = lens
                    let back = try camera.camera(pose, size: RenderSize(w, h), maxBounces: 1)
                    try back.expose(samples: 96)
                    let values = try back.linearRGB()
                    var middle = [Float](), corner = [Float]()
                    for y in 0..<h {
                        for x in 0..<w {
                            let p = values[x + y * w].y
                            if abs(x - w / 2) < 5 && abs(y - h / 2) < 5 { middle.append(p) }
                            if min(x, w - 1 - x) < 6 && min(y, h - 1 - y) < 6 { corner.append(p) }
                        }
                    }
                    let center = middle.reduce(0, +) / Float(middle.count)
                    let edge = corner.reduce(0, +) / Float(corner.count)
                    let count = values.filter { $0.y > 0.00001 }.count
                    let coverage = Double(count) / Double(w * h)
                    let falloff = edge > 0 ? String(format: "%.4f", log2(center / edge)) : ""
                    let row = "\(name),\(mm),\(aperture),\(pose.focus),\(center),\(edge),\(coverage),\(falloff)"
                    print(row)
                    lines.append(row)
                }
            }
        }
    }
    try (lines.joined(separator: "\n") + "\n").write(
        to: folder.appending(path: "Optics.csv"), atomically: true, encoding: .utf8)
}
