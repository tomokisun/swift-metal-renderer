import Foundation
import Testing
import simd
@testable import Argent

struct ObjectiveTests {
    @Test(arguments: [Objective.standard, Objective.macro])
    func lensPowerAndCardinalPlanes(_ lens: Objective) throws {
        #expect(lens.surfaces.count == 11)
        #expect(abs(lens.focalLength - 50) < 0.001)
        #expect(MemoryLayout<Objective.Face>.stride == 32)
        let m = lens.toScene
        #expect(abs(m.x * m.w - m.y * m.z - 1) < 0.00001)
        let atInfinity = try lens.sensorDistance(focalMM: 50, focusMM: 1e7)
        #expect(abs(atInfinity - 50 * m.w) < 0.001)
        for distance: Float in [180, 310, 2000, 25_000] {
            let film = try lens.sensorDistance(focalMM: lens.focalLength, focusMM: distance)
            let separation = distance - lens.lastVertex
            let endpoint = (m.x * film + m.y) + separation * (m.z * film + m.w)
            #expect(abs(endpoint) < 0.02)
            let magnification = m.x + separation * m.z
            #expect(abs(magnification - (1 - distance / lens.focalLength)) < 0.0001)
        }
    }

    @Test(arguments: [Objective.standard, Objective.macro, Objective.wide])
    func viewfinderPreservesFocusAndPupil(_ objective: Objective) throws {
        var camera = Camera(eye: [-57, 94, 356], aim: [-2, 37, 24], focalMM: 53, fStop: 5.6, focusMM: 319)
        camera.objective = objective
        let quick = camera.viewfinder()
        try quick.validate()
        #expect(quick.objective == nil)
        let focusPoint = camera.eye + camera.forward * camera.focus
        #expect(distance(quick.eye + quick.forward * quick.focus, focusPoint) < 0.0001)
        #expect(abs(camera.focalMM / camera.fStop - quick.focalMM / quick.fStop) < 0.00001)
        let old = camera.projectedSize(at: camera.focus, aspect: 1.5)
        let new = quick.projectedSize(at: quick.focus, aspect: 1.5)
        #expect(distance(old, new) < 0.0001)
    }

    @Test func invalidClearApertureAndGlassOrder() throws {
        let lens = Objective.standard
        var faces = lens.surfaces
        faces[0] = OpticalSurface(radius: 6, spacing: 2, clearRadius: 8, index: 1.5, abbe: 31)
        #expect(throws: ArgentError.self) { try Objective(surfaces: faces, stopIndex: 5) }
        #expect(throws: ArgentError.self) { try Objective(surfaces: lens.surfaces, stopIndex: 3) }
        #expect(throws: ArgentError.self) { try Objective(surfaces: [], stopIndex: 0) }
        var shot = Camera(eye: [0, 0, 310], aim: .zero, focalMM: 50, fStop: 1.7)
        shot.objective = lens
        #expect(throws: ArgentError.self) { try shot.validate() }
        shot.fStop = 2.8
        try shot.validate()
        shot.objective = .macro
        #expect(throws: ArgentError.self) { try shot.validate() }
        shot.fStop = 3.5
        try shot.validate()
    }
}

