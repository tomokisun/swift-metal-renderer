import Metal
import simd

public struct Plate {
    public struct Lens: Equatable, Sendable {
        public enum Projection: Equatable, Sendable {
            case flat(halfWidth: Float, halfHeight: Float)
        }

        public var eye, right, up, forward: SIMD3<Float>
        public var projection: Projection

        public init(
            eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>, projection: Projection
        ) {
            self.eye = eye
            self.right = right
            self.up = up
            self.forward = forward
            self.projection = projection
        }

        var halfSize: SIMD2<Float> {
            switch projection {
            case let .flat(halfWidth, halfHeight): [halfWidth, halfHeight]
            }
        }

        var isValid: Bool {
            length_squared(eye).isFinite && length_squared(halfSize).isFinite && halfSize.min() > 0
                && orthonormal(right, up) && abs(length_squared(forward) - 1) < 1e-4
                && abs(dot(right, forward)) < 1e-4 && abs(dot(up, forward)) < 1e-4
        }

        func matchesEye(of camera: Camera) -> Bool {
            distance(eye, camera.position) <= 0.001
        }
    }

    public struct Pictures {
        public var light, sunlight, nearness, shade: MTLTexture
        public var reach: Float

        public init(light: MTLTexture, sunlight: MTLTexture, nearness: MTLTexture, shade: MTLTexture, reach: Float)
        {
            self.light = light
            self.sunlight = sunlight
            self.nearness = nearness
            self.shade = shade
            self.reach = reach
        }
    }

    public struct Gate {
        public var center, right, up: SIMD3<Float>
        public var slantedToward: SIMD3<Float>?
        public var halfWidth: Float
        public var opening: MTLTexture

        public init(
            center: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, slantedToward: SIMD3<Float>? = nil,
            halfWidth: Float, opening: MTLTexture
        ) {
            self.center = center
            self.right = right
            self.up = up
            self.slantedToward = slantedToward
            self.halfWidth = halfWidth
            self.opening = opening
        }

        var isValid: Bool {
            length_squared(center).isFinite && hasValidAxes && halfWidth.isFinite && halfWidth > 0
        }

        private var hasValidAxes: Bool {
            guard let sun = slantedToward else { return orthonormal(right, up) }
            return abs(length_squared(sun) - 1) < 1e-4 && spansPlane(right, up)
                && abs(dot(right, sun)) < 1e-4 * length(right) && abs(dot(up, sun)) < 1e-4 * length(up)
        }
    }

    public struct LightGrid {
        public private(set) var low, high: SIMD3<Float>
        public let counts: SIMD3<Int>
        public let coefficients: MTLBuffer

        public init(low: SIMD3<Float>, high: SIMD3<Float>, counts: SIMD3<Int>, coefficients: MTLBuffer) throws {
            let count = try Self.coefficientCount(for: counts)
            guard coefficients.length == count * MemoryLayout<V4>.stride else { throw RenderError.invalidResource }
            self.low = low
            self.high = high
            self.counts = counts
            self.coefficients = coefficients
            guard isValid else { throw RenderError.invalidResource }
            if coefficients.storageMode == .shared {
                let values = UnsafeBufferPointer(
                    start: coefficients.contents().assumingMemoryBound(to: V4.self), count: count)
                guard values.allSatisfy({ length_squared($0).isFinite }) else { throw RenderError.invalidResource }
            }
        }

        static func coefficientCount(for counts: SIMD3<Int>) throws -> Int {
            var total = 9
            for count in [counts.x, counts.y, counts.z] {
                guard count > 0, count <= Int(UInt32.max) / total else { throw RenderError.invalidResource }
                total *= count
            }
            return total
        }

        public func translated(by offset: SIMD3<Float>) -> Self {
            var moved = self
            moved.low += offset
            moved.high += offset
            return moved
        }

        var isValid: Bool {
            let span = high - low
            return length_squared(span).isFinite && span.min() > 0
        }
    }

    public struct Nod: Equatable, Sendable {
        public var headCapsule, neckCapsule: Capsule
        public var head, neck, leaning: Float

        public init(headCapsule: Capsule, neckCapsule: Capsule, head: Float, neck: Float, leaning: Float) {
            self.headCapsule = headCapsule
            self.neckCapsule = neckCapsule
            self.head = head
            self.neck = neck
            self.leaning = leaning
        }

        var isValid: Bool {
            headCapsule.isValid && neckCapsule.isValid && head.isFinite && head >= 0 && neck.isFinite && neck >= 0
                && (-1...1).contains(leaning)
        }
    }

    public enum Shadow: Equatable, Sendable {
        case baked(stance: Float, nod: Nod? = nil)
        case bodies

        var isValid: Bool {
            switch self {
            case let .baked(stance, nod): (-1...1).contains(stance) && (nod?.isValid ?? true)
            case .bodies: true
            }
        }
    }

