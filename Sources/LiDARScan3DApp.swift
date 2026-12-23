import SwiftUI

@main
struct LiDARScan3DApp: App {
    @State private var showSplash = true
    init() { ScanStore.clearTemp() }

    var body: some Scene {
        WindowGroup {
            ZStack {
                HomeView()
                if showSplash { SplashView().transition(.opacity).zIndex(1) }
            }
            .preferredColorScheme(.light)
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                    withAnimation(.easeOut(duration: 0.5)) { showSplash = false }
                }
            }
        }
    }
}
