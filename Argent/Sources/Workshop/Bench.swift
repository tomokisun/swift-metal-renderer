import Argent
import simd

public struct Composition {
    public var stage: Stage
    public var camera: Camera
    public var exposure: Exposure
    public init(stage: Stage, camera: Camera, exposure: Exposure = Exposure()) {
        self.stage = stage; self.camera = camera; self.exposure = exposure
    }
}

public enum Workshop {
    public static func calibration(lite: Bool = false) -> Composition {
        let b = Fabricator(lite: lite)
        let ground = b.material(.walnut, [0.18, 0.076, 0.031], 0.51, wear: 0.22)
        b.plane(.top([0, 0, 0]), 2400, 2400, ground)
        let surfaces = [
            b.material(.plain, [0.74, 0.735, 0.73]),
            b.material(.turned, [0.61, 0.54, 0.43], 0.21, 0.99, a: 0.35, wear: 0.34),
            b.glass([0.68, 0.88, 0.87], ior: 1.52, coating: 120),
            b.material(.leather, [0.022, 0.018, 0.016], 0.53, wear: 0.46),
        ]
        for i in 0...3 {
            let c = V(Float(i) * 38 - 57, 16, 0)
            b.ball(Frame(c), 16, surfaces[i], facets: 128)
        }
        b.studio()
        return Composition(
            stage: b.stage, camera: Camera(eye: [42, 83, 270], aim: [0, 15, 0], focalMM: 49, fStop: 8))
    }
}

extension Fabricator {
    func softbox(
        _ p: V, _ aim: V, _ width: Float, _ height: Float, _ power: Color, grid: UV = .zero, roll: Float = 0,
        feather: Float = 0.05
    ) {
        let z = normalize(aim - p)
        let x = normalize(cross(abs(z.y) > 0.98 ? V(0, 0, 1) : V(0, 1, 0), z))
        let b = Frame(p, x: x, y: cross(z, x), z: z).spin(roll)
        stage.panels.append(
            Panel(
                center: p, horizontal: b.x * (width / 2), vertical: b.y * (height / 2),
                radiance: power, feather: feather, grid: grid, visibleToCamera: false))
    }

    func studio() {
        stage.ambient = [0.019, 0.024, 0.035]
        softbox([-260, 255, 200], [0, 15, 0], 284, 375, [6.5, 5.76, 4.98], grid: [2, 3])
        softbox([176, 144, -175], [0, 40, 0], 67, 267, [5.4, 6.2, 7.35])
        softbox([28, 300, 15], [0, 20, 0], 230, 146, [1.24, 1.45, 1.83], feather: 0.25)
    }
}

extension Workshop {
    public static func rangefinder(
        lite: Bool = false, opening: Float = 0.48, light: Lighting = .window, props: Bool = false
    ) -> Composition {
        let b = Fabricator(lite: lite)
        let k = Kit(b)
        let wood = b.material(.walnut, [0.159, 0.072, 0.031], 0.53, wear: 0.22)
        b.plane(.top([0, 0, 0]).spin(-8), 15500, 15500, wood)
        b.cameraBody(Frame(), k, opening: opening)
        if props {
            let stock = Stock(b)
            b.strap(k)
            b.negative(stock)
            b.roll(.top([83, 0.04, 43]), k, stock)
            b.carton(Frame([-108, 19.14, -53]).yawed(-11), stock)
        }
        b.illuminate(light)
        if props {
            return Composition(
                stage: b.stage,
                camera: Camera(
                    eye: [147, 186, 404], aim: [4, 29, 21], focalMM: 59,
                    fStop: 10, focusMM: 417), exposure: Exposure(ev: 0.35, iso: 85))
        }
        return Composition(
            stage: b.stage,
            camera: Camera(
                eye: [112, 134, 222], aim: [1, 39, 12], focalMM: 42,
                fStop: 11, focusMM: 224), exposure: Exposure(ev: 0.29, iso: 100))
    }
}
