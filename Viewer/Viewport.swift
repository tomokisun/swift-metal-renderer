import SwiftUI
import MetalKit

private final class Display: MTKView {
    weak var gallery: Gallery?

    init(_ gallery: Gallery) {
        self.gallery = gallery
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        gallery.connect(self)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Display requires a gallery") }

    #if os(macOS)
        override func layout() {
            super.layout()
            gallery?.resize(self)
        }
        override func scrollWheel(with event: NSEvent) {
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.004 : 0.075
            gallery?.zoom(exp(event.scrollingDeltaY * scale))
        }
    #else
        override func layoutSubviews() {
            super.layoutSubviews()
            gallery?.resize(self)
        }
    #endif
}

#if os(macOS)
    struct Viewport: NSViewRepresentable {
        let gallery: Gallery
        func makeNSView(context: Context) -> MTKView { Display(gallery) }
        func updateNSView(_ view: MTKView, context: Context) {}
    }
#else
    struct Viewport: UIViewRepresentable {
        let gallery: Gallery
        func makeUIView(context: Context) -> MTKView { Display(gallery) }
        func updateUIView(_ view: MTKView, context: Context) {}
    }
#endif
