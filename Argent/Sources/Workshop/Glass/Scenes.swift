import Argent
import Foundation
import simd

/// Independent, interactive examples of refraction and focused light.
public enum OpticalStudy: String, CaseIterable, Identifiable, Sendable {
    case prism, fluted, water, tea, iced, melt
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .prism: "プリズム"
        case .fluted: "グラス"
        case .water: "水"
        case .tea: "紅茶"
        case .iced: "氷と紅茶"
        case .melt: "氷の接写"
        }
    }

    /// Keep the portrait gate on the work surface. The wider vertical
    /// field would otherwise reveal the edges of the lighting flags.
    public func framed(_ pose: Camera, aspect: Float) -> Camera {
        var result = pose.fitting(aspect: aspect)
        if self != .melt, aspect.isFinite, aspect > 0, aspect < 1 {
            let turn: Float = self == .prism ? 0.258 : 0.172
            result.orbit(yaw: 0, pitch: turn * min(1, max(0, (1 - aspect) / 0.32)))
        }
        return result
    }

    public func compose(dispersion: Bool = true, lite: Bool = false) throws -> Composition {
        switch self {
        case .prism: return try makePrism(spectral: dispersion)
        case .fluted, .water, .tea, .iced, .melt:
            return try makeTumbler(spectral: dispersion, fill: self, lite: lite)
        }
    }
}

private func sun(rays: Point, spread: Float, power: Color) -> Panel {
    let direction = normalize(rays)
    let across = normalize(cross([0, 1, 0] as Point, direction))
    let vertical = cross(direction, across)
    let d: Float = 40000
    return Panel(
        center: -direction * d, horizontal: across * d * spread, vertical: vertical * d * spread,
        radiance: power / (4 * spread * spread))
}

private func studio(_ beam: Panel) -> Stage {
    var stage = Stage()
    stage.sampleWavelengths = true
    stage.ambient = [0.059, 0.072, 0.096]
    stage.panels = [
        beam,
        Panel(
            center: [-58, 215, -396], horizontal: [147, 0, -21], vertical: [0, 210, 0],
            radiance: [0.82, 1.11, 1.6], feather: 0.09, grid: [2, 2]),
        Panel(
            center: [310, 146, -44], horizontal: [0, 0, 19], vertical: [0, 127, 0],
            radiance: [1.82, 2.31, 2.43], feather: 0.1),
        Panel(
            center: [35, 263, 431], horizontal: [118, 0, 0], vertical: [0, -241, 0],
            radiance: [0.36, 0.32, 0.28], feather: 0.2, visibleToCamera: false),
    ]
    return stage
}

private func desk(_ stage: inout Stage, center: Point, extent: Float, material: Substance) throws {
    let surface = stage.register(material)
    try stage.place(.plane(width: 2400, depth: 1800), surface: surface)
    stage.caustics = CausticPlane(
        surface: surface, center: center,
        horizontal: [extent, 0, 0], vertical: [0, 0, -extent * 2 / 3])
}

private func makePrism(spectral: Bool) throws -> Composition {
    let n: Float = 1.64
    let altitude = 19 * Float.pi / 180
    let tilt = asin(0.5 * sqrt(n * n - sin(altitude) * sin(altitude)) / cos(altitude)) - Float.pi / 6
    let beam = Point(cos(tilt) * cos(altitude), -sin(altitude), -sin(tilt) * cos(altitude))
    var stage = studio(sun(rays: beam, spread: 0.0036, power: [10.1, 9.81, 9.31]))
    try desk(
        &stage, center: [73, 0, 29], extent: 189,
        material: Substance(.paper, [0.79, 0.772, 0.67], relief: 0, specular: 0))
    let glass = stage.register(
        Substance(.glass, [0.989, 0.996, 0.988], refractiveIndex: n, abbeNumber: spectral ? 27 : nil))
    try stage.place(trianglePrism(width: 46, height: 74), surface: glass, at: [0, 0.005, 0])
    // Two physical black flags cut the incident beam before it enters the prism.
    let cut = stage.register(Substance(.velvet, [0.004, 0.0042, 0.005], roughness: 0.9, specular: 0.005))
    let side = normalize(cross(beam, [0, 1, 0]))
    let gap = Point(-11.5, 39, -6.64) - beam * 188
    for sign: Float in [-1, 1] {
        try stage.place(
            .box(size: [720, 570, 0.6]), surface: cut, at: gap + side * (sign * 361.78),
            rotation: simd_quatf(from: [1, 0, 0] as Point, to: side))
    }
    stage.panels[1].center = [-80, 250, -510]
    stage.panels[1].vertical.y = 158
    stage.panels[2].center = [253, 98, -29]
    stage.panels[2].radiance = [3.65, 4.91, 7.33]
    let wall = stage.register(Substance(.walnut, [0.208, 0.098, 0.047], roughness: 0.56, patina: 0.5))
    try stage.place(.box(size: [1800, 19, 38], bevel: 0.77), surface: wall, at: [17, 9.51, -171])
    try measuringRule(&stage)
    var camera = Camera(eye: [126, 186, 323], aim: [67, 23, 28], focalMM: 46, fStop: 14, focusMM: 358)
    camera.rollDegrees = -4
    camera.objective = .standard
    return Composition(stage: stage, camera: camera, exposure: Exposure(ev: 0.46, iso: 133, development: .bayer))
}

