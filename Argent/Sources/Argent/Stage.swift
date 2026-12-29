import Foundation
import simd

public typealias Point = SIMD3<Float>
public typealias Pair = SIMD2<Float>
public typealias Color = SIMD3<Float>
typealias Quad = SIMD4<Float>

/// Finishes are all evaluated from the geometry, without image maps.
public enum Finish: UInt32, Sendable, CaseIterable {
    case plain, turned, enamel, leather, rubber, walnut, paper, fabric, glass, ink, blackened, film, terrazzo,
        velvet, glaze, crema, roast, microfoam
    case peel, peduncle, leaf, pith, flesh, slate, board, porcelain
    /// One-sided mesh emission. Its color is radiance and can exceed 1.
    case emitter
}

/// Linear reflectance, roughness and microstructure. All distances are millimeters.
public struct Substance: Sendable {
    public var finish: Finish
    public var color: Color
    public var roughness: Float
    public var metal: Float
    public var anisotropy: Float
    public var relief: Float
    public var patina: Float
    public var scale: Float
    public var specular: Float
    public var refractiveIndex: Float
    public var coatingNM: Float
    /// Abbe number at the d line. Nil uses the same index at every wavelength.
    public var abbeNumber: Float?
    /// Medium on the outward side of a glass interface. Nil means air.
    /// For a wet inner wall supply the liquid here and point normals into it.
    public var exterior: SurfaceID?
    /// Fraction of the diffuse lobe transmitted through a two-sided thin sheet.
    public var transmission: Float
    /// Amount of surface diffusion and profile length (in millimeters).
    public var subsurface: Float
    public var scatterMM: Float
    /// Studio flags can shape the illumination and still appear in reflections
    /// while remaining outside the photographic view.
    public var visibleToCamera: Bool

    public init(
        _ finish: Finish = .plain, _ color: Color, roughness: Float = 0.52, metal: Float = 0,
        anisotropy: Float = 0, relief: Float = 1, patina: Float = 0, scale: Float = 1, specular: Float = 0.04,
        refractiveIndex: Float = 1.52, coatingNM: Float = 0, visibleToCamera: Bool = true,
        transmission: Float = 0, subsurface: Float = 0, scatterMM: Float = 1, abbeNumber: Float? = nil,
        exterior: SurfaceID? = nil
    ) {
        self.finish = finish
        self.color = color
        self.roughness = roughness
        self.metal = metal
        self.anisotropy = anisotropy
        self.relief = relief
        self.patina = patina
        self.scale = scale
        self.specular = specular
        self.refractiveIndex = refractiveIndex
        self.coatingNM = coatingNM
        self.abbeNumber = abbeNumber
        self.exterior = exterior
        self.transmission = transmission
        self.subsurface = subsurface
        self.scatterMM = scatterMM
        self.visibleToCamera = visibleToCamera
    }
}

/// Half axes span a luminous rectangle. Its front faces cross(horizontal, vertical).
public struct Panel: Sendable {
    public var center: Point
    public var horizontal: Point
    public var vertical: Point
    public var radiance: Color
    /// Lambertian return from the luminous side in addition to emitted radiance.
    public var reflectance: Color
    public var feather: Float
    public var grid: Pair
    public var visibleToCamera: Bool

    public init(
        center: Point, horizontal: Point, vertical: Point, radiance: Color,
        feather: Float = 0, grid: Pair = .zero, visibleToCamera: Bool = true, reflectance: Color = .zero
    ) {
        self.center = center
        self.horizontal = horizontal
        self.vertical = vertical
        self.radiance = radiance
        self.reflectance = reflectance
        self.feather = feather
        self.grid = grid
        self.visibleToCamera = visibleToCamera
    }
}

/// A surface sample carries real-valued chart coordinates and an edge wear mask.
public struct Corner: Sendable {
    public var point: Point
    public var normal: Point
    public var chart: Pair
    public var edge: Float

    public init(_ point: Point, _ normal: Point, _ chart: Pair = .zero, edge: Float = 0) {
        self.point = point
        self.normal = normal
        self.chart = chart
        self.edge = edge
    }
}

struct GPUVertex {
    var position: Point
    var normal: Point
    var uv: Pair
    var edge: Float
    var surface: UInt32
}

struct GPUSubstance {
    let base: Quad
    let detail: Quad
    let optical: Quad
    let flags: SIMD4<UInt32>
    let scatter: Quad

