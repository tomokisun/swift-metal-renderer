import Argent
import Foundation
import simd

extension Fabricator {
    func cuttingBoard() {
        let slate = material(.slate, [0.043, 0.049, 0.056], 0.66, relief: 1.22, scale: 1.16)
        plane(.top([0, -16.07, 0]).spin(-17), 3800, 3800, slate)
        let wood = material(.board, [0.356, 0.226, 0.129], 0.523, wear: 0.81, relief: 1.05, scale: 1)
        let end = Frame.top([11, -8, 7]).spin(-11)
        plate(end, 314, 256, 16, 13.4, 3.16, wood, steps: 28)
        napkin(at: Frame([-108, -16.1, -66]).yawed(-28))
        paringKnife()
        // Surface tension keeps some beads round and leaves others in clumps.
        let clear = glass([0.998, 0.967, 0.911], ior: 1.346)
        var rng = Dice(74713)
        for i in 0..<(lite ? 33 : 138) {
            let pos: UV = (i % 3 == 0 ? [59, 24] : (i % 3 == 1 ? [-44, 39] : [6, 6]))
            let p = pos + polar(rng.value(0, 2 * π)) * rng.value(0.27, 19)
            guard distance(p, UV(11, 46)) > 32 else { continue }
            let w = rng.value()
            let size = 0.067 + 1.28 * pow(w, 4.96)
            droplet(.top([p.x, 0.008, p.y]), clear, radius: size, high: rng.value(0.21, 0.68))
        }
    }

    private func paringKnife() {
        let steel = material(
            .turned, [0.585, 0.604, 0.602], 0.198, 0.98, a: 0.635, wear: 0.87, relief: 0.9, scale: 1.27)
        let polished = material(.turned, [0.612, 0.64, 0.67], 0.126, 0.968, a: -0.21, wear: 0.29, relief: 0.43)
        let handle = material(.walnut, [0.071, 0.031, 0.019], 0.377, wear: 0.53, relief: 0.63, scale: 1.61)
        let yellow = material(.turned, [0.664, 0.458, 0.181], 0.223, 0.953, wear: 0.43)
        let base = Frame.top([-93, 0.265, 50]).spin(-26)
        func blade(_ u: Float, _ v: Float, _ side: Float) -> V {
            let d = 103 * u
            let root = 1 - exp(-9 * u)
            let heel = 1 + 0.068 * sin(3.6 * u)
            let spine = 9.06 * root - 0.48 * pow(u, 4)
            let belly = -11.61 * heel * (1 - exp(-6.42 * u))
            let lateral = belly + v * (spine - belly)
            let h = 0.81 * sqrt(max(0, u))
            let grind = 0.088 + 0.902 * min(1, v * 7.5)
            let z = d * 0.063 + side * h * grind
            return [d, lateral, z]
        }
        for sign: Float in [-1, 1] {
            grid(base, 116, 10, steel, size: [103, 18.1], reverse: sign < 0) { u, v in
                blade(u, 0.134 + 0.866 * v, sign)
            }
            grid(base, 116, 4, polished, size: [103, 2.9], reverse: sign < 0) { u, v in blade(u, 0.134 * v, sign) }
        }
        for v: Float in [0, 1] {
            grid(base, 116, 2, polished, size: [103, 1.6], reverse: v > 0) { u, w in blade(u, v, 2 * w - 1) }
        }
        grid(base, 19, 2, steel, size: [21, 1.6]) { v, w in blade(1, v, 2 * w - 1) }
        let grip = base.at(151, 0, 6.42)
        plate(grip, 99, 19.36, 1.85, 8.32, 0.68, polished)
        for sign: Float in [-1, 1] {
            plate(grip.lift(sign * 3.61), 98.6, 19.21, 5.97, 8.32, 2.17, handle)
        }
        plate(grip.at(-47.8), 5.53, 19.81, 12.92, 1.45, 1.64, steel)
        for x: Float in [-31, 1, 31] {
            let pin = grip.at(x, 0, 6.53)
            disc(pin, 2.16, 0.174, yellow, bevel: 0.067)
            disc(pin.lift(0.152), 1.52, 0.078, steel, bevel: 0.031)
        }
        let water = glass([0.997, 0.967, 0.938], ior: 1.346)
        var seed = Dice(4096)
        let slope = atan(Float(0.067)) * 180 / π
        for _ in 0..<(lite ? 11 : 35) {
            let p = blade(seed.value(0.14, 0.78), seed.value(0.24, 0.79), 1)
            let film = base.at(p.x, p.y, p.z + 0.012).yawed(-slope)
            droplet(film, water, radius: seed.value(0.096, 0.51), high: seed.value(0.26, 0.63))
        }
    }
}
