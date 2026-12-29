import Argent
import Foundation
import simd

public enum Lighting: String, CaseIterable, Sendable {
    case window, warm, cool, studio, dusk
}

extension Fabricator {
    func illuminate(_ style: Lighting) {
        switch style {
        case .window:
            stage.ambient = [0.048, 0.054, 0.068]
            softbox([-322, 323, 120], [5, 28, 0], 364, 326, [7.65, 7.27, 6.83], grid: [2, 2], feather: 0.08)
            softbox(
                [-143, 114, 367], [0, 34, 40], 238, 120, [3.3, 3.74, 4.33], grid: [3, 2], roll: -4, feather: 0.12)
            softbox([210, 195, -243], [5, 65, 30], 151, 263, [3.5, 3.98, 4.34], feather: 0.36)
            softbox([196, 131, 136], [15, 31, 5], 94, 203, [0.61, 0.54, 0.46], feather: 0.24)
        case .warm:
            stage.ambient = [0.031, 0.03, 0.036]
            softbox([-403, 236, -127], [10, 31, 1], 213, 253, [22.4, 14.2, 7.06], grid: [3, 1], feather: 0.008)
            softbox([-198, 122, 404], [0, 30, 29], 188, 174, [1.79, 2.3, 3.13], grid: [3, 2])
            softbox([212, 324, 108], [0, 40, 0], 221, 195, [1.12, 1.29, 1.67], feather: 0.29)
            softbox([231, 90, -160], [29, 40, 8], 50, 96, [2.9, 1.85, 0.886], feather: 0.43)
        case .cool:
            stage.ambient = [0.04, 0.049, 0.067]
            softbox([284, 328, 115], [0, 40, 0], 226, 360, [5.7, 7.88, 10.6], grid: [1, 2], feather: 0.17)
            softbox([-190, 95, 333], [0, 40, 26], 92, 173, [2.34, 3.6, 4.21], grid: [1, 3], roll: 12)
            softbox([-228, 154, -195], [0, 0, 0], 262, 116, [4.34, 4.72, 5.43], feather: 0.52)
        case .studio:
            studio()
            softbox([-195, 106, 344], [0, 36, 60], 192, 74, [2.6, 2.86, 3.95], roll: 17, feather: 0.22)
        case .dusk:
            stage.ambient = [0.009, 0.011, 0.014]
            softbox([203, 302, -120], [12, 42, 32], 155, 325, [9.78, 5.78, 2.32], feather: 0.19)
            softbox([-140, 134, 387], [0, 30, 33], 163, 177, [1.26, 1.93, 2.93], grid: [2, 3], feather: 0.09)
            softbox([-275, 89, -115], [-45, 47, 5], 95, 216, [1.2, 2.07, 3.73], feather: 0.62)
        }
    }
}

extension Fabricator {
    func breakfastLight(sunny: Bool) {
        stage.ambient = [0.054, 0.063, 0.085]
        // The diffuse skylight clears the direct beam. An emitting rectangle
        // in front of the sun would act as an opaque flag.
        let skylight: V = sunny ? [-619, 317, -622] : [-541, 512, -491]
        softbox(skylight, [0, 17, 0], 476, 415, [6.55, 7.26, 8.46], grid: [3, 2], feather: 0.032)
        softbox([-451, 197, 281], [19, 48, 0], 311, 414, [2.72, 2.45, 2.16], feather: 0.34)
        softbox([410, 313, 161], [0, 26, 32], 326, 376, [1.22, 1.15, 1.06], feather: 0.46)
        // The long, high transom catches the glaze and the wetted meniscus.
        softbox(
            [107, 533, -508], [2, 63, 0], 324, 128, [1.16, 1.29, 1.49], grid: [4, 1], roll: 1.6, feather: 0.031)
        if sunny {
            softbox([-1740, 1550, -1080], [0, 0, 0], 77, 82, [5630, 4125, 2460], roll: 40)
            let oak = stage.register(
                Substance(.walnut, [0.18, 0.071, 0.021], roughness: 0.56, visibleToCamera: false))
            for i in -1...1 {
                plate(Frame([-629 + Float(i) * 151, 390, -365]), 18, 780, 24, 1.28, 0.68, oak)
            }
            plate(Frame([-643, 607, -365]), 542, 19, 22, 1.34, 0.61, oak)
        }
    }
}
