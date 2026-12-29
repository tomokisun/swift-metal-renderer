import SwiftUI

@main
struct RidgelineApp: App {
    var body: some Scene {
        WindowGroup("Ridgeline") {
            GalleryView()
                .preferredColorScheme(.dark)
                #if os(macOS)
                    .frame(minWidth: 680, minHeight: 440)
                #endif
        }
        #if os(macOS)
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1280, height: 800)
        #endif
    }
}
