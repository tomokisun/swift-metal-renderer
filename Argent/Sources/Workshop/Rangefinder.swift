import Argent
import Foundation
import simd

extension Fabricator {
    func cameraBody(_ f: Frame, _ k: Kit, opening: Float) {
        let up = f.local(.top([0, 0, 0]))
        func slice(_ low: Float, _ high: Float, _ width: Float, _ depth: Float, _ r: Float, _ bevel: Float, _ m: ID)
        {
            plate(up.lift((low + high) * 0.5), width, depth, high - low, r, bevel, m)
        }
        slice(0.04, 5.25, 129.28, 35.72, 12.5, 0.65, k.alloy)
        slice(5.16, 5.78, 128.96, 35.20, 12.28, 0.13, k.seam)
        slice(5.68, 7.06, 129.32, 35.57, 12.44, 0.23, k.bright)
        slice(6.94, 55.7, 128.84, 35.33, 12.32, 0.52, k.ebonite)
        slice(7.23, 55.32, 129.61, 36.34, 12.75, 0.33, k.body)
        slice(55.45, 56.65, 129.42, 35.75, 12.4, 0.23, k.silver)
        slice(56.45, 57.19, 128.88, 35.26, 12.3, 0.14, k.seam)
        slice(57.11, 76.46, 129.51, 35.94, 12.63, 0.76, k.alloy)
        slice(75.92, 76.62, 128.22, 34.9, 12.15, 0.34, k.silver)
        // Mechanical shutter and lens mount.
        let mount = f.at(4, 34.24, 18.02)
        plate(mount.lift(0.63), 61.84, 51.2, 1.56, 5.12, 0.31, k.enamel)
        plate(mount.lift(1.56), 60.92, 49.34, 0.62, 4.52, 0.17, k.ebonite)
        for x: Float in [-27, 27] {
            for y: Float in [-21.86, 21.86] {
                fastener(
                    mount.at(x, y, 1.83), r: 1.07, head: k.steel, slot: k.bore, angle: x + 2.3 * y, philips: true)
            }
        }
        objective(mount.lift(1.81), k, opening: opening)

        // Rangefinder patch, bright-frame illuminator and optical finder.
        let deck = f.at(0, 66.77, 17.975)
        let patch = deck.at(-5.6, 0.24)
        plate(patch.lift(0.24), 13.2, 10.87, 0.63, 1.32, 0.25, k.bright)
        plate(patch.lift(0.64), 12.43, 10.19, 0.61, 1.04, 0.19, k.optic)
        plate(patch.lift(0.977), 10.21, 8.19, 0.11, 0.71, 0.048, k.graphite)
        disc(patch.lift(1.012), 3.57, 0.24, k.bore, bevel: 0.06)
        lensElement(patch.lift(1.28), aperture: 3.39, front: 41, back: -53, thickness: 0.62, material: k.prism)
        plate(patch.lift(2.22), 10.87, 8.62, 0.55, 0.68, 0.11, k.blueGlass)
        let illuminator = deck.at(12.7, 0.2)
        plate(illuminator.lift(0.33), 18.9, 11.4, 0.78, 1.01, 0.29, k.steel)
        plate(illuminator.lift(0.78), 17.94, 10.51, 0.48, 0.65, 0.18, k.black)
        plate(illuminator.lift(1.055), 16.8, 9.45, 0.13, 0.52, 0.045, k.ivory)
        for i in 0..<40 {
            let x = Float(i) * 0.409 - 7.97
            plate(
                illuminator.at(x, 0, 1.21), 0.32, 9.01, 0.22, 0.1, 0.096, i.isMultiple(of: 3) ? k.satin : k.silver,
                steps: 2)
        }
        plate(illuminator.lift(1.66), 17.16, 9.72, 0.54, 0.56, 0.13, k.prism)
        let vf = deck.at(37.3, 0.02)
        plate(vf.lift(0.38), 25.77, 15.65, 0.86, 2.3, 0.34, k.chrome)
        plate(vf.lift(1.09), 24.72, 14.81, 1.18, 1.96, 0.28, k.enamel)
        plate(vf.lift(1.68), 23.64, 13.82, 0.32, 1.53, 0.14, k.graphite)
        plate(vf.lift(1.89), 22.95, 13.25, 0.24, 1.46, 0.09, k.seam)
        let coating = material(.turned, [0.019, 0.052, 0.047], 0.21, 0.68, wear: 0.13)
        plate(vf.at(2.46, 0.1, 2.15), 16.21, 10.17, 0.29, 2.68, 0.048, coating)
        disc(vf.at(3.23, 0.7, 2.37), 4.82, 0.16, k.bore, bevel: 0.05)
        lensElement(
            vf.at(3.23, 0.7, 2.57), aperture: 4.57, front: 31, back: -42, thickness: 0.71, material: k.lensGreen)
        let screen = glass([0.122, 0.242, 0.271], ior: 1.67, coating: 221)
        plate(vf.lift(3.76), 22.12, 12.59, 0.76, 1.16, 0.17, screen)
        // Retaining rails surround the glass.
        for y: Float in [-6.45, 6.45] {
            plate(vf.at(0, y, 2.91), 22.95, 0.69, 2.35, 0.24, 0.09, k.black)
        }
        for x: Float in [-11.26, 11.26] {
            plate(vf.at(x, 0, 2.91), 0.79, 12.46, 2.35, 0.31, 0.09, k.black)
        }
        type(
            "ARGENT", deck.at(-33.7, 1.94, 0.044), size: 5.68, k.charcoal, weight: 0.132, tracking: 0.31,
            width: 0.975)
        type(
            "A - 35", deck.at(-33.7, -4.43, 0.044), size: 2.35, k.charcoal, weight: 0.126, tracking: 0.27,
            width: 0.93)
        for side: Float in [-1, 1] {
            lines(
                deck.at(-33.7, -4.42, 0.044), [[[side * 7.85, 0], [side * 14.6, 0]]], thickness: 0.22, k.charcoal)
        }

        let lock = f.at(39.66, 37.6, 18.05)
        disc(lock, 5.62, 1.33, k.graphite, bevel: 0.23)
        disc(lock.lift(1.26), 4.98, 1.41, k.chrome, bevel: 0.31)
        disc(lock.lift(2.59), 4.03, 0.87, k.black, bevel: 0.16)
        ring(lock.lift(3.4), 3.49, 2.85, 0.19, k.steel, bevel: 0.07)
        stud(lock.lift(3.43), radius: 2.87, k.red)

        let timer = f.at(-34.3, 39.9, 18.04)
        disc(timer, 5.28, 1.32, k.steel)
        disc(timer.lift(1.29), 4.82, 1.55, k.ebonite)
        let lever = timer.spin(-29)
        plate(lever.at(0, -7.62, 3.32), 5.86, 21.72, 2.42, 2.84, 0.48, k.silver)
        plate(lever.at(0, -10.25, 4.61), 3.85, 14.56, 0.44, 1.85, 0.21, k.black)
        for i in 0..<6 {
            let y = Float(i) * 0.92 - 15.63
            plate(lever.at(0, y, 4.89), 3.23, 0.33, 0.21, 0.15, 0.062, k.bright)
        }
        fastener(timer.lift(4.5), r: 2.12, head: k.bright, slot: k.charcoal, angle: 19)
        let meter = f.at(-48.1, 50.14, 18.04)
        disc(meter, 3.19, 0.94, k.bright)
        disc(meter.lift(0.89), 2.69, 0.6, k.black)
        stud(meter.lift(1.48), radius: 2.29, k.lensGreen)

        // Strap studs and the split steel rings on either end of the case.
        for sign: Float in [-1, 1] {
            let seat = f.local(sign > 0 ? .right([64.39, 51.0, 0]) : .left([-64.39, 51.0, 0]))
            disc(seat, 4.72, 0.93, k.steel)
            disc(seat.lift(0.76), 3.95, 1.14, k.chrome)
            let lug = seat.lift(4.61).yawed(90)
            ring(lug.lift(-1.29), 4.04, 1.73, 2.58, k.chrome, bevel: 0.42)
            let pull = normalize(V(0.63 * sign, -0.78, 0))
            let width = V(0, 0, 1)
            let ring = Frame([69.0 * sign, 51, 0] + 6.42 * pull, x: pull, y: width, z: cross(pull, width))
            torus(f.local(ring), 6.42, 0.84, k.steel, facets: 76)
            fastener(seat.at(0, 13.15, -0.21), r: 1.16, head: k.bright, slot: k.bore, angle: 51)
        }
        topControls(up.lift(76.61), k)
        backAndBase(f, k)
    }

    func backAndBase(_ f: Frame, _ k: Kit) {
        let back = f.local(.back([0, 0, -18.09]))
        plate(back.at(0, 31.8, 0.45), 99, 44.94, 1.03, 3.11, 0.33, k.ebonite)
        plate(back.at(0, 31.8, 1.03), 96.96, 43.12, 0.49, 2.42, 0.14, k.body)
        let finder = back.at(-37.25, 66.69)
        plate(finder.lift(1.32), 22.41, 14.29, 3.49, 2.4, 0.61, k.grip)
        disc(finder.lift(2.87), 6.01, 0.36, k.steel)
        disc(finder.lift(3.17), 5.41, 0.25, k.bore)
        lensElement(finder.lift(3.49), aperture: 5.13, front: 27, back: -38, thickness: 0.97, material: k.prism)
        plate(back.at(0, 31, 1.64), 31.8, 25.7, 0.88, 1.25, 0.16, k.steel)
        plate(back.at(0, 31, 2.09), 29.6, 23.6, 0.18, 0.85, 0.06, k.charcoal)
        type("ASA  400", back.at(0, 31, 2.25), size: 3.48, k.ivory, weight: 0.12)
    }
}
