import Argent
import Foundation
import simd

extension Workshop {
    /// The urban background consists of room volumes, lit windows and lamps at
    /// physical distances. Their defocus comes entirely from the taking lens.
    public static func night(lite: Bool = false, light: Lighting = .dusk, opening: Float = 0.48) -> Composition {
        let b = Fabricator(lite: lite)
        let kit = Kit(b)
        let wood = b.material(.walnut, [0.123, 0.063, 0.037], 0.378, wear: 0.74, relief: 1.06, scale: 0.96)
        b.plate(.top([3, -17, 167]).spin(-4), 1740, 781, 34, 22, 4.6, wood, steps: 5)
        b.cameraBody(Frame([0, 0, 0]).yawed(-11), kit, opening: opening)
        b.windows()
        if light == .dusk {
            b.stage.ambient = [0.016, 0.019, 0.031]
            b.softbox(
                [-185, 265, 172], [0, 35, 18], 202, 178, [4.62, 3.6, 2.87], grid: [2, 1], roll: 7, feather: 0.35)
            b.softbox([281, 182, -136], [0, 31, 0], 175, 381, [1.76, 2.67, 4.46], feather: 0.39)
            b.softbox([-262, 70, -111], [5, 36, 0], 124, 215, [5.15, 2.52, 0.75], feather: 0.26)
            b.softbox(
                [108, 76, 441], [4, 23, 68], 93, 196, [0.84, 0.96, 1.32], grid: [1, 3], roll: -11, feather: 0.32)
            b.softbox(
                [-202, 81, 403], [4, 37, 45], 153, 78, [3.58, 3.81, 4.48], grid: [2, 1], roll: -6, feather: 0.156)
        } else {
            b.illuminate(light)
        }
        var lens = Camera(eye: [135, 81, 398], aim: [0, 46, 17], focalMM: 62, fStop: 4.5, focusMM: 370)
        lens.objective = .standard
        lens.rollDegrees = -1.5
        return Composition(
            stage: b.stage, camera: lens,
            exposure: Exposure(
                ev: 1.16, iso: 260, halo: 0.061, naturalFalloff: 0.78, temperature: 0.02, saturation: 0.95,
                development: .bayer))
    }
}

extension Fabricator {
    fileprivate func windows() {
        let night = Frame().yawed(14)
        let steel = material(.blackened, [0.042, 0.048, 0.052], 0.438, 0.67, wear: 0.68)
        var rng = Dice(165404)
        let wall = material(.terrazzo, [0.059, 0.062, 0.071], 0.75)
        let blue = material(.emitter, [0.013, 0.026, 0.071])
        plane(night.lift(-12810), 29800, 12900, blue)
        let flat = material(.emitter, [0.004, 0.008, 0.013])
        let cores: [V] = [
            [1.47, 0.63, 0.19], [0.261, 0.491, 0.66], [2.44, 1.53, 0.44],
            [0.653, 0.779, 0.96], [0.347, 0.198, 0.067], [1.77, 0.393, 0.064],
        ]
        var x: Float = -4170
        while x < 3800 {
            let w = rng.value(413, 1074)
            let depth = rng.value(6200, 9310)
            let ax = night.at(x + w * 0.5, rng.value(-182, 139), -depth)
            let floors = Int(rng.value(3, 8))
            let cols = Int(rng.value(2, 6))
            let floorHeight = rng.value(223, 367)
            let unit = w / Float(cols)
            plate(ax, w, Float(floors) * 2 * floorHeight, 144, 12, 1, wall, steps: 2)
            for i in 0..<cols {
                for j in -4...floors {
                    let window = ax.at((Float(i) + 0.5) * unit - w / 2, Float(j) * floorHeight, 73)
                    let value = cores[Int(rng.value(0, Float(cores.count)))]
                    let intensity = rng.value(0.074, 0.84)
                    let surface = rng.value() < 0.36 ? material(.emitter, intensity * value) : flat
                    let span = unit * rng.value(0.43, 0.81)
                    let height = floorHeight * rng.value(0.25, 0.66)
                    plane(window, span, height, surface)
                    if !lite {
                        plane(window.lift(1.06), 5.4, height, wall)
                        plane(window.at(0, height * 0.23, 2.3), span, 7, wall)
                    }
                }
            }
            x += w + rng.value(22, 138)
        }

        // Two strings of small incandescent globes, with sag between supports.
        let tungsten = material(.emitter, [9.85, 4.51, 1.22])
        let amber = material(.emitter, [5.53, 1.72, 0.37])
        let clear = material(.emitter, [2.54, 4.15, 7.18])
        let fastener = material(.turned, [0.084, 0.052, 0.024], 0.37, 0.82)
        for j in 0..<2 {
            let bar = night.lift(j == 0 ? -1520 : -2870)
            var last: V?
            for k in -12...12 {
                let t = Float(k)
                let x = (j == 0 ? 82 : 132) * t + Float(j) * 32
                let y = (j == 0 ? 113 : 9) + 0.54 * t * t - (j == 0 ? 7.67 : -8.47) * t
                let p = bar.at(x, y, rng.value(-15, 7))
                if let last { rod(from: last, to: p.o, radius: 1.43, material: steel, facets: 6) }
                last = p.o
                let socket = p.at(0, -rng.value(16, 31))
                rod(from: p.o, to: socket.o, radius: 1.52, material: steel, facets: 7)
                let power: ID = j == 1 && k.isMultiple(of: 3) ? clear : (k.isMultiple(of: 4) ? amber : tungsten)
                let radius = rng.value(5.42, 9.19)
                ball(socket.at(0, -radius - 3), radius, power, facets: lite ? 10 : 18)
                plate(socket, 7.8, 7, 7, 1.5, 0.54, fastener, steps: 2)
            }
        }
        let bar = night.lift(-464)
        plate(bar.at(-167, 84), 23, 788, 48, 2.8, 0.57, steel, steps: 5)
        plate(bar.at(185, 84), 19, 788, 48, 2.8, 0.57, steel, steps: 5)
        plate(bar.at(0, -41), 1806, 68, 51, 1.5, 0.72, steel, steps: 5)
    }
}
