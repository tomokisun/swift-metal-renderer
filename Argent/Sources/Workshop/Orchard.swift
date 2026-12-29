import Argent
import Foundation
import simd

extension Workshop {
    public static func citrus(lite: Bool = false, light: Lighting = .window) -> Composition {
        let shop = Fabricator(lite: lite)
        shop.cuttingBoard()
        let large = Mandarin(radius: 35.7, aspect: 0.875, phase: 1.82, segments: 10, seed: 29031)
        let second = Mandarin(radius: 33.4, aspect: 0.84, phase: -1.41, segments: 11, seed: 8317)
        let half = Mandarin(radius: 34.7, aspect: 0.873, phase: 0.74, segments: 10, seed: 91837)
        shop.fruit(
            large, base: .top([-38, 0, -18]).spin(-4).tilted(16), cut: false,
            color: [0.889, 0.205, 0.0066], leaves: true)
        shop.fruit(
            second, base: .top([39, 0, -31]).spin(-33).tilted(23), cut: false,
            color: [0.922, 0.267, 0.011])
        shop.fruit(
            half, base: .top([11, 0, 46]).spin(37).tilted(6), cut: true,
            color: [0.834, 0.149, 0.0047])
        if light == .window {
            shop.stage.ambient = [0.029, 0.034, 0.041]
            shop.softbox(
                [-324, 265, -162], [0, 23, 8], 327, 363, [9.04, 8.35, 7.65], grid: [2, 2], feather: 0.042)
            shop.softbox([72, 155, 361], [0, 28, 15], 327, 230, [1.42, 1.54, 1.66], feather: 0.49)
            shop.softbox(
                [228, 112, -267], [8, 25, 9], 135, 191, [3.87, 4.31, 5.02], grid: [1, 2], feather: 0.23)
        } else {
            shop.illuminate(light)
        }
        return Composition(
            stage: shop.stage,
            camera: Camera(
                eye: [-79, 192, 305], aim: [-6, 29, 7], focalMM: 53, fStop: 10,
                focusMM: 321),
            exposure: Exposure(ev: 0.44, iso: 95, halo: 0.038, saturation: 0.96, development: .bayer))
    }
}
