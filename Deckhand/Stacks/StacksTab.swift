import SwiftUI
import DeckhandKit

struct StacksTab: View {
    @Environment(AppModel.self) private var model
    @State private var selection: StackRef?

    var body: some View {
        NavigationSplitView {
            if let session = model.activeSession {
                StackListView(session: session, selection: $selection)
                    .id(session.id)
            } else {
                NoServerView()
            }
        } detail: {
            NavigationStack {
                if let session = model.activeSession, let selection {
                    StackDetailView(session: session, ref: selection) { self.selection = nil }
                        .id(selection)
                } else {
                    ContentUnavailableView("No Stack Selected", systemImage: "shippingbox",
                                           description: Text("Choose a stack to see its services and actions."))
                }
            }
        }
        .onChange(of: model.activeSession?.id) { selection = nil }
        #if DEBUG
        .task {
            // Screenshot hook: -DeckhandOpenStack <name>
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-DeckhandOpenStack"), index + 1 < arguments.count else { return }
            try? await Task.sleep(for: .seconds(1))
            selection = .local(arguments[index + 1])
        }
        .task {
            // Screenshot hook: -DeckhandAutoAction update:immich
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-DeckhandAutoAction"), index + 1 < arguments.count,
                  case let parts = arguments[index + 1].split(separator: ":"), parts.count == 2,
                  let action = StackAction(rawValue: String(parts[0])) else { return }
            try? await Task.sleep(for: .seconds(2))
            if let session = model.activeSession {
                await model.actions.perform(action, on: .local(String(parts[1])), in: session)
            }
        }
        #endif
    }
}

private struct NoServerView: View {
    @State private var showAddServer = false
    @Environment(AppModel.self) private var model

    var body: some View {
        ContentUnavailableView {
            Label("No Servers", systemImage: "server.rack")
        } description: {
            Text("Add your Dockge server to manage its stacks.")
        } actions: {
            Button("Add Server") { showAddServer = true }
                .buttonStyle(.glassProminent)
            Button("Explore the Demo") { model.startDemo() }
        }
        .navigationTitle("Stacks")
        .sheet(isPresented: $showAddServer) { AddServerFlow() }
    }
}
