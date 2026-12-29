import MetalKit
import SwiftUI

private struct Display: UIViewRepresentable {
    let lab: Lab

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        lab.connect(view)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}

@main
struct RidgelineLab: App {
    @State private var lab = Lab()
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Ridgeline").font(.title2.bold())
                    Spacer()
                    Text("METAL  /  \(lab.options.width) × \(lab.options.height)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                Display(lab: lab)
                    .aspectRatio(CGFloat(lab.options.width) / CGFloat(lab.options.height), contentMode: .fit)
                    .frame(maxHeight: 340)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Text(lab.status).font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(lab.rows, id: \.self) { row in Text(row).font(.caption.monospaced()) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    ForEach(RunMode.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { Task { await lab.run(mode) } }
                    }
                }
                .buttonStyle(.bordered)
                .disabled(lab.running)
            }
            .padding()
            .preferredColorScheme(.dark)
            .task { if let mode = lab.options.mode { await lab.run(mode) } }
        }
    }
}
