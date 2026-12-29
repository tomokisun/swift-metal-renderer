import Argent
import Foundation
import simd

extension Fabricator {
    func topControls(_ top: Frame, _ k: Kit) {
        let speeds = top.at(-21.23, 0.65)
        disc(speeds, 13.57, 0.87, k.steel, bevel: 0.2)
        disc(speeds.lift(0.86), 12.64, 1.04, k.ebonite)
        disc(speeds.lift(1.7), 12.08, 6.7, k.enamel, bevel: 0.32)
        flutes(speeds.lift(2.75), 12.31, 4.47, count: 116, cut: 0.28, surface: k.black)
        disc(speeds.lift(8.22), 11.63, 0.58, k.black, bevel: 0.18)
        let speedLabels = ["B", "1", "2", "4", "8", "15", "30", "60", "125", "250", "500", "1000"]
        for (i, v) in speedLabels.enumerated() {
            let a = 147 - Float(i) * 30
            let hue = v == "60" ? k.red : (v == "B" ? k.amber : k.ivory)
            let height: Float = v.count == 4 ? 1.44 : (v.count == 3 ? 1.64 : 1.87)
            type(
                v, speeds.circle(radius: 8.31, angle: a, height: 8.831), size: height, hue, weight: 0.104,
                tracking: 0.18, width: 0.8, arc: 8.31)
            lines(speeds.spin(a).lift(8.834), [[[10.08, 0], [11.15, 0]]], thickness: 0.19, hue)
        }
        disc(speeds.lift(8.76), 4.37, 0.39, k.chrome, bevel: 0.13)
        disc(speeds.lift(9.08), 3.72, 0.23, k.graphite)
        fastener(speeds.lift(9.34), r: 1.74, head: k.satin, slot: k.seam, angle: 138)
        lines(speeds.lift(0.06), [[[0, -13.75], [0, -16.06]]], thickness: 0.45, k.red)
        let rewind = top.at(46.42, 0.43)
        disc(rewind, 13.81, 0.92, k.satin, bevel: 0.28)
        disc(rewind.lift(0.88), 13.17, 0.84, k.seam)
        disc(rewind.lift(1.69), 12.41, 4.02, k.silver, bevel: 0.14)
        flutes(rewind.lift(2.09), 12.68, 2.84, count: 136, cut: 0.32, surface: k.bright)
        disc(rewind.lift(5.59), 12.08, 0.67, k.bright, bevel: 0.22)
        disc(rewind.lift(6.17), 11.27, 0.28, k.enamel)
        disc(rewind.lift(6.38), 8.06, 0.51, k.alloy)
        for (i, text) in ["25", "50", "100", "200", "400", "800", "1600", "ASA"].enumerated() {
            let a = Float(i) * 45 + 15
            type(
                text, rewind.circle(radius: 9.66, angle: a, height: 6.49), size: 1.54, i == 4 ? k.amber : k.ivory,
                weight: 0.094, tracking: 0.2, width: 0.93, arc: 9.66)
        }
        let crank = rewind.spin(12)
        plate(crank.at(0.27, 0, 6.91), 19.24, 5.41, 1.1, 1.2, 0.26, k.chrome)
        plate(crank.at(0, 0, 7.46), 16.2, 0.64, 0.06, 0.25, 0.011, k.graphite)
        disc(crank.at(6.64, 0, 7.49), 2.85, 1.88, k.silver, bevel: 0.36)
        disc(crank.at(6.64, 0, 9.25), 2.35, 0.12, k.steel)
        for x: Float in [-7.98, -6.97, -5.96] {
            lines(crank.lift(7.55), [[[x, -1.59], [x, 1.59]]], thickness: 0.29, k.steel)
        }

        let transport = top.at(-48.31, -1.03)
        disc(transport, 10.54, 1.24, k.steel, bevel: 0.24)
        disc(transport.lift(1.12), 9.54, 1.25, k.bright)
        let winder = transport.spin(-48)
        plate(winder.at(11.82, 0, 2.97), 31.75, 7.32, 2.26, 3.04, 0.53, k.alloy)
        let paddle = winder.at(23.2, 0, 3.15).spin(35)
        plate(paddle.at(8.13, 0), 23.8, 8.26, 2.54, 3.62, 0.66, k.grip)
        for i in 0...9 {
            let x = 2.64 + Float(i) * 1.58
            plate(paddle.at(x, 0, 1.39), 0.82, 6.54, 0.47, 0.38, 0.128, k.ebonite)
        }
        disc(transport.lift(3.87), 8.99, 1.31, k.silver)
        ring(transport.lift(5.09), 7.08, 5.53, 2.19, k.bright, bevel: 0.3)
        disc(transport.lift(5.21), 5.59, 1.78, k.seam)
        disc(transport.lift(6.9), 5.03, 2.41, k.chrome, bevel: 0.58)
        disc(transport.lift(9.22), 4.31, 0.7, k.silver, bevel: 0.29)
        ring(transport.lift(9.88), 1.74, 1.2, 0.19, k.steel)
        disc(transport.lift(9.92), 1.18, 0.13, k.bore, bevel: 0.04)

        let shoe = top.at(6.74, 4.53)
        plate(shoe.lift(0.63), 24.75, 21.63, 1.48, 1.43, 0.42, k.steel)
        plate(shoe.lift(1.52), 22.8, 20.3, 0.75, 0.61, 0.23, k.graphite)
        plate(shoe.lift(1.98), 17.81, 19.76, 0.77, 0.43, 0.14, k.enamel)
        for x: Float in [-1, 1] {
            plate(shoe.at(x * 10, 0, 2.99), 2.31, 20.31, 3.46, 0.48, 0.17, k.alloy)
            plate(shoe.at(x * 8.7, 0, 4.85), 4.75, 20.36, 1.56, 0.63, 0.31, k.bright)
            plate(shoe.at(x * 5.99, -0.05, 2.44), 1.18, 18.32, 0.43, 0.21, 0.129, k.chrome)
            for y: Float in [-6.9, 6.9] {
                fastener(
                    shoe.at(x * 3.33, y, 2.36), r: 1.22, head: k.steel, slot: k.seam, angle: 37 * x, philips: true)
            }
        }
        disc(shoe.lift(2.38), 2.64, 0.21, k.black)
        stud(shoe.lift(2.56), radius: 1.73, k.brass)
        type(
            "A35   024781", top.at(7.33, -10.38, 0.03).spin(180), size: 1.73, k.charcoal, weight: 0.111,
            tracking: 0.38)
        fastener(top.at(27.56, 12.62), r: 1.51, head: k.satin, slot: k.seam, angle: 26)
        fastener(top.at(-35.5, 12.6), r: 1.47, head: k.satin, slot: k.seam, angle: 51)
    }
}