    public var lens: Lens
    public var pictures: Pictures
    public var gate: Gate?
    public var lightGrid: LightGrid
    public var shadow: Shadow
    public var bounce: Float
    public var swayBeyond: Float?

    public init(
        lens: Lens, pictures: Pictures, gate: Gate? = nil, lightGrid: LightGrid, shadow: Shadow, bounce: Float = 0,
        swayBeyond: Float? = nil
    ) {
        self.lens = lens
        self.pictures = pictures
        self.gate = gate
        self.lightGrid = lightGrid
        self.shadow = shadow
        self.bounce = bounce
        self.swayBeyond = swayBeyond
    }

    func isValid(on device: MTLDevice) -> Bool {
        guard lens.isValid, pictures.reach.isFinite, pictures.reach > 0, gate?.isValid ?? true,
            lightGrid.isValid, lightGrid.coefficients.device === device, shadow.isValid, (0...1).contains(bounce)
        else { return false }
        if let swayBeyond {
            guard swayBeyond.isFinite, swayBeyond > 0, (pictures.reach / swayBeyond).isFinite else { return false }
        }
        let images = [pictures.light, pictures.sunlight, pictures.nearness, pictures.shade, gate?.opening]
        for case let image? in images {
            guard image.device === device, image.textureType == .type2D, image.pixelFormat.isSampleableColor,
                image.usage == .unknown || image.usage.contains(.shaderRead)
            else { return false }
        }
        return true
    }

    struct Record {
        let rightAndHalfWidth, upAndHalfHeight, forwardAndReach: V4
        let gateCenterAndHalfWidth: V4
        let gateRight, gateUp, gridLow, gridSpan: V3
        let gridCounts: SIMD3<UInt32>
        let bounce, swayNearness, stance: Float
        let usesBodies: UInt32
        let head, neck, leaning: Float
        let headStart, headEnd, neckStart, neckEnd: V4

        init(_ plate: Plate) {
            let lens = plate.lens
            rightAndHalfWidth = V4(lens.right, lens.halfSize.x)
            upAndHalfHeight = V4(lens.up, lens.halfSize.y)
            forwardAndReach = V4(lens.forward, plate.pictures.reach)
            gateCenterAndHalfWidth = plate.gate.map { V4($0.center, $0.halfWidth) } ?? .zero
            gateRight = plate.gate?.right ?? .zero
            gateUp = plate.gate?.up ?? .zero
            gridLow = plate.lightGrid.low
            gridSpan = plate.lightGrid.high - gridLow
            let counts = plate.lightGrid.counts
            gridCounts = [UInt32(counts.x), UInt32(counts.y), UInt32(counts.z)]
            bounce = plate.bounce
            swayNearness = plate.swayBeyond.map { plate.pictures.reach / $0 } ?? 0
            let nod: Nod?
            switch plate.shadow {
            case let .baked(rest, motion):
                stance = rest
                usesBodies = 0
                nod = motion
            case .bodies:
                stance = 0
                usesBodies = 1
                nod = nil
            }
            head = nod?.head ?? 0
            neck = nod?.neck ?? 0
            leaning = nod?.leaning ?? 0
            headStart = nod.map { V4($0.headCapsule.start, $0.headCapsule.startRadius) } ?? .zero
            headEnd = nod.map { V4($0.headCapsule.end, $0.headCapsule.endRadius) } ?? .zero
            neckStart = nod.map { V4($0.neckCapsule.start, $0.neckCapsule.startRadius) } ?? .zero
            neckEnd = nod.map { V4($0.neckCapsule.end, $0.neckCapsule.endRadius) } ?? .zero
        }
    }

    func bind(to lighting: MTLRenderCommandEncoder) {
        var record = Record(self)
        lighting.setFragmentBytes(&record, length: MemoryLayout<Record>.stride, index: 11)
        lighting.setFragmentBuffer(lightGrid.coefficients, offset: 0, index: 12)
        lighting.setFragmentTexture(pictures.light, index: 12)
        lighting.setFragmentTexture(pictures.sunlight, index: 13)
        lighting.setFragmentTexture(pictures.nearness, index: 14)
        lighting.setFragmentTexture(pictures.shade, index: 15)
        lighting.setFragmentTexture(gate?.opening ?? pictures.shade, index: 16)
    }
}

private func orthonormal(_ a: V3, _ b: V3) -> Bool {
    abs(length_squared(a) - 1) < 1e-4 && abs(length_squared(b) - 1) < 1e-4 && abs(dot(a, b)) < 1e-4
}

private func spansPlane(_ a: V3, _ b: V3) -> Bool {
    let normal = length_squared(cross(a, b))
    return normal.isFinite && normal > 1e-6
}
