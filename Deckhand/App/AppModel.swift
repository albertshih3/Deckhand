import Foundation
import Observation
import SwiftData
import DeckhandKit

/// App-wide state: saved servers, one `ServerSession` per server, demo mode,
/// and the shared action center.
@MainActor
@Observable
final class AppModel {
    enum Mode { case live, mock, preview }

    let mode: Mode
    let actions: ActionCenter
    let favorites = FavoritesStore()
    let preferences: StackPreferences
    /// Image update checks for saved servers (registries + GitHub releases; the demo registry in mock mode).
    private let serverUpdates: UpdateChecker
    /// The demo server always uses the demo registry, so it shows updates even in the real app.
    private let demoUpdates: UpdateChecker

    /// Set when a notification is tapped; the Activity tab opens it.
    var openActivityRequest: ActionCenter.Activity.ID?
    private(set) var isInBackground = false
    /// Stacks planned or waiting in a batch but not started yet. Such a stack can't be
    /// started again from any surface until its turn.
    private(set) var queuedStacks: Set<ActionCenter.Key> = []

    @ObservationIgnored private let backgroundTask: any BackgroundTaskDriving
    @ObservationIgnored private let liveActivity: any LiveActivityDriving
    @ObservationIgnored private let backgroundRun: BackgroundRunCoordinator
    @ObservationIgnored private let notifier = ActionNotifier()
    @ObservationIgnored private var screenshotActivityStarted = false

    private(set) var servers: [ServerConfig] = []
    private(set) var sessions: [UUID: ServerSession] = [:]
    private(set) var demoSession: ServerSession?
    /// Set when iCloud storage couldn't be opened and a local store is used instead.
    private(set) var storageWarning: String?

    var selectedServerID: UUID? {
        didSet {
            guard mode != .preview else { return }
            UserDefaults.standard.set(selectedServerID?.uuidString, forKey: Self.selectedServerKey)
        }
    }

    @ObservationIgnored let store: ServerStore
    @ObservationIgnored let secrets: any SecretStore
    @ObservationIgnored private let network: NetworkMonitor?
    @ObservationIgnored private let wifi: any WiFiNameProvider = SystemWiFiNameProvider()
    @ObservationIgnored private var networkTask: Task<Void, Never>?

    private static let selectedServerKey = "deckhand.selectedServer"

    static func make() -> AppModel {
        DeckhandRuntime.isMockMode ? AppModel(mode: .mock) : AppModel(mode: .live)
    }

    init(
        mode: Mode,
        preferences: StackPreferences? = nil,
        backgroundTaskDriver: (any BackgroundTaskDriving)? = nil,
        liveActivityDriver: (any LiveActivityDriving)? = nil,
        mockDemoSession: ServerSession? = nil,
        demoUpdates: UpdateChecker? = nil
    ) {
        self.mode = mode
        if let preferences {
            self.preferences = preferences
        } else if mode == .preview {
            // Previews must not read or write the app's real preferences.
            self.preferences = StackPreferences(defaults: UserDefaults(suiteName: "deckhand.preview.\(UUID().uuidString)")!)
        } else {
            self.preferences = StackPreferences()
        }
        let taskDriver: any BackgroundTaskDriving = backgroundTaskDriver
            ?? (mode == .preview ? NoopBackgroundTaskDriver() : BackgroundActionKeeper())
        let activityDriver: any LiveActivityDriving = liveActivityDriver
            ?? (mode == .preview ? NoopLiveActivityDriver() : LiveActivityController())
        self.backgroundTask = taskDriver
        self.liveActivity = activityDriver
        self.backgroundRun = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: activityDriver)
        self.demoUpdates = demoUpdates ?? DeckhandRuntime.makeDemoUpdateChecker()
        serverUpdates = mode == .live ? DeckhandRuntime.makeUpdateChecker() : DeckhandRuntime.makeDemoUpdateChecker()
        switch mode {
        case .live: actions = ActionCenter(store: ActivityStore())
        case .mock: actions = ActionCenter(store: ActivityStore(fileName: "activity-demo.json"))
        case .preview: actions = ActionCenter()
        }
        let preferences = DeckhandPreferences()
        var warning: String?
        let container: ModelContainer
        switch mode {
        case .live:
            // CloudKit traps (asynchronously, uncatchably) without the iCloud entitlement, e.g. in
            // unsigned simulator builds. Only use it when an iCloud account is available.
            let iCloudAvailable = AppCapabilities.iCloudSync && FileManager.default.ubiquityIdentityToken != nil
            do {
                container = try DeckhandStorage.makeContainer(iCloudSync: preferences.iCloudSync && iCloudAvailable)
                if AppCapabilities.iCloudSync && preferences.iCloudSync && !iCloudAvailable {
                    warning = String(localized: "Sign in to iCloud to sync servers across your devices. They're saved on this device for now.")
                }
            } catch {
                warning = String(localized: "iCloud storage is unavailable, so servers are saved on this device only.")
                container = (try? DeckhandStorage.makeContainer(iCloudSync: false))
                    ?? (try! DeckhandStorage.makeContainer(iCloudSync: false, inMemory: true))
            }
            // iCloud Keychain needs no extra capability; it follows the user's choice, read on every write.
            secrets = KeychainSecretStore(synchronizable: preferences.iCloudSync, synchronizableProvider: { DeckhandPreferences().iCloudSync })
            network = NetworkMonitor()
        case .mock, .preview:
            container = try! DeckhandStorage.makeContainer(iCloudSync: false, inMemory: true)
            secrets = InMemorySecretStore()
            network = nil
        }
        store = ServerStore(container: container, secrets: secrets)
        storageWarning = warning
        selectedServerID = mode == .preview ? nil : UserDefaults.standard.string(forKey: Self.selectedServerKey).flatMap(UUID.init(uuidString:))
        reload()

