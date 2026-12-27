import SwiftUI
import os
import DeckhandKit
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct StackDetailView: View {
    let session: ServerSession
    let ref: StackRef
    let onDeleted: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(ActionCenter.self) private var actions
    @Environment(FavoritesStore.self) private var favorites
    @Environment(StackPreferences.self) private var preferences
    @State private var detail: StackDetail?
    @State private var services: [String: [ServiceContainerStatus]] = [:]
    @State private var loadError: String?
    @State private var confirmDown = false
    @State private var confirmDownFromMenu = false
    @State private var confirmStop = false
    @State private var confirmStopFromMenu = false
    @State private var stats: [String: ContainerStats] = [:]
    @State private var confirmDelete = false
    @State private var deleteConfirmation = ""
    @State private var showLogs = false
    @State private var editing: EditRequest?
    /// Bumped by every load; only the newest load's result is applied.
    @State private var loadGeneration = 0
    @State private var commandRelay = StackCommandRelay()

    var body: some View {
        Group {
            if isLoadingFirstTime {
                // An empty list keeps the grouped background behind the spinner.
                List {}
                    .overlay { ProgressView() }
            } else {
                List {
                    // The header lives in a section header, not a row: rows are clipped to the
                    // section's rounded corners, which cut off the status symbol and the tiles' shadows.
                    if isManaged {
                        Section {
                        } header: {
                            ActionTiles(status: status, isBusy: runningAction != nil || isQueued, isConnected: session.isConnected) { action in
                                if action == .stop { confirmStop = true } else { run(action) }
                            }
                            .confirmationDialog("Stop \(ref.name)?", isPresented: $confirmStop, titleVisibility: .visible) {
                                Button("Stop", role: .destructive) { run(.stop) }
                            }
                            .textCase(nil)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, -18)
                            .padding(.bottom, 8)
                        }
                    } else {
                        Section {
                            UnmanagedNotice()
                        }
                    }

                    if let activity = currentActivity {
                        Section("In Progress") {
                            NavigationLink {
                                ActivityDetailView(activityID: activity.id)
                            } label: {
                                ActivityProgressRow(action: activity.action, status: activity.status, fraction: activity.progress.fraction)
                            }
                        }
                    }

                    ServicesSection(overview: overview, statuses: services, stats: stats, stackName: ref.name,
                                    updatedServices: Set(visibleUpdates.map(\.service)),
                                    host: session.resolution?.endpoint.url.host(),
                                    canControl: isManaged && session.capabilities.serviceActions && session.isConnected && runningAction == nil && !isQueued) { service, action in
                        runService(action, service)
                    }

                    let notes = visibleUpdates.isEmpty ? [] : model.updates(for: session.id).releaseNotes(for: ref, server: session.id)
                    if !notes.isEmpty {
                        Section("Release Notes") {
                            ForEach(notes) { ReleaseNoteRow(note: $0) }
                        }
                    }

                    if isManaged {
                        Section {
                            NavigationLink {
                                LogsView(session: session, ref: ref)
                            } label: {
                                Label("Logs", systemImage: "text.alignleft")
                            }
                            .disabled(!session.isConnected)
                        }
                    }

                    if isManaged, let detail {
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
                            Button("Edit Configuration", systemImage: "pencil") { editing = EditRequest(file: .compose) }
                                .disabled(!canEdit)
                        }
                    }

                    if let loadError {
                        Section {
                            Label(loadError, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }

                    if isManaged {
                        Section {
                            RowButton("Stop and Remove Containers", role: .destructive) { confirmDown = true }
                                .disabled(runningAction != nil || isQueued || !session.isConnected || status == .createdFile)
                                // Anchored to the button, so the dialog points at what was tapped.
                                .confirmationDialog("Stop and remove the containers for \(ref.name)?", isPresented: $confirmDown, titleVisibility: .visible) {
                                    Button("Stop and Remove", role: .destructive) { run(.down) }
                                } message: {
                                    Text("The stack's files are kept, so you can deploy it again later.")
                                }
                            RowButton("Delete Stack", role: .destructive) { confirmDelete = true }
                                .disabled(runningAction != nil || isQueued || !session.isConnected)
                        }
                    }
                }
            }
        }
        .groupedListStyle()
        // Opening a stack directly (iPhone, a new window) skips the list, which also checks.
        .task(id: session.isConnected && session.hasReceivedStackList) { await model.updates(for: session.id).checkIfDue(session) }
        .navigationTitle(ref.name)
        .navigationSubtitle(headerSubtitle)
        .toolbar {
            ToolbarItem(placement: .trailingAction) {
                Button("Edit") { editing = EditRequest(file: .compose) }
                    .disabled(!canEdit)
            }
            ToolbarItem(placement: .trailingAction) {
                Menu {
                    StackActionMenu(
                        status: status,
                        isPinned: isPinned,
                        disabled: runningAction != nil || isQueued || !session.isConnected,
                        isManaged: isManaged,
                        isHidden: isCurrentlyHidden,
                        perform: { action in
                            switch action {
                            case .down: confirmDownFromMenu = true
                            case .stop: confirmStopFromMenu = true
                            default: run(action)
                            }
                        },
                        onTogglePin: {
                            favorites.toggle(ref, server: session.id)
                        },
                        onToggleHidden: {
                            toggleHidden()
                        }
                    )
                    if isManaged {
                        Divider()
                        Toggle("Ignore Updates", isOn: ignoresUpdates)
                    }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .confirmationDialog("Stop and remove the containers for \(ref.name)?", isPresented: $confirmDownFromMenu, titleVisibility: .visible) {
                    Button("Stop and Remove", role: .destructive) { run(.down) }
                } message: {
                    Text("The stack's files are kept, so you can deploy it again later.")
                }
                .confirmationDialog("Stop \(ref.name)?", isPresented: $confirmStopFromMenu, titleVisibility: .visible) {
                    Button("Stop", role: .destructive) { run(.stop) }
                }
            }
        }
        .refreshable { await load() }
        .focusedSceneValue(\.focusedStack, FocusedStack(session: session, ref: ref, status: status,
                                                       isBusy: runningAction != nil || isQueued, isManaged: isManaged, canEdit: canEdit, relay: commandRelay))
        .onChange(of: commandRelay.editRequests) {
            if editing == nil, canEdit { editing = EditRequest(file: .compose) }
        }
        .sheet(item: $editing) { request in
            if let detail {
                NavigationStack {
                    StackEditorView(
                        session: session, ref: ref, isNew: false,
                        composeYAML: detail.composeYAML, composeENV: detail.composeENV,
                        composeFileName: detail.summary.composeFileName, file: request.file,
                        onCancel: { editing = nil },
                        onSaved: {
                            editing = nil
                            Task { await load() }
                        }
                    )
                }
            }
        }
        .navigationDestination(isPresented: $showLogs) { LogsView(session: session, ref: ref) }
        #if DEBUG
        .task {
            // Screenshot hook: -DeckhandOpenLogs
            if ProcessInfo.processInfo.arguments.contains("-DeckhandOpenLogs") {
                try? await Task.sleep(for: .seconds(1))
                showLogs = true
            }
            // Screenshot hook: -DeckhandOpenEditor compose|env
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-DeckhandOpenEditor"), index + 1 < arguments.count {
                try? await Task.sleep(for: .seconds(1.5))
                editing = EditRequest(file: arguments[index + 1] == "env" ? .env : .compose)
            }
        }
        #endif
        .task(id: session.isConnected) { await loadUntilShown() }
        // A server that's still building its stack list may not know the stack yet.
        .onChange(of: session.hasReceivedStackList) { _, received in
            if received, detail == nil { Task { await load() } }
        }
        // Reload when the status or connection changes, without cancelling a load in flight
        // (a cancelled getStack would surface as an error and skip unsubscribing from logs).
        .onChange(of: LoadKey(status: status, connected: session.isConnected)) {
            Task { await load() }
        }
        .task(id: StatsKey(enabled: session.capabilities.dockerStats && session.isConnected && status.isRunning)) {
            await pollStats()
        }
        .alert("Delete \(ref.name)?", isPresented: $confirmDelete) {
            TextField(ref.name, text: $deleteConfirmation)
                .plainTextEntry()
            Button("Delete", role: .destructive) {
                Task {
                    let outcome = await actions.perform(.delete, on: ref, in: session)
                    if outcome == .succeeded {
                        preferences.removeStack(ref, server: session.id)
                        onDeleted()
                    }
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

    private struct StatsKey: Hashable { var enabled: Bool }

    /// CPU and memory per container, every few seconds while the stack is on screen.
    /// Only on Dockge versions with `dockerStats` (not 1.5.0).
    private func pollStats() async {
        guard session.capabilities.dockerStats, status.isRunning else {
            stats = [:]
            return
        }
        let agent = ref.agent
        while !Task.isCancelled {
            if let all = try? await session.withConnection({ try await $0.dockerStats(agent: agent) }) {
                stats = all
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private struct LoadKey: Hashable {
        var status: StackStatus
        var connected: Bool
    }

    private var summary: StackSummary? { session.stacks.first { $0.ref == ref } }
    private var status: StackStatus { summary?.status ?? .unknown }
    private var runningAction: StackAction? { actions.runningAction(for: ref, server: session.id) }
    private var isQueued: Bool { model.isQueued(ref, server: session.id) }
    private var currentActivity: ActionCenter.Activity? {
        actions.running.first { $0.key == ActionCenter.Key(server: session.id, ref: ref) }
    }
    private var isPinned: Bool { favorites.isPinned(ref, server: session.id) }
    private var isManaged: Bool { summary?.isManagedByDockge ?? detail?.summary.isManagedByDockge ?? true }

    /// The stack's newer images, leaving out skipped digests and ignored (or hidden) stacks.
    private var visibleUpdates: [ServiceUpdate] {
        let all = model.updates(for: session.id).updates(for: ref, server: session.id)
        guard !all.isEmpty else { return [] }
        let stack = summary ?? detail?.summary ?? StackSummary(name: ref.name, status: status, isManagedByDockge: isManaged, agent: ref.agent)
        guard preferences.showsUpdate(stack, serviceUpdates: all, server: session.id) else { return [] }
        let skipped = preferences.skippedDigests(for: ref, server: session.id)
        return all.filter { !skipped.contains($0.digest) }
    }

    private var isCurrentlyHidden: Bool {
        if let summary { return preferences.isHidden(summary, server: session.id) }
        return preferences.isExplicitlyHidden(ref, server: session.id)
    }

    private var ignoresUpdates: Binding<Bool> {
        Binding(
            get: { preferences.isIgnoringUpdates(ref, server: session.id) },
            set: { value in
                withAnimation(.snappy) { preferences.setIgnoresUpdates(value, for: ref, server: session.id) }
            }
        )
    }

    /// Until the first load finishes, show a spinner instead of an empty screen. Not when
    /// offline or signed out: then there's nothing to wait for.
    private var isLoadingFirstTime: Bool {
        guard detail == nil, loadError == nil else { return false }
        switch session.phase {
        case .idle, .connecting, .connected: return true
        default: return false
        }
    }

    /// Under the stack's name: what it's doing, or its status.
    private var headerSubtitle: String {
        if isLoadingFirstTime, summary == nil { return "" }
        var text = runningAction?.progressTitle ?? status.title(health: session.health[ref])
        if summary?.isManagedByDockge == false { text += " · " + String(localized: "Not managed by Dockge") }
        return text
    }
    private var canEdit: Bool {
        detail != nil && session.isConnected && runningAction == nil && !isQueued && isManaged
    }

    private struct EditRequest: Identifiable {
        let id = UUID()
        let file: StackFile
    }
    private var overview: ComposeOverview { ComposeOverview(yaml: detail?.composeYAML ?? "") }

    /// Until the stack is on screen, starts a load now and again every few seconds (what
    /// pull to refresh does); the first answer wins. Loads run unstructured, so SwiftUI
    /// restarting this view's task can't drop a request halfway.
    private func loadUntilShown() async {
        var attempt = 0
        while detail == nil, loadError == nil, session.isConnected, !Task.isCancelled {
            Task { await load() }
            attempt += 1
            try? await Task.sleep(for: .seconds(min(3 * attempt, 10)))
        }
    }

    private func load() async {
        guard session.isConnected else { return }
        loadGeneration += 1
        let generation = loadGeneration
        let ref = ref
        let session = session
        let started = ContinuousClock.now
        Self.log.info("Loading \(ref.name, privacy: .private(mask: .hash)) (#\(generation))")
        // Container statuses come from `docker compose ps`, which can be slow: show the
        // stack as soon as Dockge returns it and fill the statuses in when they arrive.
        let statusRequest = Task { try await session.withConnection { try await $0.serviceStatus(ref) } }
        do {
            let detail = try await session.stackDetail(ref)
            Self.log.info("Loaded \(ref.name, privacy: .private(mask: .hash)) (#\(generation)) in \(started.duration(to: .now), privacy: .public)")
            // The newest load wins, but any answer beats an empty screen.
            if generation == loadGeneration || self.detail == nil {
                self.detail = detail
                loadError = nil
            }
        } catch {
            Self.log.error("Loading \(ref.name, privacy: .private(mask: .hash)) (#\(generation)) failed after \(started.duration(to: .now), privacy: .public): \(String(describing: error), privacy: .private)")
            statusRequest.cancel()
            // Leaving the screen or a newer load isn't a failure; keep what's shown.
            guard !Task.isCancelled, generation == loadGeneration else { return }
            // The connection changed under the first load, or the server is still listing
            // its stacks: `loadUntilShown` tries again rather than show an error.
            if detail == nil, Self.isTransient(error) || !session.hasReceivedStackList { return }
            guard !Self.isCancellation(error) else { return }
            loadError = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
            return
        }
        if let statuses = try? await statusRequest.value, generation == loadGeneration || services.isEmpty {
            services = statuses
        }
    }

    private static let log = Logger(subsystem: "net.hackfoundry.Deckhand", category: "StackDetail")

    private static func isTransient(_ error: any Error) -> Bool {
        if isCancellation(error) { return true }
        switch error as? DockgeError {
        case .notConnected, .disconnected, .timeout, .heartbeatTimeout: return true
        default: return false
        }
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private func toggleHidden() {
        withAnimation(.snappy) {
            if isCurrentlyHidden {
                if !isManaged, preferences.hidesUnmanaged(server: session.id) {
                    preferences.setHidesUnmanaged(false, server: session.id)
                }
                preferences.setHidden(false, for: ref, server: session.id)
            } else {
                preferences.setHidden(true, for: ref, server: session.id)
            }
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

}

/// Large tappable actions in the style of the Contacts / Phone header buttons.
private struct ActionTiles: View {
    let status: StackStatus
    let isBusy: Bool
    let isConnected: Bool
    let perform: (StackAction) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) { tiles }
            } else {
                HStack(spacing: 10) { tiles }
            }
        }
    }

    @ViewBuilder
    private var tiles: some View {
        tile(.update, color: .accentColor)
        if status.isRunning {
            tile(.restart, color: .orange)
            tile(.stop, color: .red)
        } else {
            tile(.start, color: .green)
        }
    }

    /// Each action has its own colour (symbol and label, on lightly tinted glass), and its
    /// own symbol and title, so the colour is never the only difference.
    private func tile(_ action: StackAction, color: Color) -> some View {
        let enabled = !isBusy && isConnected
        return Button { perform(action) } label: {
            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    HStack(spacing: 10) {
                        Image(systemName: action.systemImage)
                            .font(.title3)
                        Text(action.title)
                            .font(.body.weight(.semibold))
                        Spacer(minLength: 0)
                    }
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: action.systemImage)
                            .font(.title3)
                            .frame(height: 22)
                        Text(action.title)
                            .font(.caption.weight(.semibold))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 14 : 0)
            .padding(.vertical, 10)
        }
        .foregroundStyle(enabled ? AnyShapeStyle(color) : AnyShapeStyle(.tertiary))
        .modifier(TileStyle(color: color, enabled: enabled))
        .disabled(!enabled)
    }
}

/// Lightly tinted glass on a continuous rounded rectangle that matches the section cards.
private struct TileStyle: ViewModifier {
    let color: Color
    let enabled: Bool

    func body(content: Content) -> some View {
        content
            .buttonStyle(.plain)
            .glassEffect(enabled ? .regular.tint(color.opacity(0.14)).interactive() : .regular,
                         in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Explains why a stack Dockge doesn't manage can't be updated or controlled here.
private struct UnmanagedNotice: View {
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text("Not Managed by Dockge")
                    .font(.subheadline.weight(.semibold))
                Text("Dockge can't update or control this stack because it was created outside Dockge's stacks folder.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "lock.fill")
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

/// What a running action is doing now, with a determinate progress bar.
struct ActivityProgressRow: View {
    let action: StackAction
    /// A stack-specific title ("Updating immich"); otherwise the action's own title.
    var title: String? = nil
    let status: String
    let fraction: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(title ?? action.progressTitle, systemImage: action.systemImage)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.tint)
            ActionProgressBar(status: status, fraction: fraction)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// A progress bar with the current step below it and the percentage on the trailing edge.
/// Status words cross-fade; numbers roll in place.
struct ActionProgressBar: View {
    let status: String
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(status)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                Spacer(minLength: 0)
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: fraction))
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: status)
        .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: fraction)
    }
}

private struct ServicesSection: View {
    let overview: ComposeOverview
    let statuses: [String: [ServiceContainerStatus]]
    let stats: [String: ContainerStats]
    let stackName: String
    /// Services whose image has a newer build.
    let updatedServices: Set<String>
    /// The server's host name, for opening published ports.
    let host: String?
    /// Per-service start/stop/restart; only Dockge versions newer than 1.5.0 support it.
    let canControl: Bool
    let perform: (String, StackAction) -> Void

    var body: some View {
        let names = serviceNames
        if !names.isEmpty {
            Section("Services") {
                ForEach(names, id: \.self) { name in
                    let service = overview.services.first(where: { $0.name == name })
                    ServiceRow(
                        name: name,
                        image: service?.image,
                        ports: service?.ports.compactMap { PublishedPort($0) } ?? [],
                        host: host,
                        state: ServiceState(raw: statuses[name]?.first?.status ?? ""),
                        stats: stats(for: name),
                        hasUpdate: updatedServices.contains(name),
                        canControl: canControl
                    ) { perform(name, $0) }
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

    private func stats(for service: String) -> ContainerStats? {
        let candidates = (statuses[service]?.compactMap(\.name) ?? []) + ["\(stackName)-\(service)-1", "\(stackName)_\(service)_1"]
        return candidates.lazy.compactMap { stats[$0] }.first
    }
}

private struct ServiceRow: View {
    let name: String
    let image: String?
    let ports: [PublishedPort]
    let host: String?
    let state: ServiceState
    let stats: ContainerStats?
    var hasUpdate = false
    let canControl: Bool
    let perform: (StackAction) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        StatusDot(color: state.color, label: state.title)
                            .padding(.top, 5)
                        details
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        statusLabel
                        Spacer(minLength: 8)
                        controlsMenu
                    }
                }
            } else {
                HStack(spacing: 12) {
                    StatusDot(color: state.color, label: state.title)
                    details
                    Spacer(minLength: 8)
                    statusLabel
                    controlsMenu
                }
            }
        }
        .accessibilityElement(children: .combine)
        .contextMenu {
            if let image {
                Section {
                    Button("Copy Image Name", systemImage: "doc.on.doc") { copyImage(image) }
                } header: {
                    Text(verbatim: image)
                }
            }
            if canControl { controls }
            if let host {
                ForEach(ports, id: \.self) { port in
                    if let url = port.url(host: host) {
                        Link(destination: url) { Label("Open Port \(port.published)", systemImage: "safari") }
                    }
                }
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name)
            if let image {
                Text(ImageDisplayName.short(image))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 5 : 1)
                    .truncationMode(.middle)
            }
            if hasUpdate {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: "arrow.down.circle.fill")
                        .accessibilityHidden(true)
                    Text("Update Available")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
            }
            if !ports.isEmpty {
                Text(ports.map(\.description).joined(separator: ", "))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 4 : 1)
            }
            if let usage {
                Text(usage)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: usage)
            }
        }
    }

    private var statusLabel: some View {
        Group {
            if let healthSymbol = state.healthSymbol {
                Label(state.title, systemImage: healthSymbol)
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(state.color)
            } else {
                Text(state.title)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private var controlsMenu: some View {
        if canControl {
            Menu {
                controls
            } label: {
                Label("Actions for \(name)", systemImage: "ellipsis.circle")
                    .labelStyle(.iconOnly)
                    .font(.title3)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
        }
    }

    private func copyImage(_ image: String) {
        #if os(iOS)
        UIPasteboard.general.string = image
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(image, forType: .string)
        #endif
    }

    @ViewBuilder
    private var controls: some View {
        Button("Start", systemImage: "play") { perform(.start) }
        Button("Restart", systemImage: "arrow.clockwise") { perform(.restart) }
        Button("Stop", systemImage: "stop", role: .destructive) { perform(.stop) }
    }

    /// "1.25% CPU · 42MiB" (memory in use, without the limit).
    private var usage: String? {
        guard let stats else { return nil }
        var parts: [String] = []
        if let cpu = stats.cpu { parts.append(String(localized: "\(cpu) CPU")) }
        if let memory = stats.memoryUsage?.components(separatedBy: " / ").first, !memory.isEmpty {
            parts.append(memory)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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
    .environment(model.preferences)
    .tint(.deckhandTeal)
}
