import Argent
import Foundation
import simd

extension Workshop {
    /// A continuous sweep of uncoated paper in a broad, side-lit studio.
    public static func catalogue(lite: Bool = false, light: Lighting = .window, opening: Float = 0.48)
        -> Composition
    {
        let b = Fabricator(lite: lite)
        let kit = Kit(b)
        b.cameraBody(Frame(), kit, opening: opening)
        let paper = b.material(
            .paper, [0.652, 0.655, 0.646], 0.722, wear: 0.079, relief: 0.42, scale: 0.69, spec: 0.024)
        let foot: Float = 310, radius: Float = 122
        let arc = Float.pi * radius / 2
        b.grid(.top(.zero), 24, lite ? 76 : 156, paper, size: [2450, 1730]) { u, v in
            let s = 1730 * v - 972
            let a = max(0, min(arc, s - foot)) / radius
            let y = min(s, foot) + sin(a) * radius
            let rise = max(0, s - foot - arc) + radius * (1 - cos(a))
            let x = (u - 0.5) * 2450
            let ripple = 0.19 * sin(0.077 * x) + 0.42 * cos(0.024 * x)
            return [x, y, rise + min(1, rise / 75) * ripple]
        }
        if light == .window {
            // Two diffusion frames, a weak white bounce card, and a very
            // narrow kicker. Their shapes also identify the glass curvature.
            b.stage.ambient = [0.164, 0.171, 0.186]
            b.softbox([-469, 478, 290], [0, 31, 0], 645, 586, [4.96, 5.13, 5.28], roll: 7, feather: 0.22)
            b.softbox([370, 205, 352], [0, 24, 9], 212, 395, [1.55, 1.53, 1.43], roll: -7, feather: 0.3)
            b.softbox([139, 476, -160], [3, 50, 40], 447, 294, [2.87, 2.78, 2.69], roll: 2.3, feather: 0.41)
            b.softbox([-43, 125, 583], [0, 32, 5], 106, 222, [0.953, 0.955, 0.975], roll: 2, feather: 0.11)
            let black = b.stage.register(
                Substance(.plain, [0.012, 0.016, 0.018], roughness: 0.83, specular: 0, visibleToCamera: false))
            b.plate(Frame([332, 144, -78]).yawed(-79), 155, 304, 7, 3.1, 1.8, black)
        } else {
            b.illuminate(light)
        }
        return Composition(
            stage: b.stage,
            camera: Camera(
                eye: [-86, 127, 318], aim: [0, 40, 15], focalMM: 56,
                fStop: 14, focusMM: 300),
            exposure: Exposure(ev: 0.22, iso: 120, halo: 0.022, saturation: 0.896, development: .bayer))
    }
}
