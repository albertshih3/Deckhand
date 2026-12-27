import Foundation
import Observation
import DockgeMock

/// Output from a server-side terminal (compose progress or logs).
public enum TerminalEvent: Sendable, Hashable {
    case output(String)
    case exit(code: Int)
}

/// The live connection to one Dockge server, observed by the UI.
///
/// Resolves an endpoint, connects, logs in with the stored token, mirrors pushed state
/// (stacks, agents, server info) and reconnects with backoff when the connection drops
/// or the network changes. Shows the last snapshot immediately while it connects.
@MainActor
@Observable
public final class ServerSession: Identifiable {
    public enum Phase: Sendable, Hashable {
        case idle
        /// Resolving an endpoint (`nil`) or connecting to the resolved one.
        case connecting(EndpointResolution?)
        case connected(EndpointResolution)
        /// No usable token. The message explains why, e.g. after a password change.
        case needsLogin(String?)
        case waitingToRetry(attempt: Int, error: String)
        case stopped
    }

    /// Everything the session talks to, injectable for tests and mock mode.
    public struct Dependencies: Sendable {
        public var secrets: any SecretStore
        public var resolver: EndpointResolver
        public var networkContext: @Sendable () async -> NetworkContext
        public var makeTransport: @Sendable (DockgeEndpoint) -> any DockgeTransport
        public var snapshots: any SnapshotStore
        public var backoff: Backoff
        public var sleep: @Sendable (Duration) async throws -> Void
        public var now: @Sendable () -> Date

        public init(
            secrets: any SecretStore,
            resolver: EndpointResolver,
            networkContext: @escaping @Sendable () async -> NetworkContext,
            makeTransport: @escaping @Sendable (DockgeEndpoint) -> any DockgeTransport = { _ in makeDefaultTransport() },
            snapshots: any SnapshotStore,
            backoff: Backoff = Backoff(),
            sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
            now: @escaping @Sendable () -> Date = { Date() }
        ) {
            self.secrets = secrets
            self.resolver = resolver
            self.networkContext = networkContext
            self.makeTransport = makeTransport
            self.snapshots = snapshots
            self.backoff = backoff
            self.sleep = sleep
            self.now = now
        }

        /// Real network, Keychain and on-disk snapshots.
        public static func live(secrets: any SecretStore, network: NetworkMonitor, wifi: any WiFiNameProvider = SystemWiFiNameProvider()) -> Dependencies {
            Dependencies(
                secrets: secrets,
                resolver: .http(),
                networkContext: { await network.context(wifi: wifi) },
                snapshots: FileSnapshotStore.standard()
            )
        }

        /// Talks to an in-memory `MockDockge`. Every endpoint is "reachable".
        public static func mock(
            _ server: MockDockge,
            secrets: any SecretStore = InMemorySecretStore(),
            network: NetworkContext = NetworkContext(isConnected: true, isOnWiFi: true, wifiName: "HomeNet"),
            backoff: Backoff = Backoff(initial: .milliseconds(50), maximum: .seconds(1))
        ) -> Dependencies {
            Dependencies(
                secrets: secrets,
                resolver: EndpointResolver { _ in true },
                networkContext: { network },
                makeTransport: { _ in server.makeTransport() },
                snapshots: InMemorySnapshotStore(),
                backoff: backoff
            )
        }
    }

    public nonisolated let id: UUID
    public private(set) var config: ServerConfig
    public private(set) var phase: Phase = .idle
    public private(set) var stacksByAgent: [String: [StackSummary]] = [:]
    public private(set) var agents: [AgentInfo] = []
    public private(set) var serverInfo: ServerInfo?
    /// When the stack list was last received (or the snapshot was saved).
    public private(set) var lastUpdated: Date?
    /// True while showing the cached snapshot rather than live data.
    public private(set) var isShowingSnapshot = false
    /// Whether this connection has received the stack list yet. Dockge sends it after
    /// login, but building it can take a few seconds on a busy server.
    public private(set) var hasReceivedStackList = false
    /// How many services are up in each running stack, refreshed after every stack list.
    /// Dockge reports a stack as running when any container runs; this tells partial apart.
    public private(set) var health: [StackRef: StackHealth] = [:]
    @ObservationIgnored private var healthTask: Task<Void, Never>?

