import SwiftUI

@main
struct NinebotDebugApp: App {
    @State private var showSplash = true

    var body: some Scene {
        WindowGroup {
            ZStack {
                RootView()
                if showSplash {
                    GlitchSplashView {
                        withAnimation(.easeOut(duration: 0.24)) { showSplash = false }
                    }
                    .transition(.opacity)
                    .zIndex(1)
                }
            }
        }
    }
}
