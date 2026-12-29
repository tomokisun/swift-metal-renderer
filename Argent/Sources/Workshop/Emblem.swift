import Argent
import Foundation
import simd

extension Workshop {
    /// A die-cut aperture for the application icon. It uses the same geometry
    /// and optics as the viewer and is never used as an input to the renderer.
    public static func emblem(opening: Float = 0.48, light: Lighting = .studio) -> Composition {
        let b = Fabricator(lite: false)
        let rim = b.material(.turned, [0.085, 0.096, 0.113], 0.249, 0.93, a: 0.51, relief: 0.46)
        let carbon = b.material(.blackened, [0.014, 0.015, 0.019], 0.316, 0.23, relief: 0.28)
        let shadow = b.material(.plain, [0.002, 0.003, 0.006], 0.73, spec: 0.004)
        let line = b.material(.turned, [0.667, 0.59, 0.426], 0.22, 0.868, a: 0.43)
        let steel = b.material(.turned, [0.255, 0.272, 0.298], 0.266, 0.93, a: 0.52)
        let dark = b.material(.turned, [0.008, 0.006, 0.004], 0.46, 0.87, a: 0.26)
        b.plate(Frame([0, 0, -3]), 84, 84, 4, 12, 1.1, carbon)
        b.disc(Frame(), 29.2, 2.4, shadow, bevel: 1.13)
        b.ring(Frame([0, 0, 1.86]), 28.7, 22.05, 4.57, rim, bevel: 0.69, facets: 320)
        b.ring(Frame([0, 0, 6.28]), 28.13, 27.4, 0.42, steel, bevel: 0.136, facets: 330)
        b.ring(Frame([0, 0, 6.28]), 27.18, 25.51, 0.65, carbon, bevel: 0.19, facets: 330)
        b.ring(Frame([0, 0, 6.29]), 25.49, 25.18, 0.4, line, bevel: 0.071, facets: 300)
        b.ring(Frame([0, 0, 6.25]), 25.12, 22.62, 1.06, rim, bevel: 0.37, facets: 320)
        b.ring(Frame([0, 0, 6.28]), 22.67, 21.81, 0.99, dark, bevel: 0.22)
        b.ring(Frame([0, 0, 4.34]), 22.13, 21.52, 1.54, shadow, bevel: 0.11)
        b.ticks(
            Frame([0, 0, 6.96]), radius: 26.13, count: 56, length: 1.06, width: 0.245, material: steel, major: 7,
            phase: 2)
        let inside = b.glass([0.41, 0.531, 0.79], ior: 1.58, coating: 113)
        b.lensElement(
            Frame([0, 0, 2.47]), aperture: 10.24, front: 75, back: -88, thickness: 1.97, material: inside)
        let palette: [V] = [
            [0.824, 0.406, 0.102], [0.911, 0.551, 0.176], [0.894, 0.628, 0.274],
            [0.928, 0.747, 0.396], [0.939, 0.744, 0.47], [0.908, 0.678, 0.327],
            [0.832, 0.477, 0.149], [0.765, 0.316, 0.073],
        ]
        let hole = 5.02 + opening * 7.74
        for i in 0..<8 {
            let blade = b.material(.turned, palette[i], 0.338, 0.63, a: 0.45, relief: 0.37, scale: 0.78)
            let f = Frame([0, 0, 4.89]).spin(Float(i) * 45 + 23)
            func point(_ u: Float, _ v: Float) -> V {
                let a = 0.7853982 * v
                let inside = hole * ((1 - v) * polar(0) + v * polar(0.7853982))
                let outside = 22.43 * polar(a + 1.173)
                let xy = (1 - u) * inside + u * outside + polar(2.26 + a) * 0.76 * sin(π * u)
                return V(xy, 0.95 * v + 0.07 * sin(π * u) + 0.19 * u)
            }
            b.grid(f, 40, 28, blade, size: [19, 12]) { u, v in point(u, 0.098 + 0.902 * v) }
            b.grid(f, 40, 5, shadow, size: [19, 1]) { u, v in point(u, 0.098 * v) }
            b.grid(f, 40, 3, dark, size: [19, 1], reverse: true) { u, v in
                let edge = point(u, 1)
                return edge - V(0, 0, 1 - v) * 0.968
            }
            b.grid(f, 18, 3, dark, size: [7, 0.69]) { u, v in
                point(0, u) - V(0, 0, 1 - v) * 0.52
            }
        }
        if light == .studio {
            b.stage.ambient = [0.059, 0.066, 0.078]
            b.softbox([-170, 240, 165], .zero, 174, 232, [8.73, 8.3, 8.18], roll: 7, feather: 0.3)
            b.softbox([127, -73, 80], [0, 0, 5], 161, 92, [2.77, 3.56, 4.98], feather: 0.48)
            b.softbox([0, 77, 202], [0, 0, 4], 54, 64, [1.98, 1.81, 1.61], feather: 0.12)
            b.softbox(
                [-24, 15, 210], [0, 0, 4], 21, 27, [2.63, 4.22, 7.59], grid: [2, 2], roll: -8, feather: 0.36)
        } else {
            b.illuminate(light)
        }
        var pose = Camera(eye: [0, 0, 390], aim: [0, 0, 4], focalMM: 140, fStop: 0)
        pose.distortion = 0
        pose.aberration = 0
        return Composition(stage: b.stage, camera: pose, exposure: Exposure(ev: 0.76, iso: 0, halo: 0.038))
    }
}