    @ObservationIgnored private let dependencies: Dependencies
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var connection: DockgeConnection?
    @ObservationIgnored private var terminalSubscribers: [UUID: (terminal: String, continuation: AsyncStream<TerminalEvent>.Continuation)] = [:]
    @ObservationIgnored private var logRetains: [StackRef: Int] = [:]
    @ObservationIgnored private var pendingNetworkReconnect = false

    /// True while this session has running, reconciling or queued work. Network path changes
    /// are deferred until the work finishes, so an in-flight action's ack isn't dropped.
    @ObservationIgnored public var isBusy = false {
        didSet {
            guard oldValue, !isBusy, pendingNetworkReconnect else { return }
            pendingNetworkReconnect = false
            networkDidChange()
        }
    }

    public init(config: ServerConfig, dependencies: Dependencies) {
        self.id = config.id
        self.config = config
        self.dependencies = dependencies
        if let snapshot = dependencies.snapshots.load(server: config.id) {
            stacksByAgent = snapshot.stacksByAgent
            lastUpdated = snapshot.savedAt
            isShowingSnapshot = true
        }
    }

    // MARK: Derived state

    /// All stacks, the local agent's first, each agent's sorted by name.
    public var stacks: [StackSummary] {
        stacksByAgent.keys.sorted().flatMap { stacksByAgent[$0] ?? [] }
    }

    public var capabilities: Dockge.Capabilities { Dockge.Capabilities(version: serverInfo?.version) }

    public var isConnected: Bool {
        if case .connected = phase { true } else { false }
    }

    /// The endpoint in use, when connected or connecting to a resolved one.
    public var resolution: EndpointResolution? {
        switch phase {
        case .connected(let resolution): resolution
        case .connecting(let resolution): resolution
        default: nil
        }
    }

    public var hasStoredLogin: Bool {
        (try? dependencies.secrets.string(for: .dockgeToken(server: id))) != nil
    }

    // MARK: Lifecycle

    /// Starts connecting (no-op if already running).
    public func start() {
        guard runTask == nil else { return }
        runTask = Task { [weak self] in await self?.runLoop() }
    }

    /// Disconnects and stops reconnecting (e.g. when the app goes to the background).
    public func stop() async {
        pendingNetworkReconnect = false
        runTask?.cancel()
        runTask = nil
        let connection = self.connection
        self.connection = nil
        await connection?.disconnect()
        phase = .stopped
    }

    /// Drops the current connection and starts over (re-resolving the endpoint).
    public func reconnect() {
        runTask?.cancel()
        runTask = nil
        phase = .connecting(nil)
        if let connection {
            self.connection = nil
            Task { await connection.disconnect() }
        }
        start()
    }

    /// Call when the network path changes: the best endpoint may be different now. While an
    /// action is running or queued, keep the current socket (it carries the ack); reconnect
    /// when the session stops being busy. A really dead socket still reconnects via the
    /// existing close/heartbeat path.
    public func networkDidChange() {
        guard runTask != nil else { return }
        if isBusy {
            pendingNetworkReconnect = true
            return
        }
        reconnect()
    }

    /// Waits until connected, starting the connection loop if needed. Counts awake time
    /// only, so a suspension doesn't use up the timeout before a reconnect is tried.
    public func waitUntilConnected(timeout: Duration = .seconds(120), poll: Duration = .milliseconds(250)) async -> Bool {
        let timeoutSeconds = AwakeClock.seconds(timeout)
        var clock = AwakeClock(pollInterval: poll, now: dependencies.now)
        while !isConnected {
            guard clock.elapsed < timeoutSeconds, !Task.isCancelled else { return false }
            start()
            try? await Task.sleep(for: poll)
            clock.tick()
        }
        return true
    }

    /// Applies an edited config (endpoints, mode) and reconnects if running.
    public func update(config: ServerConfig) {
        precondition(config.id == id, "config belongs to another server")
        let changed = config != self.config
        self.config = config
        if changed, runTask != nil { reconnect() }
    }

    // MARK: Auth

