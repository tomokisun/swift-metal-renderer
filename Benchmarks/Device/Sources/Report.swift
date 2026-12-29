import Foundation
import Metal
import LandscapeScenes

enum RunMode: String, Codable, CaseIterable {
    case physics, raster, live, still
}

struct Options {
    let mode: RunMode?
    let scenes: [Landscape]
    let width, height, frames, warmup, rounds: Int
    let secondFirst: Bool
    let serial: Bool

    init(_ args: [String]) {
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        mode = value("--mode").flatMap(RunMode.init(rawValue:))
        scenes =
            value("--scenes")?.split(separator: ",").compactMap { Landscape(rawValue: String($0)) }
            ?? Landscape.allCases
        width = min(1920, max(96, Int(value("--width") ?? "") ?? 1280))
        height = min(1920, max(96, Int(value("--height") ?? "") ?? 720))
        frames = min(3600, max(2, Int(value("--frames") ?? "") ?? 120))
        warmup = min(240, max(0, Int(value("--warmup") ?? "") ?? 24))
        rounds = min(50, max(2, Int(value("--rounds") ?? "") ?? 12))
        secondFirst = args.contains("--rapier-first")
        serial = args.contains("--serial")
    }
}

func thermal() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: "nominal"
    case .fair: "fair"
    case .serious: "serious"
    case .critical: "critical"
    @unknown default: "unknown"
    }
}

enum LabError: Error, LocalizedError {
    case failure(String)

    var errorDescription: String? {
        if case .failure(let message) = self { return message }
        return nil
    }
}

func checkThermalState() throws {
    if ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue {
        throw LabError.failure("端末の温度上昇により中断しました。")
    }
}

struct Frame: Codable {
    var gpuMS: Double?
    var displayed: Double?
}

struct RenderRun: Codable {
    let scene: String
    let width: Int
    let height: Int
    let traceScale: Double
    let triangles: Int
    let warmup: Int
    let thermalBefore: String
    let thermalAfter: String
    let frames: [Frame]

    var statistics: String {
        let gpu = frames.compactMap(\.gpuMS).sorted()
        let shown = frames.compactMap(\.displayed).filter { $0 > 0 }.sorted()
        guard let first = shown.first, let last = shown.last, last > first, !gpu.isEmpty else {
            return "\(scene) · no timing data"
        }
        let fps = Double(shown.count - 1) / (last - first)
        return String(
            format: "%@   %.1f fps   %.2f / %.2f ms", scene, fps,
            gpu[(gpu.count - 1) / 2], gpu[Int(ceil(Double(gpu.count) * 0.95)) - 1])
    }
}

struct PhysicsRun: Codable, Sendable {
    let fixture: String
    let round: Int
    let swiftFirst: Bool
    let swift: StepResult
    let rapier: StepResult
    let thermalBefore: String
    let thermalAfter: String
}

struct LabReport: Encodable {
    let mode: RunMode
    let gpu: String
    let serial: Bool
    let filmResponse = "cinema"
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let started = Date()
    let startThermal = thermal()
    var finalThermal = thermal()
    var render = [RenderRun]()
    var physics = [PhysicsRun]()
    var error: String?
    var finished = false

    mutating func save() throws {
        finalThermal = thermal()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let path = URL.documentsDirectory.appending(path: "lab-\(mode.rawValue).json")
        try encoder.encode(self).write(to: path, options: .atomic)
    }
}

// Measure fresh worlds, alternating engine order and rotating the fixture order per round.
actor PhysicsLab {
    func measure(round: Int, secondFirst: Bool) throws -> [PhysicsRun] {
        var output = [PhysicsRun]()
        for i in Fixture.allCases.indices {
            try Task.checkCancellation()
            try checkThermalState()
            let fixture = Fixture.allCases[(i + round) % Fixture.allCases.count]
            func reference() -> StepResult {
                let r = rapier_measure(fixture.rawValue)
                return StepResult(height: r.height, secondary: r.secondary, microseconds: r.microseconds)
            }
            let before = thermal()
            let first = (round + Int(fixture.rawValue)).isMultiple(of: 2) != secondFirst
            let swift: StepResult, rust: StepResult
            if first {
                swift = fixture.measure()
                rust = reference()
            } else {
                rust = reference()
                swift = fixture.measure()
            }
            output.append(
                PhysicsRun(
                    fixture: fixture.name, round: round, swiftFirst: first, swift: swift, rapier: rust,
                    thermalBefore: before, thermalAfter: thermal()))
        }
        return output
    }
}
