import AppKit
import Foundation
import Observation
import SwiftUI

private struct Pair: Decodable {
    let id, a, b: String
}

private struct Truth: Decodable {
    let id, correct: String
}

private struct Choice: Encodable {
    let id: String
    let answer: String
}

private struct Responses: Encodable {
    let observer = "human"
    let trials: [Choice]
}

private enum StudyError: Error { case invalidDeck }

private func read<T: Decodable>(_ name: String) throws -> T {
    guard let root = Bundle.main.resourceURL else { throw StudyError.invalidDeck }
    return try JSONDecoder().decode(T.self, from: Data(contentsOf: root.appending(path: name)))
}

@Observable @MainActor
private final class Study {
    enum Phase { case welcome, trial, completed, failed }

    private var order = [Pair]()
    private var answers = [Choice]()
    private var swapSides = false
    private(set) var left: NSImage?
    private(set) var right: NSImage?
    private(set) var step = 0
    private(set) var count = 0
    private(set) var score = 0
    private(set) var phase = Phase.welcome
    private(set) var message = ""
    var selection: String?

    init() {
        do {
            order = try read("Deck/pairs.json")
            count = order.count
            guard [20, 40].contains(count), Set(order.map(\.id)).count == count else {
                throw StudyError.invalidDeck
            }
            if CommandLine.arguments.contains("--validate") {
                let key: [Truth] = try read("key.json")
                guard Set(order.map(\.id)) == Set(key.map(\.id)), key.count == count,
                    key.filter({ $0.correct == "a" }).count == count / 2
                else { throw StudyError.invalidDeck }
                for pair in order {
                    for file in [pair.a, pair.b] {
                        let image = try load(file)
                        guard image.isValid, image.representations.first?.pixelsWide == 960,
                            image.representations.first?.pixelsHigh == 540
                        else { throw StudyError.invalidDeck }
                    }
                }
                print("Verified \(count) pairs. No participant data created.")
                exit(0)
            }
        } catch {
            if CommandLine.arguments.contains("--validate") { exit(1) }
            fail(error)
        }
    }

    func start() {
        guard phase == .welcome else { return }
        order.shuffle()
        swapSides = .random()
        showNext()
    }

    private func fail(_ error: Error) {
        message = error.localizedDescription
        phase = .failed
    }

    private func load(_ file: String) throws -> NSImage {
        guard let url = Bundle.main.resourceURL?.appending(path: "Deck/\(file)"),
            let image = NSImage(contentsOf: url)
        else { throw StudyError.invalidDeck }
        return image
    }

    private func showNext() {
        do {
            step = answers.count + 1
            selection = nil
            let pair = order[step - 1]
            left = try load(swapSides ? pair.b : pair.a)
            right = try load(swapSides ? pair.a : pair.b)
            phase = .trial
        } catch { fail(error) }
    }

    func advance() {
        guard phase == .trial, let selection else { return }
        let answer = swapSides ? (selection == "a" ? "b" : "a") : selection
        answers.append(Choice(id: order[step - 1].id, answer: answer))
        if answers.count < count {
            showNext()
            return
        }
        do {
            let out = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "PhotoResponses")
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let session = out.appending(path: "response-\(UUID().uuidString).json")
            let data = try JSONEncoder().encode(Responses(trials: answers))
            try data.write(to: session, options: .atomic)
            // Open the answer key only after all choices have been saved.
            let key: [Truth] = try read("key.json")
            score = answers.reduce(0) { total, item in
                total + (key.contains(where: { $0.id == item.id && $0.correct == item.answer }) ? 1 : 0)
            }
            left = nil
            right = nil
            phase = .completed
        } catch { fail(error) }
    }
}

private struct StudyView: View {
    @State private var study = Study()
    private let accent = Color(red: 0.51, green: 0.85, blue: 0.75)

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text("RIDGELINE    /    視覚評価")
                    .font(.system(.caption, design: .monospaced, weight: .medium)).tracking(1.5)
                    .foregroundStyle(.secondary)
                Spacer()
                if study.phase == .trial {
                    Text("\(study.step)  /  \(study.count)").monospacedDigit()
                }
            }
            Spacer(minLength: 0)
            switch study.phase {
            case .welcome:
                Text("どちらが実写ですか？").font(.largeTitle.bold())
                Text("各組にはカメラで撮影した写真と、3Dで描いた画像が1枚ずつあります。\n構図や場所は同一ではありません。実写だと思う方を選んでください。")
                    .font(.title3).lineSpacing(6)
                Text(
                    "全\(study.count)問です。答えは最後にまとめて確認できます。\n回答のみをこのMacのPhotoResponsesに保存し、評価に使います。\n氏名や端末情報は記録しません。途中で閉じると回答は保存されません。"
                )
                .lineSpacing(5).foregroundStyle(.secondary)
                Button("同意して始める") { study.start() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large).buttonStyle(.borderedProminent)
            case .trial:
                ProgressView(value: Double(study.step - 1), total: Double(study.count))
                Text("実写の写真を選んでください").font(.title2.bold())
                HStack(spacing: 16) {
                    option("a", image: study.left)
                    option("b", image: study.right)
                }
                HStack {
                    Text("A または B で選択  ·  Return で決定").foregroundStyle(.secondary)
                    Spacer()
                    Button(study.step == study.count ? "回答を保存して結果を見る" : "次へ") {
                        study.advance()
                    }
                    .keyboardShortcut(.defaultAction).controlSize(.large)
                    .buttonStyle(.borderedProminent).disabled(study.selection == nil)
                }
            case .completed:
                Text("実写を選べたのは \(study.score) / \(study.count) 組").font(.largeTitle.bold())
                Text("ありがとうございました。回答をこのMacに保存しました。").foregroundStyle(.secondary)
                HStack {
                    Button("写真の出典") {
                        if let file = Bundle.main.url(forResource: "Credits", withExtension: "html") {
                            NSWorkspace.shared.open(file)
                        }
                    }
                    Button("閉じる") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
                }
            case .failed:
                Text("試験を続けられません").font(.title2.bold())
                Text(study.message)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(36)
        .frame(minWidth: 840, minHeight: 540)
        .background(Color(white: 0.115))
        .preferredColorScheme(.dark)
        .tint(accent)
    }

    private func option(_ side: String, image: NSImage?) -> some View {
        Button {
            study.selection = side
        } label: {
            VStack(spacing: 12) {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay(Rectangle().strokeBorder(study.selection == side ? accent : .clear, lineWidth: 3))
                }
                Text(side.uppercased()).font(.title3.monospaced().bold())
                    .foregroundStyle(study.selection == side ? accent : .white)
            }
        }
        .buttonStyle(.plain)
        .keyboardShortcut(side == "a" ? "a" : "b", modifiers: [])
    }
}

@main
struct PhotoStudy: App {
    var body: some Scene {
        Window("実写識別試験", id: "study") { StudyView() }
            .defaultSize(width: 1410, height: 760)
            .windowResizability(.contentMinSize)
            .windowStyle(.hiddenTitleBar)
    }
}