    /// Logs in on a short-lived connection, stores the token, then (re)connects.
    /// Call again with `twoFactorCode` after `.twoFactorRequired`.
    @discardableResult
    public func login(username: String, password: String, twoFactorCode: String? = nil) async throws -> LoginOutcome {
        let resolution = try await dependencies.resolver.resolve(config, context: await dependencies.networkContext())
        let connection = try makeConnection(for: resolution)
        try await connection.connect()
        let outcome: LoginOutcome
        do {
            outcome = try await connection.login(username: username, password: password, twoFactorCode: twoFactorCode)
        } catch {
            await connection.disconnect()
            throw error
        }
        await connection.disconnect()
        if case .loggedIn(let token) = outcome {
            try dependencies.secrets.set(token, for: .dockgeToken(server: id))
            reconnect()
        }
        return outcome
    }

    /// Forgets the token and cached stacks.
    public func logout() async {
        try? dependencies.secrets.delete(.dockgeToken(server: id))
        await stop()
        dependencies.snapshots.delete(server: id)
        stacksByAgent = [:]
        agents = []
        serverInfo = nil
        lastUpdated = nil
        isShowingSnapshot = false
        phase = .needsLogin(nil)
    }

    // MARK: Using the connection

    /// Runs `body` with the live connection. Throws `.notConnected` unless connected.
    public func withConnection<T: Sendable>(_ body: @Sendable (DockgeConnection) async throws -> T) async throws -> T {
        guard isConnected, let connection else { throw DockgeError.notConnected }
        return try await body(connection)
    }

    /// Asks Dockge to push a fresh stack list.
    public func refresh() async throws {
        try await withConnection { try await $0.requestStackList() }
    }

    // MARK: Stacks and logs

    /// The stack with its compose file and `.env`.
    ///
    /// Dockge subscribes the connection to the stack's logs whenever it's fetched; unless
    /// something holds the logs open (`openLogs`), this unsubscribes again so logs don't
    /// stream for nothing.
    public func stackDetail(_ ref: StackRef) async throws -> StackDetail {
        let detail = try await withConnection { try await $0.stack(ref) }
        if logRetains[ref, default: 0] == 0 {
            try? await withConnection { try await $0.leaveLogs(ref) }
        }
        return detail
    }

    /// Subscribes to a stack's logs and returns what Dockge has buffered so far. Live lines
    /// arrive on `terminal(TerminalName.combined(ref))`. Balance with `closeLogs(_:)`.
    public func openLogs(_ ref: StackRef) async throws -> String {
        logRetains[ref, default: 0] += 1
        do {
            return try await withConnection { try await $0.joinLogs(ref) }
        } catch {
            releaseLogs(ref)
            throw error
        }
    }

    /// Releases a subscription from `openLogs(_:)`; the last one unsubscribes.
    public func closeLogs(_ ref: StackRef) async {
        guard releaseLogs(ref) else { return }
        try? await withConnection { try await $0.leaveLogs(ref) }
    }

    /// Whether any view holds `ref`'s logs open.
    public func isHoldingLogs(_ ref: StackRef) -> Bool { logRetains[ref, default: 0] > 0 }

    /// Returns true when the last retain was released.
    @discardableResult
    private func releaseLogs(_ ref: StackRef) -> Bool {
        let count = max(0, logRetains[ref, default: 0] - 1)
        logRetains[ref] = count == 0 ? nil : count
        return count == 0
    }

