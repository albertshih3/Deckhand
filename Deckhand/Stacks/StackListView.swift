import SwiftUI
import DeckhandKit

struct StackListView: View {
    let session: ServerSession
    @Binding var selection: StackRef?

    @Environment(AppModel.self) private var model
    @Environment(ActionCenter.self) private var actions
    @Environment(FavoritesStore.self) private var favorites
    @Environment(StackPreferences.self) private var preferences
    @State private var query = ""
    @State private var showSignIn = false
    @State private var showAddServer = false
    @State private var pendingDown: StackRef?
    @State private var pendingStop: StackRef?
    @State private var showNewStack = false
    @State private var showHiddenStacks = false
    @State private var showUpdateAll = false
    @State private var showIgnoredUpdates = false
    @State private var overviewFilter: OverviewFilter?
    @FocusState private var isSearchFocused: Bool
    @Environment(SearchCommandRelay.self) private var searchRelay: SearchCommandRelay?
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    var body: some View {
        List(selection: $selection) {
            if model.isDemoActive && session.id == model.demoSession?.id {
                DemoBanner()
            }
            StatusBanner(session: session) { showSignIn = true }

            if showsInProgress {
                Section("In Progress") {
                    ForEach(runningActivities) { activity in
                        NavigationLink(value: activity.key.ref) {
                            ActivityProgressRow(
                                action: activity.action,
                                title: activity.action.inProgressTitle(for: activity.key.ref.name),
                                status: activity.status,
                                fraction: activity.progress.fraction
                            )
                        }
                    }
                }
            }

            if showsOverview {
                // A bare row (no inset, no background), so the tiles line up with the search
                // field and the list's rows.
                Section {
                    OverviewTiles(counts: overviewCounts, selection: $overviewFilter)
                        #if os(iOS)
                        .listRowInsets(EdgeInsets())
                        #endif
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            if showsUpdates {
                Section {
                    ForEach(stacksWithUpdates) { stack in
                        updateRow(for: stack)
                    }
                } header: {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            Text("Updates Available")
                            Spacer()
                            updateAllButton
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Updates Available")
                            updateAllButton
                        }
                    }
                }
            }

            if !pinned.isEmpty {
                Section("Pinned") {
                    ForEach(pinned) { row(for: $0, showsStatus: true) }
                }
            }
            if showsAgentSections {
                // With remote agents, group by where stacks run; status shows on each row.
                ForEach(agentSections, id: \.endpoint) { entry in
                    Section(entry.name) {
                        ForEach(entry.stacks) { row(for: $0, showsStatus: true) }
                    }
                }
            } else {
                ForEach(groupedStacks, id: \.group) { entry in
                    Section(entry.group.title) {
                        ForEach(entry.stacks) { row(for: $0) }
                    }
                }
            }

            if showsHiddenStacksRow {
                Section {
                    Button { showHiddenStacks = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "eye.slash")
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                                .accessibilityHidden(true)
                            Text("Hidden Stacks")
                            Spacer(minLength: 0)
                            Text(hiddenStacks.count, format: .number)
                                .monospacedDigit()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .foregroundStyle(.secondary)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Hidden Stacks"))
                    .accessibilityValue(Text(hiddenStacks.count, format: .number))
                }
            }
        }
        .groupedListStyle()
        #if os(iOS)
        // Tighten the gap between the demo banner and the overview tiles.
        .listSectionSpacing(.custom(20))
        #endif
        .overlay { emptyState }
        .navigationTitle(session.config.name)
        .navigationSubtitle(ConnectionDescription(session).text)
        .largeNavigationTitle()
        .toolbarTitleMenu { serverMenu }
        .searchable(text: $query, prompt: "Search Stacks")
        .searchFocused($isSearchFocused)
        .onChange(of: searchRelay?.requests) { isSearchFocused = true }
        .refreshable {
            async let stacks: Void? = try? await session.refresh()
            async let images: Void = model.updates(for: session.id).check(session)
            _ = await (stacks, images)
        }
        // Checks for image updates when connected, at most every 6 hours.
        .task(id: session.isConnected && session.hasReceivedStackList) { await model.updates(for: session.id).checkIfDue(session) }
        .animation(.default, value: session.stacks)
        .sheet(isPresented: $showSignIn) { SignInSheet(session: session) }
        .sheet(isPresented: $showAddServer) { AddServerFlow() }
        .sheet(isPresented: $showNewStack) {
            NewStackSheet(session: session) { ref in
                selection = ref
            }
        }
        .sheet(isPresented: $showHiddenStacks) {
            NavigationStack { HiddenStacksView(session: session) }
        }
        .sheet(isPresented: $showUpdateAll) {
            UpdateAllSheet(session: session)
        }
        .sheet(isPresented: $showIgnoredUpdates) {
            IgnoredUpdatesSheet(session: session)
        }
        .toolbar {
            ToolbarItem(placement: .trailingAction) {
                Button("New Stack", systemImage: "plus") { showNewStack = true }
                    .disabled(!session.isConnected)
            }
            ToolbarItem(placement: .trailingAction) {
                Menu {
                    Button("Check for Updates", systemImage: "arrow.trianglehead.2.clockwise") {
                        Task { await model.updates(for: session.id).check(session) }
                    }
                    .disabled(!session.isConnected || model.updates(for: session.id).isChecking(session.id))
                    if showsIgnoredUpdatesMenu {
                        Button("Ignored Updates", systemImage: "bell.slash") {
                            showIgnoredUpdates = true
                        }
                    }
                    Divider()
                    if showsHideUnmanagedToggle {
                        Toggle("Hide Unmanaged Stacks", isOn: hidesUnmanaged)
                    }
                    Toggle("Ignore Updates for Stopped Stacks", isOn: ignoresStoppedUpdates)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
            }
        }
        #if DEBUG
        .task {
            // Screenshot hook: -DeckhandOverviewFilter running|partial|stopped|notDeployed
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-DeckhandOverviewFilter"), index + 1 < arguments.count {
                overviewFilter = OverviewFilter(rawValue: arguments[index + 1])
            }
            // Screenshot hook: -DeckhandNewStack
            if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("-DeckhandNewStack") }) {
                try? await Task.sleep(for: .seconds(1.5))
                showNewStack = true
            }
        }
        #endif
    }

    // MARK: Rows

    private func row(for stack: StackSummary, showsStatus: Bool = false) -> some View {
        let activity = actions.runningActivity(for: stack.ref, server: session.id)
        let running = activity?.action
        let queued = model.isQueued(stack.ref, server: session.id)
        let canAct = stack.isManagedByDockge && session.isConnected && running == nil && !queued
        let isPinned = favorites.isPinned(stack.ref, server: session.id)
        return NavigationLink(value: stack.ref) {
            StackRow(
                name: stack.name,
                status: stack.status,
                health: session.health[stack.ref],
                isManaged: stack.isManagedByDockge,
                agentName: showsAgentSections ? nil : agentName(stack.agent),
                runningAction: running,
                runningStatus: activity?.status,
                isPinned: isPinned,
                showsStatus: showsStatus
            )
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if stack.isManagedByDockge {
                if stack.status.isRunning {
                    Button { pendingStop = stack.ref } label: { Label("Stop", systemImage: "stop.fill") }
                        .tint(.red)
                        .disabled(!canAct)
                    Button { run(.restart, stack.ref) } label: { Label("Restart", systemImage: "arrow.clockwise") }
                        .tint(.orange)
                        .disabled(!canAct)
                } else {
                    Button { run(.start, stack.ref) } label: { Label("Start", systemImage: "play.fill") }
                        .tint(.green)
                        .disabled(!canAct)
                }
                Button { run(.update, stack.ref) } label: { Label("Update", systemImage: "arrow.down.circle") }
                    .tint(.accentColor)
                    .disabled(!canAct)
            }
        }
        .swipeActions(edge: .leading) {
            Button { favorites.toggle(stack.ref, server: session.id) } label: {
                Label(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash.fill" : "pin.fill")
            }
            .tint(.yellow)
        }
        // Anchored to the row, so the dialog points at the stack it's about.
        .confirmationDialog(
            "Stop and remove the containers for \(stack.name)?",
            isPresented: Binding(get: { pendingDown == stack.ref }, set: { if !$0 { pendingDown = nil } }),
            titleVisibility: .visible
        ) {
            Button("Stop and Remove", role: .destructive) { run(.down, stack.ref) }
        } message: {
            Text("The stack's files are kept, so you can deploy it again later.")
        }
        .confirmationDialog(
            "Stop \(stack.name)?",
            isPresented: Binding(get: { pendingStop == stack.ref }, set: { if !$0 { pendingStop = nil } }),
            titleVisibility: .visible
        ) {
            Button("Stop", role: .destructive) { run(.stop, stack.ref) }
        }
        .contextMenu {
            StackActionMenu(
                status: stack.status,
                isPinned: isPinned,
                disabled: !canAct,
                isManaged: stack.isManagedByDockge,
                isHidden: preferences.isHidden(stack, server: session.id),
                perform: { action in
                    switch action {
                    case .down: pendingDown = stack.ref
                    case .stop: pendingStop = stack.ref
                    default: run(action, stack.ref)
                    }
                },
                onTogglePin: {
                    favorites.toggle(stack.ref, server: session.id)
                },
                onToggleHidden: {
                    withAnimation(.snappy) {
                        preferences.setHidden(!preferences.isHidden(stack, server: session.id), for: stack.ref, server: session.id)
                    }
                }
            )
            if supportsMultipleWindows {
                Divider()
                Button("Open in New Window", systemImage: "macwindow.badge.plus") {
                    openWindow(value: StackWindowID(server: session.id, ref: stack.ref))
                }
            }
        }
    }

    /// A stack with an update reads differently from the status rows: update symbol, version
    /// or changed image, and its own Update button.
    private func updateRow(for stack: StackSummary) -> some View {
        let running = actions.runningAction(for: stack.ref, server: session.id)
        let queued = model.isQueued(stack.ref, server: session.id)
        let updates = model.updates(for: session.id).updates(for: stack.ref, server: session.id)
        return NavigationLink(value: stack.ref) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stack.name)
                        .font(.body.weight(.medium))
                    Text(updateSubtitle(for: stack))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button {
                    run(.update, stack.ref)
                } label: {
                    Text(queued ? "Waiting…" : "Update")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(running != nil || queued || !session.isConnected)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                skipUpdate(stack, updates: updates)
            } label: {
                Label("Skip This Update", systemImage: "forward.end")
            }
            .tint(.orange)
            Button {
                ignoreUpdates(stack)
            } label: {
                Label("Ignore Updates", systemImage: "bell.slash")
            }
            .tint(.gray)
        }
        .contextMenu {
            Button("Skip This Update", systemImage: "forward.end") {
                skipUpdate(stack, updates: updates)
            }
            Button("Ignore Updates", systemImage: "bell.slash") {
                ignoreUpdates(stack)
            }
            Divider()
            Button("Hide Stack", systemImage: "eye.slash") {
                withAnimation(.snappy) {
                    preferences.setHidden(true, for: stack.ref, server: session.id)
                }
            }
        }
    }

    private var updateAllButton: some View {
        Button("Update All") {
            showUpdateAll = true
        }
        .font(.subheadline.weight(.semibold))
        .textCase(nil)
        .disabled(!session.isConnected || stacksToUpdate.isEmpty)
    }

    private func updateSubtitle(for stack: StackSummary) -> String {
        let checker = model.updates(for: session.id)
        if let tag = checker.releaseNotes(for: stack.ref, server: session.id).first?.release.tagName {
            return tag
        }
        var seen = Set<String>()
        return checker.updates(for: stack.ref, server: session.id)
            .map { ImageDisplayName.short($0.image.description) }
            .filter { seen.insert($0).inserted }
            .joined(separator: ", ")
    }

    private func skipUpdate(_ stack: StackSummary, updates: [ServiceUpdate]) {
        withAnimation(.snappy) {
            preferences.skipUpdate(stack.ref, digests: updates.map(\.digest), server: session.id)
        }
    }

    private func ignoreUpdates(_ stack: StackSummary) {
        withAnimation(.snappy) {
            preferences.setIgnoresUpdates(true, for: stack.ref, server: session.id)
        }
    }

    private func run(_ action: StackAction, _ ref: StackRef) {
        Task { await actions.perform(action, on: ref, in: session) }
    }

    // MARK: Data

    private var visibleStacks: [StackSummary] { model.visibleStacks(in: session) }

    private var hiddenStacks: [StackSummary] {
        session.stacks.filter { preferences.isHidden($0, server: session.id) }
    }

    private var runningActivities: [ActionCenter.Activity] {
        let refs = Set(visibleStacks.map(\.ref))
        return actions.running.filter { $0.key.server == session.id && refs.contains($0.key.ref) }
    }

    private var filtered: [StackSummary] {
        var stacks = visibleStacks
        if let overviewFilter, showsOverview { stacks = stacks.filter { matches(overviewFilter, $0) } }
        guard !query.isEmpty else { return stacks }
        return stacks.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// Stacks whose image updates should be offered (hidden while a tile filter or search is active).
    private var stacksWithUpdates: [StackSummary] {
        model.stacksWithUpdates(in: session)
    }

    private var stacksToUpdate: [StackSummary] {
        model.stacksToUpdate(in: session)
    }

    private var showsUpdates: Bool { query.isEmpty && overviewFilter == nil && !stacksWithUpdates.isEmpty }

    private var showsIgnoredUpdatesMenu: Bool {
        !model.ignoredStacks(in: session).isEmpty || !model.skippedStacks(in: session).isEmpty
    }

    private var showsInProgress: Bool { query.isEmpty && !runningActivities.isEmpty }

    /// The overview tiles show while browsing, not while searching.
    private var showsOverview: Bool { query.isEmpty && !visibleStacks.isEmpty }

    private var showsHiddenStacksRow: Bool { query.isEmpty && !hiddenStacks.isEmpty && !visibleStacks.isEmpty }

    private func matches(_ filter: OverviewFilter, _ stack: StackSummary) -> Bool {
        filter.matches(stack, health: session.health[stack.ref])
    }

    private var overviewCounts: [OverviewFilter: Int] {
        Dictionary(uniqueKeysWithValues: OverviewFilter.allCases.map { filter in
            (filter, visibleStacks.count { matches(filter, $0) })
        })
    }

    private var showsHideUnmanagedToggle: Bool {
        preferences.hidesUnmanaged(server: session.id) || session.stacks.contains { !$0.isManagedByDockge }
    }

    private var hidesUnmanaged: Binding<Bool> {
        Binding(
            get: { preferences.hidesUnmanaged(server: session.id) },
            set: { value in
                withAnimation(.snappy) { preferences.setHidesUnmanaged(value, server: session.id) }
            }
        )
    }

    private var ignoresStoppedUpdates: Binding<Bool> {
        Binding(
            get: { preferences.ignoresStoppedUpdates(server: session.id) },
            set: { value in
                withAnimation(.snappy) { preferences.setIgnoresStoppedUpdates(value, server: session.id) }
            }
        )
    }

    private var pinned: [StackSummary] {
        filtered.filter { favorites.isPinned($0.ref, server: session.id) }
    }

    private var groupedStacks: [(group: StackGroup, stacks: [StackSummary])] {
        let unpinned = filtered.filter { !favorites.isPinned($0.ref, server: session.id) }
        let byGroup = Dictionary(grouping: unpinned, by: \.status.group)
        return StackGroup.allCases.compactMap { group in
            guard let stacks = byGroup[group], !stacks.isEmpty else { return nil }
            return (group, stacks)
        }
    }

    private var showsAgentSections: Bool { session.agents.count > 1 }

    /// Unpinned stacks per agent, the connected server first.
    private var agentSections: [(endpoint: String, name: String, stacks: [StackSummary])] {
        let unpinned = filtered.filter { !favorites.isPinned($0.ref, server: session.id) }
        let byAgent = Dictionary(grouping: unpinned, by: \.agent)
        return session.agents.compactMap { agent in
            guard let stacks = byAgent[agent.endpoint], !stacks.isEmpty else { return nil }
            let name = agent.endpoint.isEmpty ? session.config.name : ((agent.name ?? "").isEmpty ? agent.endpoint : agent.name ?? agent.endpoint)
            return (agent.endpoint, name, stacks)
        }
    }

    private func agentName(_ endpoint: String) -> String? {
        guard session.agents.count > 1, !endpoint.isEmpty else { return nil }
        return session.agents.first { $0.endpoint == endpoint }?.name ?? endpoint
    }

    // MARK: Chrome

    @ViewBuilder
    private var serverMenu: some View {
        if !model.isDemoActive {
            ForEach(model.servers) { server in
                Button {
                    model.selectedServerID = server.id
                } label: {
                    if server.id == session.id {
                        Label(server.name, systemImage: "checkmark")
                    } else {
                        Text(server.name)
                    }
                }
            }
            Divider()
        }
        Button("Add Server…", systemImage: "plus") { showAddServer = true }
    }

    @ViewBuilder
    private var emptyState: some View {
        if session.stacks.isEmpty {
            switch session.phase {
            case .connecting, .idle:
                ProgressView("Connecting…")
            case .needsLogin:
                EmptyView()
            case .connected where !session.hasReceivedStackList:
                ProgressView()
            case .connected:
                ContentUnavailableView {
                    Label("No Stacks", systemImage: "shippingbox")
                } description: {
                    Text("Create a stack from a compose file to get started.")
                } actions: {
                    Button("New Stack") { showNewStack = true }
                        .buttonStyle(.glassProminent)
                }
            default:
                EmptyView()
            }
        } else if query.isEmpty && visibleStacks.isEmpty {
            ContentUnavailableView {
                Label("All Stacks Hidden", systemImage: "eye.slash")
            } description: {
                Text("Unhide a stack to see it here again.")
            } actions: {
                Button("Show Hidden Stacks") { showHiddenStacks = true }
                    .buttonStyle(.glassProminent)
            }
        } else if !query.isEmpty && filtered.isEmpty {
            ContentUnavailableView.search(text: query)
        }
    }
}

