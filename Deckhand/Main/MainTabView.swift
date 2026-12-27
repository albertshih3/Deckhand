import SwiftUI
import DeckhandKit

enum AppTab: Hashable {
    case stacks, activity, settings, search
}

/// Tab bar on iPhone; becomes a sidebar when there's room (iPhone Duo's inner display, iPad).
/// The Mac uses a three-column split view instead (`MacRootView`).
struct MainTabView: View {
    @Environment(AppModel.self) private var model
    @Environment(ActionCenter.self) private var actions
    @State private var selection: AppTab = .stacks
    @State private var searchRelay = SearchCommandRelay()

    var body: some View {
        content
            .environment(searchRelay)
            .focusedSceneValue(\.searchRelay, searchRelay)
            .onChange(of: searchRelay.requests) { selection = .stacks }
            #if DEBUG
            .onAppear {
                // Screenshot hooks: -DeckhandTab activity|settings|search
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-DeckhandTab"), index + 1 < arguments.count {
                    selection = ["activity": .activity, "settings": .settings, "search": .search][arguments[index + 1]] ?? .stacks
                }
            }
            .task {
                // Screenshot hook: -DeckhandAutoAction update:immich (works from any tab),
                // or -DeckhandAutoAction updateAll once the update check has run.
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-DeckhandAutoAction"), index + 1 < arguments.count,
                   arguments[index + 1] == "updateAll" {
                    try? await Task.sleep(for: .seconds(4))
                    if let session = model.activeSession { await model.updateAll(in: session) }
                    return
                }
                guard let index = arguments.firstIndex(of: "-DeckhandAutoAction"), index + 1 < arguments.count,
                      case let parts = arguments[index + 1].split(separator: ":"), parts.count == 2,
                      let action = StackAction(rawValue: String(parts[0])) else { return }
                try? await Task.sleep(for: .seconds(2))
                if let session = model.activeSession {
                    await actions.perform(action, on: .local(String(parts[1])), in: session)
                }
            }
            #endif
            .onChange(of: model.openActivityRequest) { _, request in
                if request != nil { selection = .activity }
            }
            .onAppear {
                // A Live Activity tap can cold-launch the app; open the Activity tab.
                if model.openActivityRequest != nil { selection = .activity }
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

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        MacRootView(selection: $selection)
        #else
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
        .minimizesTabBarOnScroll()
        #endif
    }
}

#if os(macOS)
/// Sections | list | detail, like Mail. (A split view nested in a sidebar `TabView` lays its
/// detail column out under the outer sidebar on macOS.) Settings is its own window.
private struct MacRootView: View {
    @Binding var selection: AppTab
    @Environment(AppModel.self) private var model
    @Environment(ActionCenter.self) private var actions
    @State private var stack: StackRef?
    @State private var activity: ActionCenter.Activity.ID?

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selection }, set: { if let value = $0 { selection = value } })) {
                Label("Stacks", systemImage: "shippingbox")
                    .tag(AppTab.stacks)
                Label("Activity", systemImage: "clock.arrow.circlepath")
                    .badge(actions.running.count)
                    .tag(AppTab.activity)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 190, max: 260)
        } content: {
            Group {
                switch selection {
                case .activity:
                    List(selection: $activity) { ActivitySections() }
                        .modifier(ActivityListChrome())
                default:
                    if let session = model.activeSession {
                        StackListView(session: session, selection: $stack)
                            .id(session.id)
                    } else {
                        NoServerView()
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 420)
        } detail: {
            NavigationStack {
                switch selection {
                case .activity:
                    if let activity {
                        ActivityDetailView(activityID: activity)
                            .id(activity)
                    } else {
                        ContentUnavailableView("No Activity Selected", systemImage: "clock")
                    }
                default:
                    if let session = model.activeSession, let stack {
                        StackDetailView(session: session, ref: stack) { self.stack = nil }
                            .id(stack)
                    } else {
                        ContentUnavailableView("No Stack Selected", systemImage: "shippingbox",
                                               description: Text("Choose a stack to see its services and actions."))
                    }
                }
            }
        }
        .onChange(of: model.activeSession?.id) { stack = nil }
        .onChange(of: model.openActivityRequest) { _, request in
            guard let request else { return }
            model.openActivityRequest = nil
            selection = .activity
            activity = request
        }
        .onAppear {
            if let request = model.openActivityRequest {
                model.openActivityRequest = nil
                selection = .activity
                activity = request
            }
        }
        #if DEBUG
        .task {
            // Screenshot hook: -DeckhandOpenStack <name>
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-DeckhandOpenStack"), index + 1 < arguments.count else { return }
            try? await Task.sleep(for: .seconds(1.5))
            stack = .local(arguments[index + 1])
        }
        #endif
    }
}
#endif

#Preview {
    MainTabView()
        .environment(AppModel.preview())
        .environment(AppModel.preview().actions)
        .environment(FavoritesStore())
        .environment(StackPreferences())
        .tint(.deckhandTeal)
}