private func makeTumbler(spectral: Bool, fill: OpticalStudy, lite: Bool) throws -> Composition {
    var stage = studio(sun(rays: [0.83, -0.656, 0.14], spread: 0.005, power: [7.2, 5.8, 4.11]))
    try desk(
        &stage, center: [36, 0, 26], extent: 192,
        material: Substance(.walnut, [0.462, 0.379, 0.3], relief: 0, patina: 0.37, scale: 0.55, specular: 0))
    var material = Substance(
        .glass, [0.931, 0.987, 0.966], refractiveIndex: 1.517, abbeNumber: spectral ? 61 : nil)
    let glass = stage.register(material)
    let liquid: SurfaceID?
    let wet: SurfaceID?
    if fill != .fluted {
        let transmittance: Color = fill != .water ? [0.947, 0.727, 0.413] : [0.997, 0.999, 0.9995]
        liquid = stage.register(
            Substance(.glass, transmittance, refractiveIndex: 1.333, abbeNumber: spectral ? 55 : nil))
        material.exterior = liquid
        wet = stage.register(material)
    } else {
        wet = nil; liquid = nil
    }
    try tumbler(
        in: &stage, glass: glass, wet: wet, liquid: liquid, iced: fill == .iced || fill == .melt,
        spectral: spectral, lite: lite
    )
    stage.panels[1].center = [-44, 255, -375]
    stage.panels[1].radiance = [0.78, 1.05, 1.67]
    stage.panels[1].horizontal = [65, 0, 0]
    stage.panels[1].vertical = [0, 186, 0]
    stage.panels[2].radiance *= 5.5
    stage.panels[2].horizontal.z = 42
    stage.panels[2].vertical.y = 235
    stage.panels.append(
        Panel(
            center: [-230, 100, 117], horizontal: [0, 0, -18], vertical: [0, 161, 0], radiance: [10.61, 9.8, 8.23]))
    let blind = stage.register(Substance(.paper, [0.31, 0.29, 0.24], specular: 0.013))
    try stage.place(.box(size: [152, 447, 123]), surface: blind, at: [-260, 267, -257])
    var camera = Camera(eye: [90, 305, 329], aim: [44, 41, 13], focalMM: 47.5, fStop: 9, focusMM: 400)
    camera.objective = .standard
    camera.rollDegrees = -1.9
    stage.panels.append(
        Panel(
            center: [42, 341, -425], horizontal: [33, 0, 0], vertical: [0, 155, 0], radiance: [4.7, 6.21, 7.98]))
    if fill == .melt {
        camera = Camera(eye: [-43, 315, 123], aim: [2, 76, 1], focalMM: 54, fStop: 11, focusMM: 281)
        camera.rollDegrees = -14
        stage.panels.append(
            Panel(
                center: [106, 476, -220], horizontal: [108, 0, 0], vertical: [0, 0, 52],
                radiance: [7.45, 8.51, 10.59], feather: 0.09, grid: [2, 1]))
        camera.objective = .macro
    }
    return Composition(stage: stage, camera: camera, exposure: Exposure(ev: -0.56, iso: 124, development: .bayer))
}
