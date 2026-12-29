import Argent
import SwiftUI
import Workshop

@main
struct ArgentApp: App {
    init() { traceViewer("app started") }
    var body: some Scene {
        WindowGroup("Argent") {
            Studio().preferredColorScheme(.dark)
                #if os(macOS)
                    .frame(minWidth: 760, minHeight: 570)
                #endif
        }
        #if os(macOS)
            .defaultLaunchBehavior(.presented)
            .defaultSize(width: 1300, height: 920)
            .windowStyle(.hiddenTitleBar)
        #endif
    }
}

let paper = SwiftUI.Color(red: 0.945, green: 0.936, blue: 0.90)
let gold = SwiftUI.Color(red: 1.0, green: 0.742, blue: 0.36)
let ink = SwiftUI.Color(red: 0.063, green: 0.065, blue: 0.069)

extension Lighting {
    var title: String {
        switch self {
        case .window: "窓辺"
        case .studio: "スタジオ"
        case .warm: "斜光"
        case .cool: "青い光"
        case .dusk: "夕暮れ"
        }
    }
}

extension Channel {
    var title: String {
        switch self {
        case .photo: "写真"
        case .normals: "法線"
        case .color: "反射色"
        case .depth: "奥行き"
        case .roughness: "粗さ"
        }
    }
}

extension Shoot {
    var symbol: String {
        switch self {
        case .desk: "film"
        case .rangefinder: "camera"
        case .front: "camera.aperture"
        case .mechanism: "dial.medium"
        case .porcelain: "cup.and.saucer"
        case .crema: "circle.dotted"
        case .morning: "sunrise"
        case .citrus: "leaf"
        case .catalogue: "camera.viewfinder"
        case .bistro: "mug"
        case .night: "moon.stars"
        }
    }
}

extension StudioShot {
    var symbol: String {
        switch self {
        case .still(let photo): photo.symbol
        case .rain: "cloud.rain"
        case .glass(.prism): "triangle"
        case .glass(.fluted): "waterbottle"
        case .glass(.water): "drop"
        case .glass(.tea): "drop.fill"
        case .glass(.iced): "snowflake"
        case .glass(.melt): "magnifyingglass"
        }
    }
}

private struct Studio: View {
    @State private var session = Session()
    @State private var settings = false
    @State private var immersive = false
    @State private var document: PhotoDocument?
    @State private var showExport = false
    @State private var exportError: String?
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool

