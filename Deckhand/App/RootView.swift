import SwiftUI
import DeckhandKit

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(StorageKeys.accent) private var accent: AccentChoice = .teal
    @AppStorage(StorageKeys.theme) private var theme: ThemeChoice = .system
    @AppStorage(StorageKeys.completedOnboarding) private var hasCompletedOnboarding = false
    @AppStorage(StorageKeys.lastWhatsNew) private var lastWhatsNewVersion = ""
    @State private var showWhatsNew = false

    var body: some View {
        content
            .tint(accent.color)
            .preferredColorScheme(theme.colorScheme)
            .sheet(isPresented: $showWhatsNew) {
                WhatsNewSheet(release: .current) {
                    lastWhatsNewVersion = WhatsNewRelease.current.version
                    showWhatsNew = false
                }
                .tint(accent.color)
            }
            .onAppear {
                if hasCompletedOnboarding, model.mode == .live, lastWhatsNewVersion != WhatsNewRelease.current.version {
                    showWhatsNew = true
                }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active: model.sceneBecameActive()
                case .background: Task { await model.sceneEnteredBackground() }
                default: break
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if hasCompletedOnboarding || model.mode != .live {
            MainTabView()
        } else {
            OnboardingFlow {
                lastWhatsNewVersion = WhatsNewRelease.current.version
                withAnimation(.smooth) { hasCompletedOnboarding = true }
            }
        }
    }
}
