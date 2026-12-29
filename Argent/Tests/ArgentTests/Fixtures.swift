import Foundation
import Metal
import simd
import Testing
@testable import Argent

enum Fixture {
    static let available = MTLCreateSystemDefaultDevice()?.supportsRaytracing == true
    static let gpu = Result { try Engine() }

    static func camera(gate: Float = 0.08) -> Camera {
        var c = Camera(eye: [0, 0, 100], aim: .zero, focalMM: 50, fStop: 0)
        c.distortion = 0
        c.aberration = 0
        c.filmWidth = gate
        return c
    }

    static func field(color: Color = [0.5, 0.2, 0.125], sky: Color = .one) -> Stage {
        var scene = Stage()
        let paint = scene.register(Substance(.plain, color, roughness: 0.65, specular: 0))
        scene.ambient = sky
        scene.square(z: 0, material: paint)
        return scene
    }

    static func lamp(
        distance: Float = 50, offset: Float = 0, width: Float = 23, height: Float = 17, power: Color = .one
    ) -> Panel {
        Panel(
            center: [offset, 0, distance], horizontal: [width, 0, 0], vertical: [0, -height, 0],
            radiance: power, visibleToCamera: false)
    }

    static func record(
        _ scene: Stage, _ camera: Camera = camera(), width: Int = 13, height: Int = 11,
        depth: Int = 4, seed: UInt32 = 703
    ) throws -> Sensor {
        let model = try gpu.get().prepare(scene)
        let sensor = try model.camera(camera, size: RenderSize(width, height), maxBounces: depth, seed: seed)
        sensor.radianceLimit = 0
        return sensor
    }
}

extension Stage {
    mutating func square(z: Float, x: Float = 0, r: Float = 1000, material: SurfaceID, back: Bool = false) {
        let n: Point = back ? [0, 0, -1] : [0, 0, 1]
        append(
            [
                Corner([x - r, -r, z], n, [-r, -r]), Corner([x + r, -r, z], n, [r, -r]),
                Corner([x + r, r, z], n, [r, r]), Corner([x - r, r, z], n, [-r, r]),
            ],
            indices: back ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3], surface: material)
    }
}

extension Sensor {
    func average(_ n: Int) throws -> Color {
        try expose(samples: n)
        return try linearRGB().reduce(.zero, +) / Float(size.width * size.height)
    }
}

func maxDeviation(_ x: Color, _ y: Color) -> Float {
    simd_abs(x - y).max()
}
