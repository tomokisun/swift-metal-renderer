import Argent
import Foundation
import Metal
import QuartzCore
import RainScene
import Workshop
#if os(iOS)
    import UIKit
#endif

/// Only active for an explicit, local measurement run. Presentation times and
/// GPU completion times come from separate callbacks and can arrive out of order.
@MainActor
final class ExposureMeter {
    struct Frame: Codable {
        let samples: Int
        let submitMS: Double
        var gpuMS: Double?
        var completeMS: Double?
        var presentedMS: Double?
        // Repeated presentation of the very same photograph. Does not
        // represent another sample or another orbit frame.
        var presentationRetries: Int?
    }

    struct Run: Codable {
        let shot: String
        let mode: String
        let integratedWidth, integratedHeight: Int
        let lighting: String
        let gpu: String
        let operatingSystem: String
        let width, height, triangles, targetSamples: Int
        let thermalStart, thermalEnd: String
        let prepareMS, wallMS: Double
        let frames: [Frame]
    }

    let series: [StudioShot]
    let saveStills: Bool
    let orbit: Bool
    let nativeMotion: Bool
    private let directory: URL
    private var output = [Run]()
    private var entries = [Int: Frame]()
    private var start: CFTimeInterval = 0
    private var prepared: CFTimeInterval = 0
    private var thermalStart = ""
    private var samples = 0
    private var active = true
    #if os(iOS)
        private var oldTimer: Bool?
    #endif

    init?(arguments: [String]) {
        let all = arguments.contains("--measure-all")
        orbit = arguments.contains("--measure-orbit")
        nativeMotion = arguments.contains("--native-motion")
        let glass = arguments.contains("--measure-optics")
        let studio = arguments.contains("--measure-studio")
        guard studio || all || glass || orbit || arguments.contains("--measure") else { return nil }
        series = studio ? StudioShot.allCases : (glass ? StudioShot.experiments : (all ? StudioShot.standard : []))
        saveStills = arguments.contains("--save-stills")
        directory = URL.documentsDirectory.appending(path: "ArgentMeasurements", directoryHint: .isDirectory)
    }

    static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    func prepare() {
        guard active else { return }
        #if os(iOS)
            if oldTimer == nil {
                oldTimer = UIApplication.shared.isIdleTimerDisabled
                UIApplication.shared.isIdleTimerDisabled = true
            }
        #endif
        start = CACurrentMediaTime()
        thermalStart = Self.thermalState
    }

    func restart(samples: Int) {
        self.samples = samples
        entries.removeAll(keepingCapacity: true)
        prepared = CACurrentMediaTime()
    }

    func submit(_ n: Int) {
        guard active else { return }
        entries[n] = Frame(samples: n, submitMS: (CACurrentMediaTime() - start) * 1000)
    }

    func repeatedPresentation(_ n: Int, count: Int) {
        entries[n]?.presentationRetries = count
    }

    func presented(_ n: Int, at instant: CFTimeInterval) {
        entries[n]?.presentedMS = instant > start ? (instant - start) * 1000 : 0
    }

    func completed(_ n: Int, gpuMS: Double, at instant: CFTimeInterval) {
        entries[n]?.gpuMS = gpuMS
        entries[n]?.completeMS = (instant - start) * 1000
    }

    var complete: Bool {
        active && entries[samples]?.completeMS != nil
            && entries.values.allSatisfy { $0.presentedMS != nil && $0.gpuMS != nil }
    }

    func stop() {
        #if os(iOS)
            if let oldTimer { UIApplication.shared.isIdleTimerDisabled = oldTimer }
            oldTimer = nil
        #endif
        active = false
    }

    /// Returns the next view only after both the last presentation and GPU
    /// completion. The optional image is exported after the timed interval.
    func finishIfReady(for session: Session, device: MTLDevice) throws -> StudioShot? {
        guard complete else { return nil }
        let sorted = entries.values.sorted { $0.samples < $1.samples }
        let choice = session.choice
        let name = choice.subject.rawValue
        let light: String
        switch choice.subject {
        case .still: light = choice.light.rawValue
        case .glass(let study): light = study == .prism ? "slit" : "sun"
        case .rain: light = choice.weather.rawValue
        }
        let finish = sorted.flatMap { [$0.completeMS ?? 0, $0.presentedMS ?? 0] }.max() ?? 0
        let size = session.integrationSize
        let mode = orbit ? (nativeMotion ? "orbit-native" : "orbit-preview") : "accumulation"
        output.append(
            Run(
                shot: name, mode: mode, integratedWidth: size.width, integratedHeight: size.height,
                lighting: light, gpu: device.name,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                width: session.dimensions.width, height: session.dimensions.height,
                triangles: session.triangleCount,
                targetSamples: samples, thermalStart: thermalStart, thermalEnd: Self.thermalState,
                prepareMS: (prepared - start) * 1000, wallMS: finish, frames: sorted))
        entries.removeAll()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encoder.encode(output)
        try data.write(to: directory.appending(path: "Timing.json"), options: .atomic)
        if saveStills {
            let still = try session.export(measured: true)
            try still.content.write(to: directory.appending(path: name + ".png"), options: .atomic)
        }
        let visible = sorted.compactMap(\.presentedMS).filter { $0 > 0 }.count
        let unit = orbit ? "frames" : "spp"
        let sizeLabel = "\(session.dimensions.width)x\(session.dimensions.height)"
        let elapsed = Int(finish.rounded())
        let line =
            "Argent result \(name) \(mode) \(sizeLabel) \(samples) \(unit) "
            + "\(visible)/\(sorted.count) shown \(elapsed) ms\n"
        FileHandle.standardOutput.write(Data(line.utf8))
        let completed = Set(output.map(\.shot))
        if let next = series.first(where: { !completed.contains($0.rawValue) }) {
            return next
        }
        stop()
        FileHandle.standardOutput.write(Data("Argent measurement complete\n".utf8))
        return nil
    }
}

/// Opt-in local lifecycle diagnostics used to check a packaged build.
func traceViewer(_ message: @autoclosure () -> String) {
    guard CommandLine.arguments.contains("--diagnostics") else { return }
    FileHandle.standardError.write(Data(("Argent " + message() + "\n").utf8))
}
