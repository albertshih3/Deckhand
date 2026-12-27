import SwiftUI
import DeckhandKit

/// Searches stacks across every server.
struct SearchTab: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""

    struct Destination: Hashable {
        var server: UUID
        var ref: StackRef
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.allSessions) { session in
                    let matches = results(in: session)
                    if !matches.isEmpty {
                        Section(session.config.name) {
                            ForEach(matches) { stack in
                                NavigationLink(value: Destination(server: session.id, ref: stack.ref)) {
                                    StackRow(name: stack.name, status: stack.status, isManaged: stack.isManagedByDockge,
                                             agentName: nil, runningAction: nil, isPinned: false, showsStatus: true)
                                }
                            }
                        }
                    }
                }
            }
            .groupedListStyle()
            .overlay {
                if !query.isEmpty && model.allSessions.allSatisfy({ results(in: $0).isEmpty }) {
                    ContentUnavailableView.search(text: query)
                } else if query.isEmpty {
                    ContentUnavailableView("Search Stacks", systemImage: "magnifyingglass",
                                           description: Text("Find a stack on any of your servers."))
                }
            }
            .navigationTitle("Search")
            .searchable(text: $query, prompt: "Stacks")
            .navigationDestination(for: Destination.self) { destination in
                if let session = model.session(id: destination.server) {
                    StackDetailView(session: session, ref: destination.ref) {}
                }
            }
        }
    }

    private func results(in session: ServerSession) -> [StackSummary] {
        guard !query.isEmpty else { return [] }
        return model.visibleStacks(in: session).filter { $0.name.localizedCaseInsensitiveContains(query) }
    }
}