    init(_ surface: Substance) {
        base = Quad(surface.color, surface.roughness)
        detail = [surface.metal, surface.anisotropy, surface.relief, surface.patina]
        optical = [surface.scale, surface.specular, surface.refractiveIndex, surface.coatingNM]
        scatter = [
            surface.transmission, surface.subsurface, surface.scatterMM,
            surface.abbeNumber.map { (surface.refractiveIndex - 1) / $0 } ?? 0,
        ]
        flags = [
            surface.finish.rawValue, surface.visibleToCamera ? 0 : 1, surface.exterior.map { $0.value + 1 } ?? 0, 0,
        ]
    }
}

struct GPUEmitter {
    let center, horizontal, vertical, radiance: Quad

    let visibility: SIMD4<UInt32>

    init(_ lamp: Panel, occluders: UInt32 = 0) {
        let rho = lamp.reflectance
        visibility = [occluders, rho.x.bitPattern, rho.y.bitPattern, rho.z.bitPattern]
        center = Quad(lamp.center, lamp.feather)
        horizontal = Quad(lamp.horizontal, lamp.grid.x)
        vertical = Quad(lamp.vertical, lamp.grid.y)
        radiance = Quad(lamp.radiance, lamp.visibleToCamera ? 1 : 0)
    }
}

extension Panel {
    // Signed support in the half-space of a second rectangle. Prune pairs
    // that cannot meet in order along a ray facing both front sides.
    private func spansFront(of other: Panel) -> Bool {
        let normal = cross(other.horizontal, other.vertical)
        let reach = abs(dot(horizontal, normal)) + abs(dot(vertical, normal))
        return dot(center - other.center, normal) + reach > 0
    }

    func possibleBlockers(in panels: [Panel], index: Int) -> UInt32 {
        var mask: UInt32 = 0
        for (i, panel) in panels.enumerated() where i != index {
            var facingAway = panel
            facingAway.horizontal = -panel.horizontal
            if panel.spansFront(of: self) && spansFront(of: facingAway) {
                mask |= 1 << i
            }
        }
        return mask
    }
}

public struct SurfaceID: Hashable, Sendable {
    let value: UInt32
}

/// A soft, single-scattering vapor plume oriented along world Y.
public struct Vapor: Sendable {
    public var center: Point
    public var radius: Float
    public var height: Float
    public var extinction: Float
    public init(center: Point, radius: Float, height: Float, extinction: Float) {
        self.center = center; self.radius = radius; self.height = height; self.extinction = extinction
    }
}

/// An indexed scene in a right-handed coordinate system with Y up.
public struct Stage: Sendable {
    public var vapor: Vapor?
    /// Optional static irradiance estimate for concentrated light on a matte plane.
    public var caustics: CausticPlane?
    /// Force the same wavelength sequence for a control with dispersion disabled.
    /// A glass Abbe number enables it automatically.
    public var sampleWavelengths = false
    public var pour = Pour()
    public var panels = [Panel]()
    public var ambient: Color = .zero
    public private(set) var substances = [Substance]()
    private(set) var vertices = [GPUVertex]()
    private(set) var indices = [UInt32]()

    public init() {}
    public var triangleCount: Int { indices.count / 3 }
    public var vertexCount: Int { vertices.count }

    public mutating func reserve(vertices: Int, triangles: Int) {
        self.vertices.reserveCapacity(vertices)
        indices.reserveCapacity(3 * triangles)
    }

    @discardableResult
    public mutating func register(_ material: Substance) -> SurfaceID {
        defer { substances.append(material) }
        return SurfaceID(value: UInt32(substances.count))
    }

    /// Adds an independent group of counterclockwise triangles. All indices are local to this group.
    public mutating func append(_ corners: [Corner], indices: [UInt32], surface: SurfaceID) {
        precondition(indices.count.isMultiple(of: 3) && indices.allSatisfy { Int($0) < corners.count })
        precondition(Int(surface.value) < substances.count)
        let base = UInt32(vertices.count)
        for c in corners {
            vertices.append(
                GPUVertex(
                    position: c.point, normal: c.normal, uv: c.chart, edge: c.edge,
                    surface: surface.value))
        }
        for i in indices { self.indices.append(base + i) }
    }