/// Start/stop/restart/update/down, shared by context menus and the detail "more" menu.
struct StackActionMenu: View {
    let status: StackStatus
    let isPinned: Bool
    let disabled: Bool
    var isManaged = true
    var isHidden = false
    let perform: (StackAction) -> Void
    let onTogglePin: () -> Void
    var onToggleHidden: (() -> Void)? = nil

    var body: some View {
        if isManaged {
            Group {
                Button("Update", systemImage: StackAction.update.systemImage) { perform(.update) }
                if status.isRunning {
                    Button("Restart", systemImage: StackAction.restart.systemImage) { perform(.restart) }
                    Button("Stop", systemImage: StackAction.stop.systemImage) { perform(.stop) }
                } else {
                    Button("Start", systemImage: StackAction.start.systemImage) { perform(.start) }
                }
            }
            .disabled(disabled)
            Divider()
        }
        Button(isPinned ? "Unpin" : "Pin", systemImage: isPinned ? "pin.slash" : "pin") { onTogglePin() }
        if let onToggleHidden {
            Button(isHidden ? "Unhide Stack" : "Hide Stack", systemImage: isHidden ? "eye" : "eye.slash") { onToggleHidden() }
        }
        if isManaged {
            Divider()
            Button("Stop and Remove…", systemImage: StackAction.down.systemImage, role: .destructive) { perform(.down) }
                .disabled(disabled || status == .createdFile)
        }
    }
}