    var body: some View {
        GeometryReader { bounds in
            let compact = bounds.size.width < 695
            let horizontal = bounds.size.height < 470
            VStack(spacing: 0) {
                if !immersive && !horizontal { top(compact: compact) }
                ZStack(alignment: .topTrailing) {
                    ImageArea(session: session)
                    if immersive || horizontal {
                        action(
                            immersive ? "arrow.down.right.and.arrow.up.left" : "slider.horizontal.3",
                            immersive ? "パネルを表示" : "撮影設定"
                        ) { if immersive { immersive = false } else { settings = true } }
                        .background(.thinMaterial, in: Circle()).padding(10)
                    }
                }
                if !immersive {
                    #if os(iOS)
                        if compact { meter.padding(.horizontal, 18).frame(height: 42) }
                    #endif
                    topics(compact: compact, width: bounds.size.width)
                }
            }
            .background(ink)
            .disabled(session.exportProgress != nil)
            .overlay {
                if let progress = session.exportProgress {
                    ZStack {
                        SwiftUI.Color.black.opacity(0.46).ignoresSafeArea()
                        VStack(alignment: .leading, spacing: 14) {
                            HStack {
                                Text("高精細 " + session.exportName).font(.headline)
                                Spacer()
                                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                            }
                            ProgressView(value: progress).tint(gold)
                            HStack {
                                Text(
                                    String(
                                        format: "%d × %d · %d spp", session.fullSize.width, session.fullSize.height,
                                        session.maximum)
                                )
                                .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                                Spacer()
                                Button("中止") { session.stopExport() }.buttonStyle(.borderless).foregroundStyle(gold)
                            }
                        }
                        .padding(20).frame(maxWidth: 320)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 19))
                    }
                }
            }
        }
        #if os(macOS)
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onKeyPress { key in
                if session.exportProgress != nil {
                    if key.key == .escape { session.stopExport() }
                    return .handled
                }
                switch key.key {
                case .leftArrow: step(-1)
                case .rightArrow: step(1)
                case .space: session.stopped.toggle(); session.wake()
                case .escape: immersive = false; settings = false
                default:
                    switch key.characters.lowercased() {
                    case "r": session.home()
                    case "i": settings.toggle()
                    case "h": immersive.toggle()
                    default: return .ignored
                    }
                }
                return .handled
            }
        #endif
        .task(id: session.choice) { await session.reload() }
        .onChange(of: phase, initial: true) { previous, value in
            traceViewer("phase \(previous) -> \(value)")
            #if os(macOS)
                session.isFront = value != .background
                if value == .active { focused = true }
            #else
                session.isFront = value == .active
            #endif
            if value == .background && previous != value { session.suspend() }
            session.wake()
        }
        .onDisappear { session.suspend() }
        .onChange(of: session.printSettings.development) { session.redisplay() }
        .onChange(of: session.printSettings.channel) { session.redisplay() }
        .onChange(of: [
            session.printSettings.ev, session.printSettings.iso, session.printSettings.halo,
            session.printSettings.temperature, session.printSettings.saturation,
        ]) { session.redisplay() }
        .onChange(of: session.maximum) { session.wake() }
        .onChange(of: session.filter) { session.redisplay() }
        .tint(gold)
        .foregroundStyle(paper)
        .sheet(isPresented: $settings) {
            Inspector(session: session, dismiss: { settings = false })
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
                #if os(macOS)
                    .frame(width: 375, height: 620)
                #endif
        }
        .fileExporter(
            isPresented: $showExport, document: document, contentType: document?.type ?? .png,
            defaultFilename: "Argent-" + session.choice.subject.rawValue
        ) { result in
            if case let .failure(failure) = result { exportError = failure.localizedDescription }
            document = nil
        }
        .alert("書き出しできませんでした", isPresented: Binding(get: { exportError != nil }, set: { _ in exportError = nil })) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
    }

    private func subjectButton(_ item: StudioShot) -> some View {
        Button {
            session.select(item)
        } label: {
            Label(item.title, systemImage: item == session.choice.subject ? "checkmark" : item.symbol)
        }
    }

    private func top(compact: Bool) -> some View {
        HStack(spacing: compact ? 1 : 7) {
            Menu {
                Section("撮影") {
                    ForEach(StudioShot.standard) { topic in subjectButton(topic) }
                }
                Section("光学実験") {
                    ForEach(StudioShot.experiments) { topic in subjectButton(topic) }
                    subjectButton(.rain)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "camera.aperture").font(.system(size: 19, weight: .medium)).foregroundStyle(
                        gold)
                    Text("ARGENT").font(.system(size: compact ? 13 : 16, weight: .bold)).tracking(2.7)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).foregroundStyle(
                        .secondary)
                }.contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("構図を選択")
            Spacer(minLength: 3)
            if !compact { meter.frame(maxWidth: 400); Spacer(minLength: 10) }
            action("arrow.counterclockwise", "構図を戻す") { session.home() }
            action("slider.horizontal.3", "撮影設定") { settings = true }
            Menu {
                Button("表示中のPNGを保存", systemImage: "photo") { export() }
                Divider()
                Section("高精細 · 長辺3840 px · \(session.maximum) spp") {
                    Button("PNGを現像", systemImage: "camera.aperture") { render(raw: false) }
                    Button("線形OpenEXRを保存", systemImage: "square.3.layers.3d") { render(raw: true) }
                }
            } label: {
                Image(systemName: "square.and.arrow.up").font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44).contentShape(Circle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(paper)
            .disabled(session.progress == 0 || session.loading || session.adjusting)
            .accessibilityLabel("書き出す").help("書き出す")
            action("arrow.up.left.and.arrow.down.right", "全画面表示") { immersive = true }
        }
        .padding(.leading, compact ? 18 : 26)
        .padding(.trailing, compact ? 9 : 19)
        .frame(height: compact ? 53 : 60)
    }

    private var meter: some View {
        HStack(spacing: 11) {
            Text(String(format: "%.0f mm", session.camera.focalMM))
            Text(String(format: "F%.1f", session.camera.fStop))
            Text(String(format: "%.2f m", session.camera.focus * 0.001))
            Spacer(minLength: 4)
            Button {
                session.stopped.toggle()
                session.wake()
            } label: {
                HStack(spacing: 7) {
                    let done = session.progress >= session.maximum
                    ZStack {
                        Circle().stroke(paper.opacity(0.17), lineWidth: 1.3)
                        Circle().trim(from: 0, to: min(1, CGFloat(session.progress) / CGFloat(session.maximum)))
                            .stroke(gold, style: StrokeStyle(lineWidth: 1.3, lineCap: .round)).rotationEffect(
                                .degrees(-90))
                        Image(systemName: done ? "checkmark" : session.stopped ? "play.fill" : "pause.fill")
                            .font(.system(size: 8.5, weight: .semibold)).foregroundStyle(done ? gold : paper)
                    }.frame(width: 17, height: 17)
                    Text(session.adjusting ? "調整中" : "\(session.progress) spp")
                }.frame(minHeight: 34).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .disabled(session.progress >= session.maximum || session.loading || session.adjusting)
                .accessibilityLabel(
                    session.progress >= session.maximum ? "描画完了" : session.stopped ? "描画を再開" : "描画を一時停止"
                )
                .accessibilityValue("\(session.progress) / \(session.maximum)")
        }
        .font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
        .lineLimit(1).minimumScaleFactor(0.75)
    }

    private func topics(compact: Bool, width: CGFloat) -> some View {
        let space: CGFloat = compact ? 4 : 6
        let unit: CGFloat = compact ? 59 : min(92, max(60, (width - 152) / CGFloat(StudioShot.allCases.count)))
        let count = CGFloat(StudioShot.allCases.count)
        let padding: CGFloat = compact ? 9 : 22
        let fit = unit * count + space * (count - 1) + padding * 2 <= width
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: space) {
                    ForEach(StudioShot.allCases) { topic in
                        let selected = topic == session.choice.subject
                        Button {
                            session.select(topic)
                        } label: {
                            VStack(spacing: 6) {
                                Image(systemName: topic.symbol).font(.system(size: compact ? 17 : 19))
                                Text(topic.title).font(.system(size: compact ? 10 : 12, weight: .medium))
                                    .lineLimit(1).minimumScaleFactor(0.72)
                            }
                            .frame(width: unit, height: 53)
                            .foregroundStyle(selected ? gold : paper.opacity(0.66))
                            .background(
                                selected ? gold.opacity(0.105) : .clear, in: RoundedRectangle(cornerRadius: 11)
                            )
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(topic.title)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .id(topic)
                    }
                }
                .padding(.horizontal, padding)
                .frame(minWidth: fit ? width : 0)
            }.scrollIndicators(.hidden).scrollDisabled(fit)
                .frame(height: compact ? 63 : 73)
                .onChange(of: session.choice.subject, initial: true) { _, shot in
                    guard !fit else { return }
                    withAnimation(.easeOut(duration: 0.19)) { proxy.scrollTo(shot, anchor: .center) }
                }
                .onChange(of: width) {
                    if !fit { proxy.scrollTo(session.choice.subject, anchor: .center) }
                }
        }
    }

    private func action(_ symbol: String, _ name: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(name).help(name)
    }

    private func step(_ delta: Int) {
        let all = StudioShot.allCases, i = StudioShot.allCases.firstIndex(of: session.choice.subject) ?? 0
        session.select(all[(i + delta + all.count) % all.count])
    }

    private func render(raw: Bool) {
        session.renderPrint(raw: raw) { result in
            switch result {
            case let .success(file):
                document = file
                showExport = true
            case let .failure(problem):
                exportError = problem.localizedDescription
            }
        }
    }

    private func export() {
        do {
            document = try session.export()
            showExport = true
        } catch { exportError = error.localizedDescription }
    }
}
