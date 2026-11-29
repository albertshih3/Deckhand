import SwiftUI
import DeckhandKit

enum AppTab: Hashable {
    case stacks, activity, settings, search
}

/// Tab bar on iPhone; becomes a sidebar when there's room (iPhone Duo's inner display, iPad).
struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionCenter.self) private var actions
    @State private var selection: AppTab = .stacks

    var body: some View {
        TabView(selection: $selection) {
            Tab("Stacks", systemImage: "shippingbox", value: AppTab.stacks) {
                StacksTab()
            }
            Tab("Activity", systemImage: "clock.arrow.circlepath", value: AppTab.activity) {
                ActivityView()
            }
            .badge(actions.running.count)
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsView()
            }
            Tab(value: AppTab.search, role: .search) {
                SearchTab()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        #if DEBUG
        .onAppear {
            // Screenshot hooks: -DeckhandTab activity|settings|search
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-DeckhandTab"), index + 1 < arguments.count {
                selection = ["activity": .activity, "settings": .settings, "search": .search][arguments[index + 1]] ?? .stacks
            }
        }
        .task {
            // Screenshot hook: -DeckhandAutoAction update:immich (works from any tab)
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-DeckhandAutoAction"), index + 1 < arguments.count,
                  case let parts = arguments[index + 1].split(separator: ":"), parts.count == 2,
                  let action = StackAction(rawValue: String(parts[0])) else { return }
            try? await Task.sleep(for: .seconds(2))
            if let session = model.activeSession {
                await actions.perform(action, on: .local(String(parts[1])), in: session)
            }
        }
        #endif
        .minimizesTabBarOnScroll()
        .onChange(of: model.openActivityRequest) { _, request in
            if request != nil { selection = .activity }
        }
        .sensoryFeedback(trigger: actions.completionCount) {
            actions.lastFailure != nil ? .error : .success
        }
        .alert(
            actions.lastFailure?.title ?? "",
            isPresented: Binding(get: { actions.lastFailure != nil }, set: { if !$0 { actions.dismissFailure() } })
        ) {
            Button("Show Details") {
                actions.dismissFailure()
                selection = .activity
            }
            Button("OK", role: .cancel) { actions.dismissFailure() }
        } message: {
            if case .failed(let message) = actions.lastFailure?.outcome { Text(message) }
        }
    }
}

#Preview {
    MainTabView()
        .environment(AppModel.preview())
        .environment(AppModel.preview().actions)
        .environment(FavoritesStore())
        .tint(.deckhandTeal)
}