    /// Output of a server-side terminal (e.g. `TerminalName.compose(ref)`) from now on.
    /// The stream ends when the session's connection is replaced; resubscribe after reconnecting.
    public func terminal(_ name: String) -> AsyncStream<TerminalEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: TerminalEvent.self, bufferingPolicy: .unbounded)
        let token = UUID()
        terminalSubscribers[token] = (name, continuation)
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.terminalSubscribers[token] = nil }
        }
        return stream
    }

    // MARK: Run loop

    private enum ServeOutcome {
        case needsLogin
        case lost(wasConnected: Bool, reason: String)
    }

    private func runLoop() async {
        var attempt = 0
        while !Task.isCancelled {
            let failure: String
            do {
                switch try await connectAndServe() {
                case .needsLogin:
                    runTask = nil
                    return
                case .lost(let wasConnected, let reason):
                    if wasConnected { attempt = 0 }
                    failure = reason
                }
            } catch {
                failure = Self.describe(error)
            }
            if Task.isCancelled { return }
            phase = .waitingToRetry(attempt: attempt + 1, error: failure)
            do {
                try await dependencies.sleep(dependencies.backoff.delay(forAttempt: attempt))
            } catch {
                return
            }
            attempt += 1
        }
    }

    private func connectAndServe() async throws -> ServeOutcome {
        phase = .connecting(nil)
        let resolution = try await dependencies.resolver.resolve(config, context: await dependencies.networkContext())
        try Task.checkCancellation()
        phase = .connecting(resolution)

        guard let token = try dependencies.secrets.string(for: .dockgeToken(server: id)) else {
            phase = .needsLogin(nil)
            return .needsLogin
        }

        let connection = try makeConnection(for: resolution)
        self.connection = connection
        do {
            try await connection.connect()
            try Task.checkCancellation()
            try await connection.loginByToken(token)
        } catch DockgeError.authenticationFailed(let message) {
            await drop(connection)
            try? dependencies.secrets.delete(.dockgeToken(server: id))
            phase = .needsLogin(message)
            return .needsLogin
        } catch {
            await drop(connection)
            throw error
        }
        try Task.checkCancellation()

        hasReceivedStackList = false
        phase = .connected(resolution)
        for await event in connection.events {
            apply(event, from: connection)
        }
        if Task.isCancelled { throw CancellationError() }

        let reason = await connection.closeReason.map(Self.describe) ?? "Disconnected"
        if self.connection === connection { self.connection = nil }
        endTerminalSubscriptions()
        return .lost(wasConnected: true, reason: reason)
    }

    private func drop(_ connection: DockgeConnection) async {
        if self.connection === connection { self.connection = nil }
        await connection.disconnect()
    }

    private func makeConnection(for resolution: EndpointResolution) throws -> DockgeConnection {
        let endpoint = DockgeEndpoint(url: resolution.endpoint.url, headers: try resolution.endpoint.headers(from: dependencies.secrets))
        return DockgeConnection(endpoint: endpoint, transport: dependencies.makeTransport(endpoint))
    }

    private func apply(_ event: DockgeEvent, from connection: DockgeConnection) {
        guard self.connection === connection else { return }
        switch event {
        case .stackList(let agent, let stacks):
            stacksByAgent[agent] = stacks
            hasReceivedStackList = true
            scheduleHealthRefresh()
            lastUpdated = dependencies.now()
            isShowingSnapshot = false
            dependencies.snapshots.save(StackSnapshot(savedAt: lastUpdated!, stacksByAgent: stacksByAgent), server: id)
        case .agentList(let list):
            agents = list
            let known = Set(list.map(\.endpoint))
            stacksByAgent = stacksByAgent.filter { known.contains($0.key) }
        case .info(let info):
            if info.version != nil || serverInfo == nil { serverInfo = info }
        case .terminalWrite(let terminal, let data):
            for subscriber in terminalSubscribers.values where subscriber.terminal == terminal {
                subscriber.continuation.yield(.output(data))
            }
        case .terminalExit(let terminal, let code):
            for subscriber in terminalSubscribers.values where subscriber.terminal == terminal {
                subscriber.continuation.yield(.exit(code: code))
            }
        case .refresh:
            Task { try? await connection.requestStackList() }
        default:
            break
        }
    }

    /// Re-reads service statuses of running stacks shortly after the list changes (coalesced).
    private func scheduleHealthRefresh() {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await self?.refreshHealth()
        }
    }

    /// Fetches service statuses for every running stack and updates `health`.
    public func refreshHealth() async {
        let running = stacks.filter { $0.status == .running && $0.isManagedByDockge }.map(\.ref)
        var updated: [StackRef: StackHealth] = [:]
        for ref in running {
            guard !Task.isCancelled else { return }
            if let statuses = try? await withConnection({ try await $0.serviceStatus(ref) }) {
                updated[ref] = StackHealth(statuses: statuses)
            } else if let previous = health[ref] {
                updated[ref] = previous
            }
        }
        guard !Task.isCancelled else { return }
        health = updated
    }

    private func endTerminalSubscriptions() {
        let subscribers = terminalSubscribers.values
        terminalSubscribers = [:]
        for subscriber in subscribers { subscriber.continuation.finish() }
    }

    static func describe(_ error: any Error) -> String {
        (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
