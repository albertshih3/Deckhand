import SwiftUI
import DeckhandKit

@main
struct DeckhandApp: App {
    @State private var model = AppModel.make()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(model.actions)
                .environment(model.favorites)
                .environment(model.preferences)
        }
        #if os(macOS)
        .defaultSize(width: 1100, height: 740)
        #endif
        .commands {
            SidebarCommands()
            DeckhandCommands(actions: model.actions)
        }

        WindowGroup("Stack", id: "stack", for: StackWindowID.self) { $id in
            StackWindow(id: id)
                .environment(model)
                .environment(model.actions)
                .environment(model.favorites)
                .environment(model.preferences)
        }
        #if os(macOS)
        .defaultSize(width: 520, height: 680)
        #endif

        #if os(macOS)
        Settings {
            SettingsView()
                .appearance()
                .frame(width: 480, height: 560)
                .environment(model)
                .environment(model.actions)
                .environment(model.favorites)
                .environment(model.preferences)
        }
        #endif
    }
}

/// One stack in its own window (Open in New Window).
private struct StackWindow: View {
    let id: StackWindowID?
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        NavigationStack {
            if let id, let session = model.session(id: id.server) {
                StackDetailView(session: session, ref: id.ref) { dismissWindow() }
            } else {
                ContentUnavailableView("Stack Not Found", systemImage: "shippingbox")
            }
        }
        .appearance()
    }
}
