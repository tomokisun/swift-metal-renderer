import SwiftUI
import LandscapeScenes
import MetalRenderer

extension Landscape {
    fileprivate var symbol: String {
        switch self {
        case .alpine: "mountain.2.fill"
        case .lagoon: "water.waves"
        case .cumulus: "cloud.fill"
        case .meadow: "leaf.fill"
        case .gravel: "circle.hexagongrid.fill"
        case .armillary: "globe"
        case .impact: "shippingbox.fill"
        }
    }
}

extension RenderMode {
    fileprivate var title: String {
        switch self {
        case .shaded: "カラー"
        case .normals: "法線"
        case .depth: "深度"
        case .shadows: "影"
        case .wireframe: "ワイヤーフレーム"
        }
    }
}

struct GalleryView: View {
    @State private var gallery = Gallery()
    @State private var showControls = true
    @State private var inspector = false
    @State private var showStats = false
    @State private var showScenes = false
    @State private var lastDrag: CGSize = .zero
    @State private var lastMagnification: CGFloat = 1
    @State private var document: PNGDocument?
    @State private var saving = false
    @State private var saveError: String?
    @Environment(\.scenePhase) private var phase
    @FocusState private var focused: Bool

    private var choices: [Landscape] { Landscape.allCases }
    private var index: Int { choices.firstIndex(of: gallery.selection) ?? 0 }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.ignoresSafeArea()
                viewport
                if showControls && gallery.failure == nil {
                    controls(small: geometry.size.width < 590, height: geometry.size.height)
                        .transition(.opacity)
                }
                if gallery.isLoading {
                    HStack(spacing: 14) {
                        ProgressView().controlSize(.small)
                        Text("\(gallery.selection.title) を生成中").font(.callout)
                    }
                    .padding(.horizontal, 20).padding(.vertical, 14).panel()
                }
                if let failure = gallery.failure {
                    ContentUnavailableView {
                        Label("描画できませんでした", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(failure).textSelection(.enabled)
                    } actions: {
                        Button("再試行") { Task { await gallery.load() } }
                    }
                    .background(.black.opacity(0.74))
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onKeyPress(phases: [.down, .repeat]) { key in handle(key) }
        .task(id: gallery.loadID) { await gallery.load() }
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .active { focused = true }
            gallery.isActive = phase == .active; gallery.syncDisplay()
        }
        .onChange(of: gallery.playing) { gallery.syncDisplay() }
        .onChange(of: gallery.moving) {
            gallery.invalidateFilm(); gallery.syncDisplay()
        }
        .onChange(of: gallery.denoise) { gallery.redraw() }
        .onChange(of: gallery.passLimit) {
            if gallery.passes > gallery.passLimit { gallery.invalidateFilm() }
            gallery.syncDisplay()
        }
        .onChange(of: gallery.scattering) { gallery.invalidateFilm(rebuild: true) }
        .onChange(of: gallery.mode) { gallery.redraw() }
        .onChange(of: gallery.exposure) { gallery.redraw() }
        .onChange(of: [
            gallery.elevation, gallery.azimuth, gallery.cloudCover, gallery.focalLength,
            gallery.fNumber, gallery.focusScale, gallery.dollyScale,
        ]) {
            gallery.invalidateFilm(rebuild: true)
        }
        .onChange(of: gallery.operatorSway) {
            gallery.invalidateFilm(); gallery.syncDisplay()
        }
        .onChange(of: gallery.cinema) { gallery.redraw() }
        .onChange(of: [gallery.grain, gallery.diffusion]) { gallery.redraw() }
        .fileExporter(
            isPresented: $saving, document: document, contentType: .png,
            defaultFilename: gallery.selection.rawValue
        ) { result in
            if case let .failure(error) = result { saveError = error.localizedDescription }
            document = nil
        }
        .alert("画像を保存できませんでした", isPresented: Binding(get: { saveError != nil }, set: { _ in saveError = nil })) {
            Button("閉じる", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
    }

    private var viewport: some View {
        Viewport(gallery: gallery)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { event in
                        focused = true
                        let delta = CGSize(
                            width: event.translation.width - lastDrag.width,
                            height: event.translation.height - lastDrag.height)
                        gallery.turn(delta)
                        lastDrag = event.translation
                    }
                    .onEnded { _ in lastDrag = .zero }
            )
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { event in
                        gallery.zoom(event.magnification / lastMagnification)
                        lastMagnification = event.magnification
                    }
                    .onEnded { _ in lastMagnification = 1 }
            )
            .onTapGesture {
                focused = true
                withAnimation(.easeOut(duration: 0.18)) {
                    if inspector { inspector = false } else { showControls.toggle() }
                }
            }
            .accessibilityLabel("3D ビュー。ドラッグで視点を変更、タップで操作パネルを切り替え")
    }