        backgroundRun.onRunEnded = { [weak self] summary in self?.runEnded(summary) }
        backgroundRun.onBusyChanged = { [weak self] in self?.updateBusyStates() }
        configureActions()
        if mode != .preview { activityDriver.endLeftoverActivities() }

        if mode == .mock {
            let session = mockDemoSession ?? DeckhandRuntime.makeMockSession()
            demoSession = session
            session.start()
        }
        if let network {
            networkTask = Task { [weak self] in
                for await _ in network.changes { self?.networkChanged() }
            }
        }
    }

    /// A model running the demo server, for SwiftUI previews and tests. Uses a throwaway
    /// preferences suite unless one is passed in.
    static func preview(connected: Bool = true, preferences: StackPreferences? = nil) -> AppModel {
        let model = AppModel(mode: .preview, preferences: preferences)
        model.startDemo()
        return model
    }

    // MARK: Derived

    /// The session the Stacks tab shows: demo when active, else the selected server.
    var activeSession: ServerSession? {
        if let demoSession { return demoSession }
        if let id = selectedServerID, let session = sessions[id] { return session }
        return servers.first.flatMap { sessions[$0.id] }
    }

    var isDemoActive: Bool { demoSession != nil }

    var allSessions: [ServerSession] {
        let saved = servers.compactMap { sessions[$0.id] }
        return demoSession.map { [$0] + saved } ?? saved
    }

    func session(id: UUID) -> ServerSession? {
        if let demoSession, demoSession.id == id { return demoSession }
        return sessions[id]
    }

    // MARK: Servers

    func reload() {
        servers = (try? store.servers()) ?? []
        for config in servers {
            if let session = sessions[config.id] {
                session.update(config: config)
            } else {
                sessions[config.id] = ServerSession(config: config, dependencies: dependencies())
            }
        }
        let ids = Set(servers.map(\.id))
        for (id, session) in sessions where !ids.contains(id) {
            sessions[id] = nil
            Task { await session.stop() }
        }
        if selectedServerID.map(ids.contains) != true {
            selectedServerID = servers.first?.id
        }
    }

    /// Saves a new or edited server and returns its (started) session.
    @discardableResult
    func save(_ config: ServerConfig, headerValues: [UUID: [String: String?]]) throws -> ServerSession {
        try store.save(config, headerValues: headerValues)
        reload()
        selectedServerID = config.id
        let session = sessions[config.id]!
        session.start()
        return session
    }

    func deleteServer(id: UUID) async {
        await sessions[id]?.logout()
        try? store.delete(id: id)
        favorites.removeAll(server: id)
        preferences.removeAll(server: id)
        actions.removeHistory(server: id)
        reload()
    }

    // MARK: Demo

    func startDemo() {
        guard demoSession == nil else { return }
        let session = DeckhandRuntime.makeMockSession(loggedIn: true)
        demoSession = session
        session.start()
    }

    func exitDemo() async {
        let session = demoSession
        demoSession = nil
        await session?.stop()
    }

    // MARK: Lifecycle

    func sceneBecameActive() {
        isInBackground = false
        updateBusyStates()
        for session in allSessions { session.start() }
        reconcileInterruptedActions()
        // Connected sessions; others check when they connect (StackListView).
        for session in allSessions where session.isConnected {
            Task { await updates(for: session.id).checkIfDue(session) }
        }
        #if DEBUG
        if !screenshotActivityStarted {
            screenshotActivityStarted = true
            applyScreenshotActivityArgument()
        }
        #endif
    }

    /// Checks how actions that were interrupted (or running when Deckhand quit) ended.
    func reconcileInterruptedActions() {
        for session in allSessions where actions.needsReconciliation(server: session.id) {
            Task { await actions.reconcile(in: session) }
        }
    }

    /// Disconnects idle servers. Busy servers (running, reconciling or queued work) stay
    /// connected: the run holds the background task and stops them when it ends.
    func sceneEnteredBackground() async {
        isInBackground = true
        updateBusyStates()
        for session in allSessions where !isBusy(session) {
            await session.stop()
        }
    }

    /// Busy while the session has running, reconciling or queued work.
    private func isBusy(_ session: ServerSession) -> Bool {
        actions.isActive(server: session.id) || backgroundRun.hasQueuedWork(server: session.id)
    }

    private func updateBusyStates() {
        let queued = backgroundRun.queuedStacks()
        if queuedStacks != queued { queuedStacks = queued }
        for session in allSessions {
            session.isBusy = isBusy(session)
        }
    }

    /// Whether `ref` is waiting in a batch (planned but not started yet).
    func isQueued(_ ref: StackRef, server: UUID) -> Bool {
        queuedStacks.contains(ActionCenter.Key(server: server, ref: ref))
    }

    private func runEnded(_ summary: BackgroundRunSummary) {
        updateBusyStates()
        guard isInBackground else { return }
        for session in allSessions where !isBusy(session) {
            Task { await session.stop() }
        }
    }

    // MARK: Actions in the background

    private func configureActions() {
        if mode != .preview { notifier.activate() }
        notifier.onOpenActivity = { [weak self] id in self?.openActivityRequest = id }

        actions.hooks = ActionCenter.Hooks(
            willStart: { [weak self] activity in
                guard let self else { return }
                if self.mode == .live { await self.notifier.requestAuthorizationIfNeeded() }
                self.backgroundRun.actionWillStart(activity)
                self.updateBusyStates()
            },
            progress: { [weak self] activity in
                guard let self else { return }
                self.backgroundRun.actionProgress(activity)
                self.updateBusyStates()
            },
            didFinish: { [weak self] activity in
                self?.actionFinished(activity)
            }
        )
    }

    /// The update checker for a server: the demo registry for the demo, real registries otherwise.
    func updates(for server: UUID) -> UpdateChecker {
        server == demoSession?.id || server == DeckhandRuntime.mockServer.id ? demoUpdates : serverUpdates
    }

    /// The stacks the list, tiles and search should show: hidden and (when chosen) unmanaged stacks are left out.
    func visibleStacks(in session: ServerSession) -> [StackSummary] {
        session.stacks.filter { !preferences.isHidden($0, server: session.id) }
    }

    /// Managed visible stacks whose image updates should be offered (Updates Available).
    func stacksWithUpdates(in session: ServerSession) -> [StackSummary] {
        let checker = updates(for: session.id)
        return visibleStacks(in: session).filter { stack in
            stack.isManagedByDockge
                && preferences.showsUpdate(stack, serviceUpdates: checker.updates(for: stack.ref, server: session.id), server: session.id)
        }
    }

    /// Stacks Update All can start now: stacks with updates that don't already have an
    /// action running or waiting in a batch.
    func stacksToUpdate(in session: ServerSession) -> [StackSummary] {
        let busy = Set(actions.running.filter { $0.key.server == session.id }.map(\.key.ref))
        return stacksWithUpdates(in: session).filter { stack in
            !busy.contains(stack.ref) && !isQueued(stack.ref, server: session.id)
        }
    }

    /// Stacks whose updates were ignored, for the Ignored Updates screen.
    func ignoredStacks(in session: ServerSession) -> [StackSummary] {
        session.stacks.filter { preferences.isIgnoringUpdates($0.ref, server: session.id) }
    }

    /// Stacks whose current update digests are skipped, for the Ignored Updates screen.
    func skippedStacks(in session: ServerSession) -> [StackSummary] {
        let checker = updates(for: session.id)
        return session.stacks.filter { stack in
            preferences.skipsCurrentUpdate(stack.ref, serviceUpdates: checker.updates(for: stack.ref, server: session.id), server: session.id)
        }
    }

    /// Updates every stack Update All can start as one batch (one run, one background task,
    /// one Live Activity, queue known up front).
    func updateAll(in session: ServerSession) async {
        await update(stacksToUpdate(in: session).map(\.ref), in: session)
    }

    /// Updates `refs` one stack at a time through the action center, all in a single run whose
    /// queue is known up front. Between stacks it waits for the connection (up to 2 minutes)
    /// and never silently skips a stack: a stack that can't start is recorded as a failure.
    func update(_ refs: [StackRef], in session: ServerSession) async {
        updateBusyStates()
        // Safety net: already running or queued stacks are not planned a second time.
        var seen = Set<StackRef>()
        let available = refs.filter { ref in
            seen.insert(ref).inserted
                && actions.runningActivity(for: ref, server: session.id) == nil
                && !isQueued(ref, server: session.id)
        }
        guard !available.isEmpty else { return }
        backgroundRun.planBatch(server: session.id, serverName: session.config.name, refs: available)
        updateBusyStates()
        for ref in available {
            if !session.isConnected {
                _ = await session.waitUntilConnected(timeout: .seconds(120))
            }
            await actions.perform(.update, on: ref, in: session)
            updateBusyStates()
        }
        updateBusyStates()
    }

    private func actionFinished(_ activity: ActionCenter.Activity) {
        backgroundRun.actionFinished(activity)
        updateBusyStates()
        if activity.outcome == .succeeded, activity.action == .update || activity.action == .deploy {
            let server = activity.key.server
            Task { await updates(for: server).markUpdated(activity.key.ref, server: server) }
        }
        guard isInBackground else { return }

        let stack = activity.key.ref.name
        switch activity.outcome {
        case .succeeded:
            notifier.notify(title: activity.title, body: activity.serverName, activity: activity.id, server: activity.key.server, failed: false)
        case .failed(let message):
            notifier.notify(title: activity.action.failureTitle(for: stack), body: message, activity: activity.id, server: activity.key.server, failed: true)
        case .unknown:
            notifier.notify(title: String(localized: "Check \(stack)"),
                            body: String(localized: "Deckhand couldn't confirm how the action ended on \(activity.serverName)."),
                            activity: activity.id, server: activity.key.server, failed: false)
        case .interrupted:
            notifier.notify(title: String(localized: "\(stack) is still running an action"),
                            body: String(localized: "Deckhand lost the connection, but the action continues on \(activity.serverName)."),
                            activity: activity.id, server: activity.key.server, failed: false)
        case nil:
            break
        }
    }

    private func networkChanged() {
        for session in allSessions {
            session.isBusy = isBusy(session)
            session.networkDidChange()
        }
    }

    /// Opens the activity a Live Activity's URL points at. Invalid URLs are ignored.
    func handleOpenURL(_ url: URL) {
        guard let id = ActivityDeepLink.activityID(from: url) else { return }
        openActivityRequest = id
    }

    #if DEBUG
    /// Screenshot hook: `-DeckhandScreenshotActivity running|batch|reconnecting|finished|failed`.
    /// Starts a representative Live Activity with no real action.
    private func applyScreenshotActivityArgument() {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-DeckhandScreenshotActivity"), index + 1 < arguments.count else { return }
        let id = UUID()
        let accent = UserDefaults.standard.string(forKey: StorageKeys.accent) ?? AccentChoice.teal.rawValue
        let server = "Home Server"
        // Keep the sample activity active (even in its finished state) so the Lock Screen and
        // both Dynamic Island presentations can be captured; the next launch ends it.
        let content: ActionActivityContent
        switch arguments[index + 1] {
        case "running": content = ActivitySampleContent.running()
        case "batch": content = ActivitySampleContent.batch()
        case "reconnecting": content = ActivitySampleContent.reconnecting()
        case "finished": content = ActivitySampleContent.succeeded()
        case "failed": content = ActivitySampleContent.failed()
        default: return
        }
        liveActivity.start(runID: id, serverName: server, accent: accent, content: content)
    }
    #endif

    private func dependencies() -> ServerSession.Dependencies {
        if let network {
            return .live(secrets: secrets, network: network, wifi: wifi)
        }
        return DeckhandRuntime.demoDependencies(secrets: secrets)
    }

    // MARK: iCloud

    /// Bumped when the sync setting changes, so views reading `iCloudSync` update.
    private var iCloudSyncChanged = 0

    var iCloudSync: Bool {
        get { _ = iCloudSyncChanged; return DeckhandPreferences().iCloudSync }
        set {
            DeckhandPreferences().iCloudSync = newValue
            iCloudSyncChanged += 1
            guard mode == .live else { return }
            let keys = servers.flatMap(SecretKey.all(for:))
            try? KeychainSecretStore.resave(keys, synchronizable: newValue)
        }
    }
}