    /// Adds a flat-shaded triangle with a metric chart at the first vertex.
    public mutating func triangle(_ a: Point, _ b: Point, _ c: Point, surface: SurfaceID) {
        let crossProduct = cross(b - a, c - a)
        guard length_squared(crossProduct) > 1e-20 else { return }
        let normal = normalize(crossProduct)
        let u = normalize(b - a)
        append(
            [
                Corner(a, normal), Corner(b, normal, [distance(a, b), 0]),
                Corner(c, normal, [dot(c - a, u), dot(c - a, cross(normal, u))]),
            ], indices: [0, 1, 2], surface: surface)
    }
}

public enum ArgentError: LocalizedError {
    case rayTracingUnavailable
    case invalid(String)
    case resource(String)
    case gpu(String)

    public var errorDescription: String? {
        switch self {
        case .rayTracingUnavailable: "このGPUではMetalのレイトレーシングを使用できません。"
        case .invalid(let reason): "入力を確認してください。\(reason)"
        case .resource(let name): "リソースを準備できません。\(name)"
        case .gpu(let reason): "GPUでの描画に失敗しました。\(reason)"
        }
    }
}

extension Stage {
    public func validate() throws {
        guard !vertices.isEmpty, !indices.isEmpty, !substances.isEmpty,
            panels.count <= 16, length_squared(ambient).isFinite, ambient.min() >= 0
        else {
            throw ArgentError.invalid("三角形、背景、またはパネル数")
        }
        guard (0...16).contains(pour.oscillations), (0...0.9).contains(pour.width),
            (0.001...0.06).contains(pour.rate), (0...0.85).contains(pour.blend)
        else { throw ArgentError.invalid("ミルクの流量") }
        if let v = vapor {
            guard length_squared(v.center).isFinite, v.radius > 0, v.radius.isFinite, v.height > 0,
                v.height.isFinite, v.extinction >= 0, v.extinction.isFinite
            else { throw ArgentError.invalid("蒸気") }
        }
        for (index, s) in substances.enumerated() {
            if let outside = s.exterior {
                let other = Int(outside.value)
                guard s.finish == .glass, other != index, substances.indices.contains(other),
                    substances[other].finish == .glass
                else { throw ArgentError.invalid("ガラスの外側に接する媒質") }
            }
            if let number = s.abbeNumber {
                guard s.finish == .glass, (5...250).contains(number) else {
                    throw ArgentError.invalid("ガラスのアッベ数")
                }
            }
            let values = [
                s.roughness, s.metal, s.anisotropy, s.relief, s.patina, s.scale, s.specular, s.refractiveIndex,
                s.coatingNM,
            ]
            guard values.allSatisfy(\.isFinite), length_squared(s.color).isFinite, s.color.min() >= 0,
                (0...1).contains(s.roughness), (0...1).contains(s.metal), abs(s.anisotropy) < 1,
                (0...1).contains(s.specular), s.scale > 0, s.refractiveIndex > 1, s.coatingNM >= 0,
                s.relief >= 0, (0...1).contains(s.patina), (0...1).contains(s.transmission),
                (0...1).contains(s.subsurface), s.scatterMM.isFinite, s.scatterMM >= 0,
                (s.subsurface == 0 || s.scatterMM > 0)
            else { throw ArgentError.invalid("材質") }
        }
        for p in panels {
            guard length_squared(p.center).isFinite, length_squared(p.radiance).isFinite,
                p.radiance.min() >= 0, length_squared(p.reflectance).isFinite,
                p.reflectance.min() >= 0, p.reflectance.max() <= 1, p.grid.min() >= 0,
                length_squared(p.grid).isFinite,
                length(cross(p.horizontal, p.vertical)) > 1e-6,
                abs(dot(normalize(p.horizontal), normalize(p.vertical))) < 0.0001,
                (0...1).contains(p.feather)
            else { throw ArgentError.invalid("矩形光源") }
        }
        if let caustics { try caustics.validate(in: self) }
        for v in vertices {
            guard length_squared(v.position).isFinite, length_squared(v.normal).isFinite, v.edge.isFinite,
                length_squared(v.normal) > 0.1, length_squared(v.uv).isFinite
            else { throw ArgentError.invalid("頂点") }
        }
        for k in stride(from: 0, to: indices.count, by: 3) {
            let p = vertices[Int(indices[k])].position
            let q = vertices[Int(indices[k + 1])].position
            let r = vertices[Int(indices[k + 2])].position
            guard length_squared(cross(q - p, r - p)) > 1e-19 else {
                throw ArgentError.invalid("面積ゼロの三角形 \(k/3)")
            }
        }
    }
}
