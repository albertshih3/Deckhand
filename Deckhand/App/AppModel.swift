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
    let actions = ActionCenter()
    let favorites = FavoritesStore()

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
        let preferences = DeckhandPreferences()
        var warning: String?
        let container: ModelContainer
        switch mode {
        case .live:
            // CloudKit traps (asynchronously, uncatchably) without the iCloud entitlement, e.g. in
            // unsigned simulator builds. Only use it when an iCloud account is available.
            let iCloudAvailable = FileManager.default.ubiquityIdentityToken != nil
            do {
                container = try DeckhandStorage.makeContainer(iCloudSync: preferences.iCloudSync && iCloudAvailable)
                if preferences.iCloudSync && !iCloudAvailable {
                    warning = String(localized: "Sign in to iCloud to sync servers across your devices. They're saved on this device for now.")
                }
            } catch {
                warning = String(localized: "iCloud storage is unavailable, so servers are saved on this device only.")
                container = (try? DeckhandStorage.makeContainer(iCloudSync: false))
                    ?? (try! DeckhandStorage.makeContainer(iCloudSync: false, inMemory: true))
            }
            secrets = KeychainSecretStore(synchronizable: preferences.iCloudSync)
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
        for session in allSessions { session.start() }
    }

    func sceneEnteredBackground() async {
        for session in allSessions { await session.stop() }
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

    var iCloudSync: Bool {
        get { DeckhandPreferences().iCloudSync }
        set {
            DeckhandPreferences().iCloudSync = newValue
            guard mode == .live else { return }
            let keys = servers.flatMap(SecretKey.all(for:))
            try? KeychainSecretStore.resave(keys, synchronizable: newValue)
        }
    }
}