@Suite(.serialized, .enabled(if: Fixture.available))
struct PhysicalLensTests {
    @Test(arguments: [Objective.standard, Objective.macro])
    func flatFieldAndFocus(_ lens: Objective) throws {
        let scene = Fixture.field(color: .one)
        var pose = Camera(eye: [0, 0, 340], aim: .zero, focalMM: 50, fStop: 4)
        pose.objective = lens
        let size = RenderSize(96, 64)
        let film = try Fixture.record(scene, pose, width: size.width, height: size.height)
        try film.expose(samples: 128)
        let rgb = try film.linearRGB()
        #expect(rgb.allSatisfy { length_squared($0).isFinite && $0.min() >= 0 })
        func area(_ u: Int, _ v: Int) -> Color {
            var sum = Color.zero
            for y in v..<(v + 6) {
                for x in u..<(u + 6) {
                    sum += rgb[x + y * size.width]
                }
            }
            return sum / 36
        }
        let center = area(45, 29)
        let outer = area(0, 0)
        let opposite = area(90, 58)
        #expect(center.min() > 0.93 && center.max() < 1.08)
        #expect(outer.min() > 0.17 && outer.max() < center.max())
        #expect(maxDeviation(outer, opposite) < 0.04)
        let axial = try #require(try film.focusDistance(at: [0.5, 0.5]))
        #expect(abs(axial - 340) < 0.55)
        let edge = try #require(try film.focusDistance(at: [0.82, 0.21]))
        #expect(abs(edge - 340) < 0.65)
        print("optical-field", lens.minimumFStop, center, outer, opposite, axial, edge)
    }

    @Test(arguments: [Float(24), 35], [Float(4.5), 5.6, 11])
    func wideAngleCoversTheGate(focal: Float, aperture: Float) throws {
        var pose = Camera(eye: [0, 0, focal * 8], aim: .zero, focalMM: focal, fStop: aperture)
        pose.objective = .wide
        #expect(abs(Objective.wide.focalLength - 24) < 0.0001)
        #expect(Objective.wide.surfaces.count == 15)
        let sensor = try Fixture.record(Fixture.field(color: .one), pose, width: 78, height: 52)
        try sensor.expose(samples: 48)
        let values = try sensor.linearRGB()
        let darkest = try #require(values.map { $0.y }.min())
        #expect(darkest > 0.1)
        #expect(darkest < 0.7)
    }

    @Test func focussedApertureAndLongitudinalDefocus() throws {
        var stage = Stage()
        stage.ambient = .one
        let white = stage.register(Substance(.plain, .one, specular: 0))
        let black = stage.register(Substance(.plain, .zero, specular: 0))
        stage.square(z: -2, r: 120, material: black)
        stage.square(z: 0, x: -80, r: 80, material: white)
        var pose = Camera(eye: [0, 0, 250], aim: .zero, focalMM: 50, fStop: 2.8)
        pose.objective = .standard
        let sensor = try Fixture.record(stage, pose, width: 96, height: 24)
        func transitions(_ pixels: [Color]) -> Int { pixels.filter { $0.y > 0.1 && $0.y < 0.89 }.count }
        try sensor.expose(samples: 128)
        let sharp = try sensor.linearRGB()
        pose.focusMM = 1100
        try sensor.reset(pose)
        try sensor.expose(samples: 128)
        let blurred = try sensor.linearRGB()
        let a = transitions(sharp)
        let b = transitions(blurred)
        #expect(a < 32)
        #expect(b > 70)
        var other = pose
        other.objective = .macro
        #expect(throws: ArgentError.self) { try sensor.reset(pose, shutterEnd: other) }
    }

    @Test func offAxisOpticsPreserveGlobalCoordinatesInTiles() throws {
        var stage = Fixture.field(color: [0.39, 0.22, 0.11], sky: .zero)
        stage.panels = [Fixture.lamp(offset: 42, width: 30, height: 54, power: [2, 1.9, 1.8])]
        var pose = Camera(eye: [0, 0, 298], aim: .zero, focalMM: 55, fStop: 4.6)
        pose.objective = .macro
        let model = try Fixture.gpu.get().prepare(stage)
        let size = RenderSize(67, 45)
        let film = try model.camera(pose, size: size, maxBounces: 6)
        try film.expose(samples: 17)
        let a = try #require(film.snapshot().dataProvider?.data) as Data
        var config = CaptureOptions(size: size, samples: 17, tileSide: 29)
        config.maxBounces = 6
        let tiled = try model.photograph(pose, options: config)
        let b = try #require(tiled.image.dataProvider?.data) as Data
        #expect(a.elementsEqual(b))
    }
}
