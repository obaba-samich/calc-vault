import SwiftUI

@main
struct CalculatorApp: App {
    @State private var app: AppState

    init() {
        Prefs.register()
        Temporary.wipe()
        #if DEBUG
        DemoData.prepareLaunch()
        #endif
        _app = State(initialValue: AppState())
    }

    var body: some Scene {
        WindowGroup { RootView().environment(app) }
    }
}

struct RootView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch app.screen {
            case .setup:
                SetupView().transition(.opacity)
            case .calculator:
                CalculatorView(model: app.calculator, onKey: app.keyPressed, onHoldEquals: app.unlockWithFace)
                    .transition(.opacity)
            case .gallery:
                if let gallery = app.gallery {
                    GalleryRoot()
                        .environment(gallery)
                        .environment(gallery.store)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }
            }
        }
        .preferredColorScheme(.dark)
        .alert("Something went wrong", isPresented: Binding(get: { app.problem != nil }, set: { if !$0 { app.problem = nil } })) {
            Button("OK") {}
        } message: { Text(app.problem ?? "") }
    }
}
