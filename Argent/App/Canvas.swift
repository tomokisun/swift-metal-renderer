import MetalKit
import SwiftUI
import Workshop
import Argent

private final class PlateView: MTKView {
    weak var controller: Session?
    init(_ session: Session) {
        controller = session
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        session.connect(self)
    }
    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Use PlateView.init(_:)") }
    #if os(macOS)
        override func layout() {
            super.layout()
            controller?.layout(self)
        }
        override func scrollWheel(with event: NSEvent) {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.003 : 0.06
            controller?.zoom(exp(event.scrollingDeltaY * scale))
        }
    #else
        override func layoutSubviews() {
            super.layoutSubviews()
            controller?.layout(self)
        }
    #endif
}

#if os(macOS)
    struct Viewfinder: NSViewRepresentable {
        let control: Session
        func makeNSView(context: Context) -> MTKView { PlateView(control) }
        func updateNSView(_ nsView: MTKView, context: Context) {}
    }
#else
    struct Viewfinder: UIViewRepresentable {
        let control: Session
        func makeUIView(context: Context) -> MTKView { PlateView(control) }
        func updateUIView(_ uiView: MTKView, context: Context) {}
    }
#endif

struct ImageArea: View {
    @Bindable var session: Session
    @State private var previous = CGSize.zero
    @State private var scale: CGFloat = 1
    var body: some View {
        ZStack {
            Viewfinder(control: session)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 4).onChanged { e in
                        session.hold = true
                        session.orbit(
                            CGSize(
                                width: e.translation.width - previous.width,
                                height: e.translation.height - previous.height))
                        previous = e.translation
                    }.onEnded { _ in
                        previous = .zero; session.hold = false
                    }
                )
                .simultaneousGesture(
                    MagnifyGesture().onChanged { e in
                        session.hold = true
                        session.zoom(e.magnification / scale)
                        scale = e.magnification
                    }.onEnded { _ in
                        scale = 1; session.hold = false
                    }
                )
                .simultaneousGesture(SpatialTapGesture().onEnded { session.focus($0.location) })
                .accessibilityLabel("被写体。ドラッグで回転、タップでピント合わせ")
            if let focus = session.focusPoint {
                ZStack {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(.yellow, lineWidth: 1.5)
                    Circle().fill(.yellow).frame(width: 4, height: 4)
                }
                .frame(width: 42, height: 42).position(focus).allowsHitTesting(false)
            }
            if session.loading {
                HStack(spacing: 11) {
                    ProgressView().controlSize(.small)
                    Text(session.choice.subject.optical && session.choice.focusLight ? "屈折と集光を計算中" : "光線追跡を準備中")
                        .font(.callout)
                }.padding(16).background(.regularMaterial, in: Capsule())
            }
            if let error = session.error {
                VStack(spacing: 15) {
                    Image(systemName: "exclamationmark.triangle").font(.title)
                    Text(error).multilineTextAlignment(.center).textSelection(.enabled)
                    Button("もう一度読み込む") { Task { await session.reload() } }
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity).background(.black.opacity(0.8))
            }
        }
        .clipped()
    }
}
