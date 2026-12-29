import Argent
import RainScene
import SwiftUI
import Workshop

struct Inspector: View {
    @Bindable var session: Session
    var dismiss: () -> Void
    private enum Lens: Int { case thin, standard, macro, wide }

    private var mode: Binding<Lens> {
        Binding(
            get: {
                guard let design = session.camera.objective else { return .thin }
                if design == .wide { return .wide }
                return design == .standard ? .standard : .macro
            },
            set: { mode in
                switch mode {
                case .thin: session.camera.objective = nil
                case .standard: session.camera.objective = .standard
                case .macro: session.camera.objective = .macro
                case .wide: session.camera.objective = .wide
                }
                session.camera.fStop = max(minimumAperture, session.camera.fStop)
                session.invalidate()
            })
    }

    private var minimumAperture: Float {
        guard let lens = session.camera.objective else { return 1.4 }
        return ceil(lens.minimumFStop * 10) / 10
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("撮影設定").font(.headline)
                Spacer()
                Button("完了", action: dismiss).buttonStyle(.borderless).foregroundStyle(gold)
            }
            .padding(.horizontal, 21).padding(.vertical, 16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    switch session.choice.subject {
                    case .rain:
                        label("街の時間帯")
                        Picker("街の時間帯", selection: $session.choice.weather) {
                            Text("日中").tag(Weather.daylight)
                            Text("夕暮れ").tag(Weather.sunset)
                            Text("薄暮").tag(Weather.blue)
                            Text("夜").tag(Weather.midnight)
                        }.pickerStyle(.segmented).labelsHidden()
                        label("ガラスの水滴")
                        Picker("水滴の量", selection: $session.choice.rainfall) {
                            Text("乾いた窓").tag(0.0)
                            Text("少なめ").tag(0.63)
                            Text("多め").tag(1.79)
                        }.pickerStyle(.segmented).labelsHidden()
                        if session.choice.rainfall > 0 {
                            label("雨粒が流れる様子")
                            Picker("観察する時点", selection: $session.choice.instant) {
                                Text("静止").tag(-1)
                                ForEach(0...4, id: \.self) { sec in
                                    Text("\(sec)秒").tag(sec)
                                }
                            }.pickerStyle(.segmented).labelsHidden()
                            Text("時点を選ぶと、その瞬間の雨粒と車を立体で描き直します。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    case .glass(let subject):
                        label("光学実験")
                        if session.choice.subject.sameGlass {
                            Picker(
                                "グラスの中身",
                                selection: Binding(
                                    get: { subject }, set: { session.select(.glass($0)) }
                                )
                            ) {
                                Text("空").tag(OpticalStudy.fluted)
                                Text("水").tag(OpticalStudy.water)
                                Text("紅茶").tag(OpticalStudy.tea)
                                Text("氷入り").tag(OpticalStudy.iced)
                            }.pickerStyle(.segmented).labelsHidden()
                        }
                        Toggle("被写体の分散", isOn: $session.choice.dispersion)
                        Toggle("光源側からも集光を計算", isOn: $session.choice.focusLight)
                        Text(
                            subject == .prism
                                ? "遮光板の隙間から白色光を通しています。分散を切ると屈折率が波長によらず一定になります。"
                                : "窓から射す光をグラスに通します。光源側からの計算を切ると、机に集まる光は少ないサンプルでは見えにくくなります。"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                        if session.photonBytes > 0 {
                            Text(
                                String(
                                    format: "集光 %.1f MB · GPU %.2f 秒", Double(session.photonBytes) / 1e6,
                                    session.photonSeconds)
                            )
                            .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                        }
                    case .still(let subject):
                        label("光源")
                        Picker("光源", selection: $session.choice.light) {
                            ForEach(Lighting.allCases, id: \.self) { item in Text(item.title).tag(item) }
                        }.labelsHidden().pickerStyle(.segmented)
                        if subject.hasFilmGear {
                            label("被写体のカメラの絞り羽根")
                            Picker("被写体の絞り羽根", selection: $session.choice.opening) {
                                Text("小").tag(14)
                                Text("中").tag(48)
                                Text("開放").tag(100)
                            }.pickerStyle(.segmented).labelsHidden()
                        }
                        if subject.hasDrink {
                            Toggle("フォームミルク", isOn: $session.choice.milk)
                            Toggle("湯気", isOn: $session.choice.steam)
                        }
                    }
                    label("撮影レンズ")
                    Picker("撮影レンズ", selection: mode) {
                        Text("薄レンズ").tag(Lens.thin)
                        Text("8枚・広角").tag(Lens.wide)
                        Text("6枚・標準").tag(Lens.standard)
                        Text("6枚・接写").tag(Lens.macro)
                    }.labelsHidden().pickerStyle(.segmented)
                    if session.camera.objective != nil {
                        Text(
                            session.camera.objective == .wide
                                ? "広角用の絞りは F4.5 からです。操作を止めると8枚のレンズを通して描き直します。"
                                : "操作を止めると6枚のレンズを通して描き直します。24・35 mm には広角用をお使いください。"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        ForEach([24, 35, 50, 85, 135], id: \.self) { f in
                            let current = Int(session.camera.focalMM.rounded()) == f
                            Button {
                                session.camera.focalMM = Float(f)
                                if session.camera.focus <= Float(f) + 4 { session.camera.focusMM = Float(f) + 10 }
                                session.invalidate()
                            } label: {
                                Text("\(f)").font(.system(.body, design: .monospaced))
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .background(
                                        current ? gold.opacity(0.24) : .white.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 6))
                            }.buttonStyle(.plain)
                        }
                    }
                    adjustment("焦点距離", $session.camera.focalMM, session.focalRange, "%.1f mm", trace: true)
                    adjustment("絞り", $session.camera.fStop, minimumAperture...22, "F%.1f", trace: true)
                    adjustment(
                        "ピント", Binding(get: { session.camera.focus }, set: { session.camera.focusMM = $0 }),
                        session.focusLimits, "%.0f mm", trace: true)
                    Divider()
                    label("現像")
                    Picker("方式", selection: $session.printSettings.development) {
                        Text("フィルム").tag(Development.film)
                        Text("ベイヤー").tag(Development.bayer)
                    }.pickerStyle(.segmented).labelsHidden()
                    adjustment("露出", $session.printSettings.ev, -3...3, "%+.2f EV")
                    adjustment("暖かさ", $session.printSettings.temperature, -1...1, "%+.2f")
                    adjustment("彩度", $session.printSettings.saturation, 0...1.8, "%.2f")
                    adjustment(
                        session.printSettings.development == .film ? "粒状感" : "センサー感度", $session.printSettings.iso,
                        0...800, "%.0f")
                    adjustment("光の拡散", $session.printSettings.halo, 0...0.22, "%.3f")
                    Divider()
                    label("1画素あたりのサンプル数")
                    Picker("サンプル数", selection: $session.maximum) {
                        ForEach([32, 96, 256, 1024, 4096], id: \.self) { n in Text(String(n)).tag(n) }
                    }.pickerStyle(.segmented).labelsHidden()
                    Toggle("形状とガラスを高精細に描く", isOn: $session.choice.full)
                    Toggle("ノイズを抑える", isOn: $session.filter)
                    label("表示チャンネル")
                    Picker("表示", selection: $session.printSettings.channel) {
                        ForEach(Channel.allCases, id: \.self) { c in Text(c.title).tag(c) }
                    }.pickerStyle(.segmented).labelsHidden()
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(session.dimensions.width) × \(session.dimensions.height) px")
                        Text("三角形 \(session.triangleCount) 枚")
                        Text(String(format: "GPU %.2f ms / 回", session.milliseconds))
                    }.font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                .padding(21)
            }
        }
        .foregroundStyle(paper)
        .toggleStyle(.switch)
        .tint(gold)
    }

    private func label(_ title: String) -> some View {
        Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
    }

    private func adjustment(
        _ name: String, _ binding: Binding<Float>, _ range: ClosedRange<Float>,
        _ format: String, trace: Bool = false
    ) -> some View {
        VStack(spacing: 6) {
            HStack {
                Text(name)
                Spacer()
                Text(String(format: format, binding.wrappedValue)).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { binding.wrappedValue },
                    set: { x in
                        binding.wrappedValue = x
                        if trace { session.invalidate(interactive: true) }
                    }), in: range
            ).accessibilityLabel(name)
        }
    }
}