    private func controls(small: Bool, height: CGFloat) -> some View {
        @Bindable var state = gallery
        return VStack(spacing: 12) {
            if gallery.usePathTracing {
                HStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Image(systemName: "rays")
                        Text("\(gallery.passes) / \(gallery.passLimit) spp")
                            .font(.system(.caption, design: .monospaced))
                        if gallery.passes >= gallery.passLimit { Image(systemName: "checkmark") }
                    }.padding(.horizontal, 14).padding(.vertical, 9).panel()
                }.allowsHitTesting(false)
            } else if showStats && !small {
                HStack {
                    Spacer()
                    Text(statistics).font(.system(.caption, design: .monospaced))
                        .padding(.horizontal, 14).padding(.vertical, 8).panel()
                }.allowsHitTesting(false)
            }
            Spacer(minLength: 0)
            if inspector {
                HStack {
                    Spacer(minLength: 0)
                    ScrollView {
                        VStack(spacing: 12) {
                            HStack {
                                Text("描画設定").font(.headline)
                                Spacer()
                                icon("xmark", "設定を閉じる") { toggleInspector() }
                            }
                            Picker("画質", selection: $state.quality) {
                                Text("軽量").tag(RenderQuality.fast)
                                Text("標準").tag(RenderQuality.balanced)
                                Text("高精細").tag(RenderQuality.high)
                            }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("画質")
                            if gallery.hasRayTracing {
                                Picker(
                                    "描画方式",
                                    selection: Binding(get: { gallery.technique }, set: gallery.setTechnique)
                                ) {
                                    Text("ラスタ").tag(Technique.raster)
                                    if gallery.hasLiveTracing { Text("ライブ RT").tag(Technique.live) }
                                    Text("静止画 RT").tag(Technique.still)
                                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("描画方式")
                            }
                            if gallery.usePathTracing {
                                Picker("サンプル数", selection: $state.passLimit) {
                                    ForEach([32, 128, 512, 2048], id: \.self) { count in Text("\(count)").tag(count)
                                    }
                                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("サンプル数")
                                Toggle("ノイズ除去", isOn: $state.denoise)
                            } else if gallery.technique == .raster {
                                HStack {
                                    Text("表示")
                                    Spacer()
                                    Picker("表示", selection: $state.mode) {
                                        ForEach(RenderMode.allCases, id: \.self) { mode in
                                            Text(mode.title).tag(mode)
                                        }
                                    }.labelsHidden().fixedSize()
                                }
                            }
                            if gallery.selection == .impact && !gallery.playing {
                                slider(
                                    "時刻", value: Binding(get: { gallery.playbackTime }, set: gallery.seek),
                                    range: 0...8.99, unit: " 秒", precision: 2)
                            }
                            slider("太陽高度", value: $state.elevation, range: 1...86, unit: "°")
                            slider("方位", value: $state.azimuth, range: 0...360, unit: "°")
                            slider("露出", value: $state.exposure, range: -2...2, unit: " EV", precision: 1)
                            Divider()
                            cameraControls
                            if gallery.hasClouds {
                                slider("雲量", value: $state.cloudCover, range: 0...1, unit: "%", multiplier: 100)
                                Picker("雲の散乱", selection: $state.scattering) {
                                    Text("一次").tag(CloudLighting.single)
                                    Text("近似").tag(CloudLighting.approximate)
                                    Text("ニューラル").tag(CloudLighting.neural)
                                }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("雲の散乱")
                            }
                            Divider()
                            if !gallery.usePathTracing {
                                Toggle("カメラの自動移動", isOn: $state.moving)
                                Toggle("手持ちの揺れ", isOn: $state.operatorSway)
                            }
                            if !small && !gallery.usePathTracing { Toggle("描画情報を表示", isOn: $showStats) }
                            Text(statistics).font(.system(.caption2, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .font(.callout).toggleStyle(.switch).padding(18)
                    }
                    .frame(
                        maxWidth: 328,
                        maxHeight: max(110, min(gallery.usePathTracing ? 590 : 540, height - (small ? 189 : 130)))
                    )
                    .scrollBounceBehavior(.basedOnSize)
                    .panel()
                }.transition(.opacity.combined(with: .move(edge: .trailing)))
            }
            if small {
                VStack(spacing: 10) {
                    scenePicker
                    tools
                }
            } else {
                HStack(spacing: 12) {
                    scenePicker
                    Spacer(minLength: 0)
                    tools
                }
            }
        }
        .padding(small ? 12 : 22)
        .foregroundStyle(.white)
    }

    private var statistics: String {
        let view = "\(Int(gallery.resolution.width))×\(Int(gallery.resolution.height))"
        let perf =
            gallery.fps > 0
            ? String(format: "%.0f fps   %.1f ms", gallery.fps, gallery.gpuTime)
            : String(format: "GPU %.1f ms", gallery.gpuTime)
        return "\(view)   \(perf)   \(String(format: "%.2f",Double(gallery.triangles)/1e6))M △"
    }

    private var scenePicker: some View {
        HStack(spacing: 5) {
            icon("chevron.left", "前のシーン") { step(-1) }
            Button {
                showScenes.toggle()
            } label: {
                HStack(spacing: 11) {
                    Image(systemName: gallery.selection.symbol).font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(
                            String(format: "%02d / %02d", index + 1, choices.count) + "   "
                                + gallery.selection.rawValue.uppercased()
                        )
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.7))
                        Text(gallery.selection.title).font(.system(size: 15, weight: .semibold))
                    }
                    .frame(minWidth: 107, alignment: .leading).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(gallery.selection.title)
            .accessibilityHint("シーンを選択")
            .popover(isPresented: $showScenes, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(choices, id: \.self) { choice in
                        Button {
                            gallery.selection = choice
                            showScenes = false
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: choice.symbol).frame(width: 25)
                                Text(choice.title)
                                Spacer()
                                if gallery.selection == choice { Image(systemName: "checkmark") }
                            }
                            .frame(width: 198, height: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel(choice.title)
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .presentationCompactAdaptation(.popover)
            }
            icon("chevron.right", "次のシーン") { step(1) }
        }
        .padding(6).panel()
    }

    private var tools: some View {
        HStack(spacing: 4) {
            icon(gallery.playing ? "pause.fill" : "play.fill", gallery.playing ? "一時停止" : "再生") {
                gallery.togglePlayback()
            }
            icon("arrow.counterclockwise", "初期状態に戻す") { gallery.reset() }
            icon("camera", "PNG を保存") { exportImage() }
                .disabled(gallery.isLoading || (gallery.usePathTracing && gallery.passes == 0))
            Divider().frame(height: 20).padding(.horizontal, 5)
            icon("slider.horizontal.3", "描画設定", selected: inspector) { toggleInspector() }
            icon("viewfinder", "操作パネルを隠す") {
                withAnimation {
                    inspector = false; showControls = false
                }
            }
        }
        .padding(6).panel()
    }

    private var cameraControls: some View {
        @Bindable var state = gallery
        return VStack(alignment: .leading, spacing: 12) {
            Text("焦点距離（mm）").font(.caption).foregroundStyle(.secondary)
            Picker("焦点距離", selection: $state.focalLength) {
                Text("標準").tag(Float.zero)
                ForEach(Lens.focalLengths, id: \.self) { mm in Text("\(Int(mm))").tag(mm) }
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("焦点距離")
            if gallery.focalLength > 0 {
                slider(
                    "被写体まで", value: $state.dollyScale, range: 0.5...2, unit: " m", precision: 2,
                    multiplier: gallery.subjectDistance / gallery.dollyScale)
                if gallery.usePathTracing {
                    slider("絞り  F", value: $state.fNumber, range: 1.2...16, unit: "", precision: 1)
                    slider(
                        "ピント", value: $state.focusScale, range: 0.5...2, unit: " m", precision: 2,
                        multiplier: gallery.subjectDistance)
                } else {
                    Text("絞りとピントは静止画 RT で調整できます。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Toggle("フィルム調", isOn: $state.cinema)
            if gallery.cinema {
                slider(
                    "光のにじみ", value: $state.diffusion, range: 0...0.22,
                    unit: " %", precision: 1, multiplier: 100)
                slider("粒状感", value: $state.grain, range: 0...0.028, unit: " %", precision: 1, multiplier: 100)
            }
        }
    }

    private func slider(
        _ name: String, value: Binding<Float>, range: ClosedRange<Float>,
        unit: String, precision: Int = 0, multiplier: Float = 1
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(name)
                Spacer()
                Text(String(format: "%.*f", precision, value.wrappedValue * multiplier) + unit)
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            Slider(value: value, in: range).tint(.white).accessibilityLabel(name)
        }
    }

    private func icon(
        _ symbol: String, _ title: String, selected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                .frame(width: 44, height: 44).contentShape(Circle())
                .background(.white.opacity(selected ? 0.18 : 0), in: Circle())
        }
        .buttonStyle(.plain).help(title).accessibilityLabel(title)
        .hoverEffectIfSupported()
    }

    private func step(_ amount: Int) {
        gallery.selection = choices[(index + amount + choices.count) % choices.count]
        focused = true
    }

    private func toggleInspector() {
        withAnimation(.easeOut(duration: 0.18)) { inspector.toggle() }
    }

    private func exportImage() {
        do { document = try gallery.png(); saving = true } catch { saveError = error.localizedDescription }
    }

    private func handle(_ event: KeyPress) -> KeyPress.Result {
        switch event.key {
        case .leftArrow: step(-1)
        case .rightArrow: step(1)
        case .space: gallery.togglePlayback()
        case .escape: inspector = false; showControls = true
        default:
            switch event.characters.lowercased() {
            case "w": gallery.move(right: 0, forward: 0.035)
            case "s": gallery.move(right: 0, forward: -0.035)
            case "a": gallery.move(right: -0.035, forward: 0)
            case "d": gallery.move(right: 0.035, forward: 0)
            case "r": gallery.reset()
            case "h": showControls.toggle()
            case "t": gallery.setTechnique(gallery.usePathTracing ? .raster : .still)
            case "l": gallery.setTechnique(gallery.technique == .live ? .raster : .live)
            case "i": showControls = true; toggleInspector()
            default: return .ignored
            }
        }
        return .handled
    }
}

extension View {
    fileprivate func panel() -> some View {
        background(Color.black.opacity(0.42))
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 21, style: .continuous).stroke(.white.opacity(0.16), lineWidth: 0.7)
            )
            .shadow(color: .black.opacity(0.14), radius: 15, y: 5)
    }

    @ViewBuilder fileprivate func hoverEffectIfSupported() -> some View {
        #if os(iOS)
            hoverEffect(.highlight)
        #else
            self
        #endif
    }
}
