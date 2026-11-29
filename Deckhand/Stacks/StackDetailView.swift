import SwiftUI
import DeckhandKit

struct StackDetailView: View {
    let session: ServerSession
    let ref: StackRef
    let onDeleted: () -> Void

    @Environment(ActionCenter.self) private var actions
    @Environment(FavoritesStore.self) private var favorites
    @State private var detail: StackDetail?
    @State private var services: [String: [ServiceContainerStatus]] = [:]
    @State private var loadError: String?
    @State private var confirmDown = false
    @State private var confirmDelete = false
    @State private var deleteConfirmation = ""
    @State private var showLogs = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    StackHeader(status: status, runningAction: runningAction, isManaged: summary?.isManagedByDockge ?? true)
                    ActionTiles(status: status, isBusy: runningAction != nil, isConnected: session.isConnected) { action in
                        run(action)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            if let activity = currentActivity {
                Section("In Progress") {
                    NavigationLink {
                        ActivityDetailView(activityID: activity.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(activity.action.progressTitle, systemImage: activity.action.systemImage)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tint)
                            if !activity.output.isEmpty {
                                Text(lastLines(activity.output))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(3)
                            }
                        }
                    }
                }
            }

            ServicesSection(overview: overview, statuses: services, canControl: session.capabilities.serviceActions) { service, action in
                runService(action, service)
            }

            if summary?.isManagedByDockge ?? true {
                Section {
                    NavigationLink {
                        LogsView(session: session, ref: ref)
                    } label: {
                        Label("Logs", systemImage: "text.alignleft")
                    }
                    .disabled(!session.isConnected)
                }
            }

            if let detail {
                Section("Configuration") {
                    NavigationLink {
                        ComposeFileView(title: detail.summary.composeFileName, text: detail.composeYAML)
                    } label: {
                        LabeledContent {
                            Text("^[\(overview.services.count) service](inflect: true)")
                        } label: {
                            Label(detail.summary.composeFileName, systemImage: "doc.text")
                        }
                    }
                    NavigationLink {
                        EnvFileView(text: detail.composeENV)
                    } label: {
                        LabeledContent {
                            Text("^[\(EnvFile(detail.composeENV).variables.count) variable](inflect: true)")
                        } label: {
                            Label(".env", systemImage: "list.bullet.rectangle")
                        }
                    }
                }
            }

