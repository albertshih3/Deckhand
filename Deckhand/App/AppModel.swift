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
    /// Image update checks for saved servers (registries + GitHub releases; the demo registry in mock mode).
    private let serverUpdates: UpdateChecker
    /// The demo server always uses the demo registry, so it shows updates even in the real app.
    private let demoUpdates = DeckhandRuntime.makeDemoUpdateChecker()

    /// Set when a notification is tapped; the Activity tab opens it.
    var openActivityRequest: ActionCenter.Activity.ID?
    private(set) var isInBackground = false

    @ObservationIgnored private let keeper = BackgroundActionKeeper()
    @ObservationIgnored private let notifier = ActionNotifier()

    private(set) var servers: [ServerConfig] = []
    private(set) var sessions: [UUID: ServerSession] = [:]
    private(set) var demoSession: ServerSession?
    /// Set when iCloud storage couldn't be opened and a local store is used instead.
    private(set) var storageWarning: String?

    var selectedServerID: UUID? {
        didSet { UserDefaults.standard.set(selectedServerID?.uuidString, forKey: Self.selectedServerKey) }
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

    init(mode: Mode) {
        self.mode = mode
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
        selectedServerID = UserDefaults.standard.string(forKey: Self.selectedServerKey).flatMap(UUID.init(uuidString:))
        reload()

        configureActions()

        if mode == .mock {
            let session = DeckhandRuntime.makeMockSession()
            demoSession = session
            session.start()
        }
        if let network {
            networkTask = Task { [weak self] in
                for await _ in network.changes { self?.networkChanged() }
            }
        }
    }

    /// A model running the demo server, for SwiftUI previews.
    static func preview(connected: Bool = true) -> AppModel {
        let model = AppModel(mode: .preview)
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
        for session in allSessions { session.start() }
        reconcileInterruptedActions()
        // Connected sessions; others check when they connect (StackListView).
        for session in allSessions where session.isConnected {
            Task { await updates(for: session.id).checkIfDue(session) }
        }
    }

    /// Checks how actions that were interrupted (or running when Deckhand quit) ended.
    func reconcileInterruptedActions() {
        for session in allSessions where actions.needsReconciliation(server: session.id) {
            Task { await actions.reconcile(in: session) }
        }
    }

    /// Disconnects idle servers. Servers with an action in flight stay connected (the
    /// background task keeps the app running) and are stopped when it finishes.
    func sceneEnteredBackground() async {
        isInBackground = true
        for session in allSessions where !hasRunningActions(session.id) {
            await session.stop()
        }
    }

    private func hasRunningActions(_ server: UUID) -> Bool {
        actions.running.contains { $0.key.server == server }
    }

    // MARK: Actions in the background

    private func configureActions() {
        guard mode != .preview else { return }
        notifier.activate()
        notifier.onOpenActivity = { [weak self] id in self?.openActivityRequest = id }

        actions.hooks = ActionCenter.Hooks(
            willStart: { [weak self] activity in
                guard let self else { return }
                if self.mode == .live { await self.notifier.requestAuthorizationIfNeeded() }
                self.keeper.begin(activity: activity.id, title: activity.action.inProgressTitle(for: activity.key.ref.name), subtitle: activity.serverName)
            },
            progress: { [weak self] id, fraction, status in
                self?.keeper.update(activity: id, fraction: fraction, status: status)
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

    /// Updates every stack with an image update, one at a time, through the action center
    /// (background continuation, progress and notifications as for a single update).
    func updateAll(in session: ServerSession) async {
        for ref in updates(for: session.id).stacksWithUpdates(server: session.id) {
            guard session.isConnected, actions.runningAction(for: ref, server: session.id) == nil else { continue }
            await actions.perform(.update, on: ref, in: session)
        }
    }

    private func actionFinished(_ activity: ActionCenter.Activity) {
        keeper.finish(activity: activity.id, success: activity.outcome == .succeeded)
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

        if !hasRunningActions(activity.key.server), let session = session(id: activity.key.server) {
            Task { await session.stop() }
        }
    }

    private func networkChanged() {
        for session in allSessions { session.networkDidChange() }
    }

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