struct StackRow: View {
    let name: String
    let status: StackStatus
    var health: StackHealth? = nil
    let isManaged: Bool
    let agentName: String?
    let runningAction: StackAction?
    /// Short progress text for the running action ("Pulling 2 of 4 images…").
    var runningStatus: String?
    let isPinned: Bool
    /// Show the status as text (pinned/search rows aren't grouped by status).
    var showsStatus = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            if runningAction != nil {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 16)
            } else {
                StatusDot(color: status.color(health: health), label: status.title(health: health))
                    .frame(width: 16)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(.body.weight(.medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .lineLimit(2)
                        .foregroundStyle(runningAction != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .contentTransition(reduceMotion ? .identity : .opacity)
                        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: subtitle)
                }
            }
            Spacer(minLength: 0)
            if !isManaged {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Not managed by Dockge")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String? {
        if let runningAction { return runningStatus ?? runningAction.progressTitle }
        var parts: [String] = []
        if let health, status.isRunning, health.isPartial {
            parts.append(String(localized: "\(health.running) of \(health.total) running"))
        } else if showsStatus {
            parts.append(status.title)
        } else if let health, status.isRunning {
            parts.append(String(AttributedString(localized: "^[\(health.total) service](inflect: true)").characters))
        }
        if let health, status.isRunning, health.unhealthy > 0 {
            parts.append(String(localized: "\(health.unhealthy) unhealthy"))
        }
        if let agentName { parts.append(agentName) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Explains connection problems at the top of the list.
private struct StatusBanner: View {
    let session: ServerSession
    let onSignIn: () -> Void

    var body: some View {
        switch session.phase {
        case .needsLogin(let message):
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Sign In to Continue", systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.headline)
                    Text(message.map { SignInStep.friendly($0) } ?? String(localized: "Deckhand needs you to sign in to \(session.config.name)."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Sign In", action: onSignIn)
                        .buttonStyle(.glassProminent)
                        .padding(.top, 4)
                }
                .padding(.vertical, 4)
            }
        case .waitingToRetry(_, let error):
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Can't Reach \(session.config.name)")
                            .font(.subheadline.weight(.semibold))
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                } icon: {
                    Image(systemName: "wifi.exclamationmark").foregroundStyle(.orange)
                }
                Button("Try Again") { session.reconnect() }
            }
        case .connected:
            VersionBanner(session: session)
        default:
            EmptyView()
        }
    }
}

/// Shown once per server and version when Dockge isn't the version Deckhand is tested with.
private struct VersionBanner: View {
    let session: ServerSession
    @AppStorage("deckhand.dismissedVersionWarnings") private var dismissed = ""

    var body: some View {
        if let message, !dismissed.split(separator: ",").contains(Substring(key)) {
            Section {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Untested Dockge Version")
                            .font(.subheadline.weight(.semibold))
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button("Dismiss", systemImage: "xmark") {
                        withAnimation { dismissed += (dismissed.isEmpty ? "" : ",") + key }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var key: String { "\(session.id.uuidString):\(session.serverInfo?.version ?? "")" }

    private var message: String? {
        switch Dockge.VersionSupport(version: session.serverInfo?.version) {
        case .newer(let version), .older(let version):
            String(localized: "Deckhand supports Dockge \(Dockge.supportedVersion). This server runs \(version).")
        case .supported, .unknown:
            nil
        }
    }
}

private struct DemoBanner: View {
    @Environment(AppModel.self) private var model
    @State private var showAddServer = false

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Exploring the Demo")
                        .font(.subheadline.weight(.semibold))
                    Text("These are sample stacks. Actions are simulated.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu {
                    Button("Connect Your Server", systemImage: "server.rack") { showAddServer = true }
                    Button("Exit Demo", systemImage: "xmark", role: .destructive) {
                        Task { await model.exitDemo() }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                }
                .accessibilityLabel("Demo Options")
            }
        }
        .sheet(isPresented: $showAddServer) { AddServerFlow(exitsDemoOnFinish: true) }
    }
}

#Preview {
    let model = AppModel.preview()
    NavigationStack {
        StackListView(session: model.activeSession!, selection: .constant(nil))
    }
    .environment(model)
    .environment(model.actions)
    .environment(model.favorites)
    .environment(model.preferences)
    .tint(.deckhandTeal)
}