            if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button("Stop and Remove Containers", role: .destructive) { confirmDown = true }
                    .disabled(runningAction != nil || !session.isConnected || status == .createdFile)
                Button("Delete Stack", role: .destructive) { confirmDelete = true }
                    .disabled(runningAction != nil || !session.isConnected)
            } footer: {
                Text("Removing containers keeps the stack's files. Deleting removes its containers and its folder on the server.")
            }
        }
        .groupedListStyle()
        .navigationTitle(ref.name)
        .toolbar {
            ToolbarItem(placement: .trailingAction) {
                Menu {
                    StackActionMenu(status: status, isPinned: isPinned, disabled: runningAction != nil || !session.isConnected) { action in
                        if action == .down { confirmDown = true } else { run(action) }
                    } onTogglePin: {
                        favorites.toggle(ref, server: session.id)
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        .refreshable { await load() }
        .navigationDestination(isPresented: $showLogs) { LogsView(session: session, ref: ref) }
        #if DEBUG
        .task {
            // Screenshot hook: -DeckhandOpenLogs
            if ProcessInfo.processInfo.arguments.contains("-DeckhandOpenLogs") {
                try? await Task.sleep(for: .seconds(1))
                showLogs = true
            }
        }
        #endif
        .task(id: LoadKey(status: status, connected: session.isConnected)) { await load() }
        .confirmationDialog("Stop and remove the containers for \(ref.name)?", isPresented: $confirmDown, titleVisibility: .visible) {
            Button("Stop and Remove", role: .destructive) { run(.down) }
        } message: {
            Text("The stack's files are kept, so you can deploy it again later.")
        }
        .alert("Delete \(ref.name)?", isPresented: $confirmDelete) {
            TextField(ref.name, text: $deleteConfirmation)
                .plainTextEntry()
            Button("Delete", role: .destructive) {
                Task {
                    let outcome = await actions.perform(.delete, on: ref, in: session)
                    if outcome == .succeeded { onDeleted() }
                }
            }
            .disabled(deleteConfirmation != ref.name)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops the stack and deletes its compose file and folder on the server. Type the stack's name to confirm.")
        }
        .onChange(of: confirmDelete) { deleteConfirmation = "" }
    }

    // MARK: Data

    private struct LoadKey: Hashable {
        var status: StackStatus
        var connected: Bool
    }

    private var summary: StackSummary? { session.stacks.first { $0.ref == ref } }
    private var status: StackStatus { summary?.status ?? .unknown }
    private var runningAction: StackAction? { actions.runningAction(for: ref, server: session.id) }
    private var currentActivity: ActionCenter.Activity? {
        actions.running.first { $0.key == ActionCenter.Key(server: session.id, ref: ref) }
    }
    private var isPinned: Bool { favorites.isPinned(ref, server: session.id) }
    private var overview: ComposeOverview { ComposeOverview(yaml: detail?.composeYAML ?? "") }

    private func load() async {
        guard session.isConnected else { return }
        let ref = ref
        do {
            async let services = session.withConnection { try await $0.serviceStatus(ref) }
            self.detail = try await session.stackDetail(ref)
            self.services = try await services
            loadError = nil
        } catch {
            loadError = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func run(_ action: StackAction) {
        Task {
            await actions.perform(action, on: ref, in: session)
            await load()
        }
    }

    private func runService(_ action: StackAction, _ service: String) {
        let ref = ref
        Task {
            try? await session.withConnection { connection in
                switch action {
                case .start: try await connection.startService(ref, service: service)
                case .stop: try await connection.stopService(ref, service: service)
                default: try await connection.restartService(ref, service: service)
                }
            }
            await load()
        }
    }

    private func lastLines(_ text: String) -> String {
        text.split(separator: "\n").suffix(3).joined(separator: "\n")
    }
}

/// Big status line at the top of a stack.
private struct StackHeader: View {
    let status: StackStatus
    let runningAction: StackAction?
    let isManaged: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: runningAction == nil ? status.symbol : "arrow.triangle.2.circlepath")
                .foregroundStyle(runningAction == nil ? AnyShapeStyle(status.color) : AnyShapeStyle(.tint))
                .symbolEffect(.rotate, isActive: runningAction != nil)
            Text(runningAction?.progressTitle ?? status.title)
                .contentTransition(.opacity)
            if !isManaged {
                Text("· Not managed by Dockge")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.headline)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

/// Large tappable actions in the style of the Contacts / Phone header buttons.
private struct ActionTiles: View {
    let status: StackStatus
    let isBusy: Bool
    let isConnected: Bool
    let perform: (StackAction) -> Void

    var body: some View {
        HStack(spacing: 10) {
            tile(.update)
            if status.isRunning {
                tile(.restart)
                tile(.stop)
            } else {
                tile(.start)
            }
        }
    }

    private func tile(_ action: StackAction) -> some View {
        Button { perform(action) } label: {
            VStack(spacing: 6) {
                Image(systemName: action.systemImage)
                    .font(.title3)
                    .frame(height: 24)
                Text(action.title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.glass)
        .disabled(isBusy || !isConnected)
    }
}

private struct ServicesSection: View {
    let overview: ComposeOverview
    let statuses: [String: [ServiceContainerStatus]]
    let canControl: Bool
    let perform: (String, StackAction) -> Void

    var body: some View {
        let names = serviceNames
        if !names.isEmpty {
            Section("Services") {
                ForEach(names, id: \.self) { name in
                    let state = ServiceState(raw: statuses[name]?.first?.status ?? "")
                    HStack(spacing: 12) {
                        StatusDot(color: state.color, label: state.title)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name)
                            if let image = overview.services.first(where: { $0.name == name })?.image {
                                Text(image)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(state.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .contextMenu {
                        if canControl {
                            Button("Start", systemImage: "play") { perform(name, .start) }
                            Button("Restart", systemImage: "arrow.clockwise") { perform(name, .restart) }
                            Button("Stop", systemImage: "stop") { perform(name, .stop) }
                        }
                    }
                }
            }
        }
    }

    /// Services from the compose file first (in file order), then any extra from the status list.
    private var serviceNames: [String] {
        var names = overview.services.map(\.name)
        for name in statuses.keys.sorted() where !names.contains(name) { names.append(name) }
        return names
    }
}

#Preview {
    let model = AppModel.preview()
    NavigationStack {
        StackDetailView(session: model.activeSession!, ref: .local("immich")) {}
    }
    .environment(model)
    .environment(model.actions)
    .environment(model.favorites)
    .tint(.deckhandTeal)
}
