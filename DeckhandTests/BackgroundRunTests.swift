import Foundation
import Testing
import DockgeMock
@testable import Deckhand
@testable import DeckhandKit

@MainActor
final class FakeBackgroundTaskDriver: BackgroundTaskDriving {
    var onExpired: ((UUID) -> Void)?
    var begins: [(id: UUID, title: String, subtitle: String)] = []
    var updates: [(id: UUID, fraction: Double, title: String, subtitle: String)] = []
    var completions: [(id: UUID, success: Bool)] = []
    var expiredCompletions: [(id: UUID, title: String, subtitle: String)] = []

    func begin(runID: UUID, title: String, subtitle: String) {
        begins.append((runID, title, subtitle))
    }

    func update(runID: UUID, fraction: Double, title: String, subtitle: String) {
        updates.append((runID, fraction, title, subtitle))
    }

    func complete(runID: UUID, success: Bool) {
        completions.append((runID, success))
    }

    func completeExpired(runID: UUID, title: String, subtitle: String) {
        expiredCompletions.append((runID, title, subtitle))
    }

    func expireCurrent() {
        if let id = begins.last?.id { onExpired?(id) }
    }
}

@MainActor
final class FakeLiveActivityDriver: LiveActivityDriving {
    var starts: [(id: UUID, content: ActionActivityContent)] = []
    var updates: [(id: UUID, content: ActionActivityContent)] = []
    var finishes: [(id: UUID, content: ActionActivityContent)] = []
    var endedLeftovers = 0

    func start(runID: UUID, serverName: String, accent: String, content: ActionActivityContent) {
        starts.append((runID, content))
    }

    func update(runID: UUID, content: ActionActivityContent) {
        updates.append((runID, content))
    }

    func finish(runID: UUID, content: ActionActivityContent) {
        finishes.append((runID, content))
    }

    func endLeftoverActivities() {
        endedLeftovers += 1
    }

    var last: (id: UUID, content: ActionActivityContent)? { finishes.last ?? updates.last ?? starts.last }
}

@MainActor
@Suite struct BackgroundRunTests {
    let config = ServerConfig(name: "Home Server", endpoints: [EndpointConfig(kind: .local, url: URL(string: "http://192.168.1.10:5001")!, wifiNames: ["HomeNet"])])

    func makeSession(
        server: MockDockge,
        config: ServerConfig? = nil,
        makeTransport: (@Sendable (DockgeEndpoint) -> any DockgeTransport)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) -> ServerSession {
        let config = config ?? self.config
        let secrets = InMemorySecretStore()
        try? secrets.set(MockDockge.demoToken, for: .dockgeToken(server: config.id))
        var dependencies = ServerSession.Dependencies.mock(server, secrets: secrets, backoff: Backoff(initial: .milliseconds(20), maximum: .milliseconds(80), jitter: 0))
        dependencies.snapshots = InMemorySnapshotStore()
        dependencies.now = now
        if let makeTransport { dependencies.makeTransport = makeTransport }
        return ServerSession(config: config, dependencies: dependencies)
    }

    func waitUntil(_ condition: @MainActor () -> Bool, timeout: Duration = .seconds(5)) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    func trackFinishes(_ model: AppModel) -> () -> Int {
        var count = 0
        let original = model.actions.hooks.didFinish
        model.actions.hooks.didFinish = { activity in
            count += 1
            original(activity)
        }
        return { count }
    }

    func trackOutcomes(_ model: AppModel) -> () -> [ActionCenter.Outcome?] {
        var outcomes: [ActionCenter.Outcome?] = []
        let original = model.actions.hooks.didFinish
        model.actions.hooks.didFinish = { activity in
            outcomes.append(activity.outcome)
            original(activity)
        }
        return { outcomes }
    }

    @Test func batchOfThreeKeepsOneRunAndOneTaskAndStaysConnectedInBackground() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(40))
        let session = makeSession(server: server)
        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .mock, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver, mockDemoSession: session)
        await waitUntil { session.isConnected && session.hasReceivedStackList }
        let finishCount = trackFinishes(model)

        let refs = [StackRef.local("immich"), StackRef.local("jellyfin"), StackRef.local("paperless")]
        let update = Task { await model.update(refs, in: session) }
        await waitUntil { model.actions.running.count == 1 }
        await model.sceneEnteredBackground()
        #expect(session.phase != .stopped)

        var stoppedWhileWorking = false
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                if session.phase == .stopped { stoppedWhileWorking = true }
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await update.value
        monitor.cancel()
        await waitUntil { session.phase == .stopped }

        #expect(!stoppedWhileWorking)
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == true)
        #expect(activityDriver.starts.count == 1)
        #expect(activityDriver.finishes.count == 1)
        #expect(finishCount() == 3)
        #expect(model.actions.running.isEmpty)
    }

    @Test func droppedConnectionMidUpdateEndsSucceededAndFinishesOnce() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(100))
        let session = makeSession(server: server)
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        model.actions.reconcileConfiguration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(25), emptyDuration: .milliseconds(100),
            unchangedDuration: .seconds(2), timeout: .seconds(5)
        )
        model.actions.reconnectTimeout = .seconds(5)
        let finishCount = trackFinishes(model)

        let ref = StackRef.local("immich")
        let perform = Task { await model.actions.perform(.update, on: ref, in: session) }
        await waitUntil { model.actions.runningAction(for: ref, server: session.id) != nil }
        await server.dropAllConnections()
        let outcome = await perform.value

        #expect(outcome == .succeeded)
        #expect(finishCount() == 1)
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == true)
        #expect(activityDriver.finishes.count == 1)
        if case .succeeded = activityDriver.finishes.first?.content.phase {} else {
            Issue.record("expected the Live Activity to end successfully")
        }
    }

    @Test func serverErrorReportsFailure() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(30))
        await server.setFailing("jellyfin")
        let session = makeSession(server: server)
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        let finishCount = trackFinishes(model)

        let outcome = await model.actions.perform(.update, on: .local("jellyfin"), in: session)
        if case .failed(let message) = outcome {
            #expect(message.contains("check the terminal output"))
        } else {
            Issue.record("expected failure, got \(outcome)")
        }
        #expect(finishCount() == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == false)
        if case .failed = activityDriver.finishes.first?.content.phase {} else {
            Issue.record("expected the Live Activity to end failed")
        }
    }

    @Test func expirationCompletesTaskWithoutFailingAction() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(80))
        let session = makeSession(server: server)
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        let finishCount = trackFinishes(model)

        let ref = StackRef.local("jellyfin")
        let perform = Task { await model.actions.perform(.update, on: ref, in: session) }
        await waitUntil { model.actions.runningAction(for: ref, server: session.id) != nil }
        taskDriver.expireCurrent()
        #expect(taskDriver.expiredCompletions.count == 1)
        #expect(taskDriver.expiredCompletions.first?.title.contains("Still running") == true)
        #expect(taskDriver.expiredCompletions.first?.subtitle.contains("server") == true)

        let outcome = await perform.value
        #expect(outcome == .succeeded)
        #expect(finishCount() == 1)
        #expect(taskDriver.expiredCompletions.count == 1)
        #expect(taskDriver.completions.allSatisfy { $0.success })
        if case .succeeded = activityDriver.finishes.first?.content.phase {} else {
            Issue.record("expiration must not fail the action")
        }
    }

    @Test func progressNeverDecreasesAndNeverCompletesBeforeTheEnd() async {
        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: activityDriver)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)

        var activity = ActionCenter.Activity(key: .init(server: UUID(), ref: .local("immich")), serverName: "Home", action: .update, startedAt: .now)
        activity.wasRunning = true
        coordinator.planBatch(server: activity.key.server, serverName: "Home", refs: [.local("immich")])
        coordinator.actionWillStart(activity)
        for fraction in [0.2, 0.55, 0.4, 0.7, 0.3, 0.89] {
            activity.progress = ComposeProgress(phase: .downloading, completed: 1, total: 4, downloadFraction: fraction, fraction: fraction)
            coordinator.actionProgress(activity)
        }
        let during = taskDriver.updates.map(\.fraction)
        #expect(!during.isEmpty)
        #expect(during.allSatisfy { $0 < 1 })
        #expect(zip(during, during.dropFirst()).allSatisfy { $0 <= $1 })
        let liveDuring = activityDriver.updates.map(\.content.fraction)
        #expect(zip(liveDuring, liveDuring.dropFirst()).allSatisfy { $0 <= $1 })

        var finished = activity
        finished.outcome = .succeeded
        finished.finishedAt = .now
        finished.progress.fraction = 1
        coordinator.actionFinished(finished)
        #expect(taskDriver.completions.count == 1)
        #expect(activityDriver.finishes.last?.content.fraction == 1)
    }

    @Test(.timeLimit(.minutes(1))) func queuedStackIsNotOfferedOrStartedTwiceDuringUpdateAll() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(80))
        let session = makeSession(server: server, config: DeckhandRuntime.mockServer)
        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let preferencesName = "BackgroundRunTests-\(UUID().uuidString)"
        let preferences = StackPreferences(defaults: UserDefaults(suiteName: preferencesName)!, key: "test")
        let model = AppModel(
            mode: .mock,
            preferences: preferences,
            backgroundTaskDriver: taskDriver,
            liveActivityDriver: activityDriver,
            mockDemoSession: session
        )
        await waitUntil { session.isConnected && session.hasReceivedStackList }
        await model.updates(for: session.id).check(session)
        #expect(Set(model.stacksToUpdate(in: session).map(\.name)) == ["immich", "jellyfin"])
        let beforeIDs = Set(model.actions.activities.map(\.id))

        let update = Task { await model.updateAll(in: session) }
        await waitUntil {
            model.actions.runningAction(for: .local("immich"), server: session.id) != nil
                && model.isQueued(.local("jellyfin"), server: session.id)
        }
        #expect(model.queuedStacks.contains(.init(server: session.id, ref: .local("jellyfin"))))
        #expect(model.stacksToUpdate(in: session).isEmpty)
        let countWhileRunning = model.actions.activities.count

        // Tapping Update All or Update on the queued stack again starts nothing and records no failure.
        await model.updateAll(in: session)
        await model.update([.local("jellyfin")], in: session)
        #expect(model.actions.activities.count == countWhileRunning)
        #expect(model.actions.lastFailure == nil)

        await update.value
        await waitUntil { model.actions.running.isEmpty && model.queuedStacks.isEmpty && !session.isBusy }

        #expect(model.queuedStacks.isEmpty)
        #expect(!session.isBusy)
        #expect(model.actions.running.isEmpty)
        let newer = model.actions.activities.filter { !beforeIDs.contains($0.id) }
        #expect(Set(newer.map(\.key.ref.name)) == ["immich", "jellyfin"])
        #expect(newer.allSatisfy { $0.outcome == .succeeded })
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == true)
        #expect(activityDriver.starts.count == 1)
        #expect(activityDriver.finishes.count == 1)
    }

    @Test func finishedBatchContentUsesBatchCountsNotLastStackImages() {
        let taskDriver = FakeBackgroundTaskDriver()
        let live = FakeLiveActivityDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: live)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)
        let server = UUID()
        let start = Date(timeIntervalSince1970: 8_000)
        let refs = [StackRef.local("immich"), StackRef.local("jellyfin")]
        coordinator.planBatch(server: server, serverName: "Home", refs: refs)
        for (index, ref) in refs.enumerated() {
            var activity = ActionCenter.Activity(key: .init(server: server, ref: ref), serverName: "Home", action: .update, startedAt: start.addingTimeInterval(Double(index)))
            activity.wasRunning = true
            coordinator.actionWillStart(activity)
            activity.progress = ComposeProgress(phase: .downloading, completed: 2, total: 4, containers: 4, downloadFraction: 0.9, fraction: 0.95)
            coordinator.actionProgress(activity)
            activity.outcome = .succeeded
            activity.finishedAt = start.addingTimeInterval(Double(index) + 0.5)
            activity.progress.fraction = 1
            coordinator.actionFinished(activity)
        }
        let final = live.finishes.last?.content
        #expect(final?.title == "Updated 2 stacks")
        #expect(final?.status == "2 done")
        #expect(final?.imagesDone == 0)
        #expect(final?.imagesTotal == 0)
        #expect(final?.containers == 0)
        #expect(final?.imagesLabel() == nil)
        #expect(final?.containersLabel() == nil)
    }

    @Test func activityRowTitlesMatchTheActionState() {
        let server = UUID()
        let ref = StackRef.local("immich")
        var activity = ActionCenter.Activity(key: .init(server: server, ref: ref), serverName: "Home", action: .update, startedAt: .now)
        #expect(activity.displayTitle == "Updating immich")

        activity.isReconnecting = true
        #expect(activity.displayTitle == "Updating immich")

        activity.isReconnecting = false
        activity.outcome = .interrupted
        #expect(activity.displayTitle == "Updating immich")

        activity.outcome = .succeeded
        #expect(activity.displayTitle == "Updated immich")
    }

    @Test func stageMathsFollowTrackerWeights() {
        let running = ActivityStageMath.segments(action: "update", wasRunning: true)
        #expect(running.count == 3)
        #expect(running[0].kind == .download && running[0].end == 0.68)
        #expect(running[1].kind == .unpack && running[1].start == 0.68 && running[1].end == 0.80)
        #expect(running[2].kind == .restart && running[2].start == 0.80 && running[2].end == 1)

        let pull = ActivityStageMath.segments(action: "update", wasRunning: false)
        #expect(pull.count == 2)
        #expect(pull[0].end == 0.85 && pull[1].start == 0.85 && pull[1].end == 1)

        let single = ActivityStageMath.segments(action: "restart", wasRunning: true)
        #expect(single.count == 1 && single[0].kind == .apply && single[0].end == 1)

        let middle = ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.74)
        #expect(abs(middle[0].fraction - 1) < 0.0001)
        #expect(abs(middle[1].fraction - 0.5) < 0.0001)
        #expect(middle[2].fraction == 0)
        let done = ActivityStageMath.stages(action: "update", wasRunning: false, fraction: 1)
        #expect(done.allSatisfy { $0.fraction == 1 })
    }

    @Test func contentStateEncodesUnder4KBWithLongNamesAnd50QueuedStacks() throws {
        let long = String(repeating: "very-long-stack-name-", count: 40)
        let queue = (0..<50).map { ActivityQueueItem(name: "\(long)-\($0)", status: .waiting) }
        let content = ActionActivityContent(
            stack: long, action: "update", title: long, status: long,
            fraction: 0.42,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.42),
            imagesDone: 2, imagesTotal: 4, containers: 4,
            queue: queue, queueTotal: 50, queueDone: 2,
            startedAt: Date(timeIntervalSince1970: 0),
            phase: .failed(String(repeating: "error response from daemon: ", count: 30))
        )
        #expect(content.queue.count == 5)
        #expect(content.stack.count <= 40)
        #expect(content.title.count <= 80)
        #expect(content.status.count <= 80)
        let data = try JSONEncoder().encode(content)
        #expect(data.count < 4096)
        let decoded = try JSONDecoder().decode(ActionActivityContent.self, from: data)
        #expect(decoded.queueTotal == 50)
        #expect(decoded.queue.count == 5)
    }

    @Test(.timeLimit(.minutes(1))) func clockJumpWhileWaitingToReconnectStillEndsSucceeded() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(500))
        let session = makeSession(server: server)
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        model.actions.reconcileConfiguration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(25), emptyDuration: .milliseconds(100),
            unchangedDuration: .seconds(2), timeout: .seconds(5)
        )
        model.actions.reconnectTimeout = .seconds(2)
        let clock = TestJumpClock()
        model.actions.clockNow = { clock.now() }
        let finishCount = trackFinishes(model)

        let ref = StackRef.local("immich")
        let perform = Task { await model.actions.perform(.update, on: ref, in: session) }
        await waitUntil { model.actions.runningAction(for: ref, server: session.id) != nil }
        await server.setReachable(false)
        await server.dropAllConnections()
        await waitUntil { !session.isConnected && model.actions.running.contains { $0.isReconnecting } }
        // Let the wait loop initialise, then simulate a 5-minute suspension while the
        // connection is still down. The deadline must not expire on the jump.
        try? await Task.sleep(for: .milliseconds(30))
        clock.advance(300)
        try? await Task.sleep(for: .milliseconds(350))
        #expect(model.actions.running.contains { $0.isReconnecting })

        await server.setReachable(true)
        let outcome = await perform.value
        #expect(outcome == .succeeded)
        #expect(finishCount() == 1)
    }

    @Test(.timeLimit(.minutes(1))) func interruptedFinishThenReconcileSucceedsReachesAppModelOnceAndMarksUpdated() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(80))
        let session = makeSession(server: server, config: DeckhandRuntime.mockServer)
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        let checker = model.updates(for: session.id)
        await checker.check(session)
        let ref = StackRef.local("immich")
        #expect(checker.stacksWithUpdates(server: session.id).contains(ref))

        model.actions.reconcileConfiguration = ReconcileMonitor.Configuration(
            pollInterval: .milliseconds(25), emptyDuration: .milliseconds(100),
            unchangedDuration: .seconds(2), timeout: .seconds(5)
        )
        model.actions.reconnectTimeout = .milliseconds(200)
        let outcomes = trackOutcomes(model)

        let perform = Task { await model.actions.perform(.update, on: ref, in: session) }
        await waitUntil { model.actions.runningAction(for: ref, server: session.id) != nil }
        await server.setReachable(false)
        await server.dropAllConnections()
        let first = await perform.value
        #expect(first == .interrupted)
        #expect(outcomes().count == 1)
        if case .interrupted = outcomes().first ?? nil {} else {
            Issue.record("expected the interrupted finish first")
        }
        // The interrupted finish ended the run but did not mark the update done or start a new one.
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(activityDriver.starts.count == 1)
        #expect(activityDriver.finishes.count == 1)
        #expect(checker.stacksWithUpdates(server: session.id).contains(ref))

        await server.setReachable(true)
        await waitUntil { session.isConnected && session.lastUpdated != nil && !session.isShowingSnapshot }
        await model.actions.reconcile(in: session)

        #expect(outcomes().count == 2)
        if case .succeeded = outcomes().last ?? nil {} else {
            Issue.record("expected the real succeeded result to reach AppModel")
        }
        await waitUntil { !checker.stacksWithUpdates(server: session.id).contains(ref) }
        #expect(!checker.stacksWithUpdates(server: session.id).contains(ref))
        // The real result didn't start a new background task or Live Activity.
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(activityDriver.starts.count == 1)
        #expect(activityDriver.finishes.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func notConnectedOnSendRetriesOnceAfterReconnecting() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(30))
        let plan = NotConnectedPlan(failures: 1)
        let session = makeSession(server: server, makeTransport: { _ in
            NotConnectedTransport(inner: server.makeTransport(), plan: plan)
        })
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        let outcome = await model.actions.perform(.update, on: .local("immich"), in: session)

        #expect(outcome == .succeeded)
        #expect(plan.attempts == 2)
        #expect(await server.connectionCount >= 2)
        #expect(taskDriver.completions.first?.success == true)
    }

    @Test(.timeLimit(.minutes(1))) func notConnectedOnSendTwiceIsAFailure() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(30))
        let plan = NotConnectedPlan(failures: 10)
        let session = makeSession(server: server, makeTransport: { _ in
            NotConnectedTransport(inner: server.makeTransport(), plan: plan)
        })
        session.start()
        await waitUntil { session.isConnected && session.hasReceivedStackList }

        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .preview, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver)
        let finishCount = trackFinishes(model)
        let outcome = await model.actions.perform(.update, on: .local("immich"), in: session)

        if case .failed(let message) = outcome {
            #expect(message == "Not connected to Home Server.")
        } else {
            Issue.record("expected a not-connected failure, got \(outcome)")
        }
        #expect(plan.attempts == 2)
        #expect(finishCount() == 1)
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == false)
    }

    @Test(.timeLimit(.minutes(1))) func firstBatchStackFailingBeforeSendContinuesAndEndsNothingBusy() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(30))
        let plan = NotConnectedPlan(failures: 2, stackName: "immich")
        let session = makeSession(server: server, makeTransport: { _ in
            NotConnectedTransport(inner: server.makeTransport(), plan: plan)
        })
        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let model = AppModel(mode: .mock, backgroundTaskDriver: taskDriver, liveActivityDriver: activityDriver, mockDemoSession: session)
        await waitUntil { session.isConnected && session.hasReceivedStackList }
        let outcomes = trackOutcomes(model)

        await model.update([.local("immich"), .local("jellyfin")], in: session)

        #expect(outcomes().count == 2)
        if case .failed(let message) = outcomes().first ?? nil {
            #expect(message == "Not connected to Home Server.")
        } else {
            Issue.record("expected the first stack to fail before sending")
        }
        #expect(outcomes().last == .succeeded)
        #expect(model.actions.running.isEmpty)
        #expect(session.isBusy == false)
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(activityDriver.starts.count == 1)
        #expect(activityDriver.finishes.count == 1)
    }

    @Test func judgeRequiresAnEndedTerminalForUpdateDeployAndRestart() {
        #expect(ActionCenter.judge(.update, status: .running, output: "[+] Pulling 1/2", ended: false) == .unknown)
        #expect(ActionCenter.judge(.deploy, status: .running, output: "Creating", ended: false) == .unknown)
        #expect(ActionCenter.judge(.restart, status: .running, output: "Restarting", ended: false) == .unknown)
        #expect(ActionCenter.judge(.update, status: .running, output: "[+] Pulling 1/2", ended: true) == .succeeded)
        #expect(ActionCenter.judge(.start, status: .running, output: "Started", ended: false) == .succeeded)
        #expect(ActionCenter.judge(.stop, status: .exited, output: "", ended: false) == .succeeded)
        #expect(ActionCenter.judge(.down, status: .createdFile, output: "", ended: false) == .succeeded)
        #expect(ActionCenter.judge(.delete, status: nil, output: "", ended: false) == .succeeded)
    }

    @Test func batchContentNamesCurrentStackAndMixedRunDoesNotSayUpdated() {
        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: activityDriver)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)

        let server = UUID()
        let start = Date(timeIntervalSince1970: 2_000)
        let refs = [StackRef.local("immich"), StackRef.local("jellyfin")]
        coordinator.planBatch(server: server, serverName: "Home", refs: refs)

        var first = ActionCenter.Activity(key: .init(server: server, ref: refs[0]), serverName: "Home", action: .update, startedAt: start)
        first.wasRunning = true
        first.progress = ComposeProgress(phase: .downloading, completed: 1, total: 4, fraction: 0.3)
        coordinator.actionWillStart(first)
        let running = activityDriver.updates.last?.content ?? activityDriver.starts.last?.content
        #expect(running?.title == "Updating immich")
        #expect(running?.stack == "immich")
        #expect(running?.queueTotal == 2)
        #expect(taskDriver.begins.first?.title == "Updating 2 stacks")

        var doneFirst = first
        doneFirst.outcome = .succeeded
        doneFirst.finishedAt = start.addingTimeInterval(5)
        doneFirst.progress.fraction = 1
        coordinator.actionFinished(doneFirst)

        // A restart joins the same run: wording must not claim everything was updated.
        var second = ActionCenter.Activity(key: .init(server: server, ref: refs[1]), serverName: "Home", action: .restart, startedAt: start.addingTimeInterval(6))
        second.wasRunning = true
        second.progress = ComposeProgress(phase: .restarting, containers: 1, fraction: 0.5)
        coordinator.actionWillStart(second)
        #expect(activityDriver.updates.last?.content.title == "Restarting jellyfin")
        #expect(taskDriver.updates.last?.title == "Working on 2 stacks")

        var doneSecond = second
        doneSecond.outcome = .succeeded
        doneSecond.finishedAt = start.addingTimeInterval(10)
        doneSecond.progress.fraction = 1
        coordinator.actionFinished(doneSecond)
        #expect(activityDriver.finishes.last?.content.title == "Finished 2 stacks")
    }

    @Test func oldActionsOutsideRunDoNotChangeRunningBatch() {
        let taskDriver = FakeBackgroundTaskDriver()
        let live = FakeLiveActivityDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: live)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)
        let server = UUID()
        let start = Date(timeIntervalSince1970: 3_000)

        coordinator.planBatch(server: server, serverName: "Home", refs: [.local("jellyfin"), .local("immich")])
        var running = ActionCenter.Activity(key: .init(server: server, ref: .local("jellyfin")), serverName: "Home", action: .update, startedAt: start)
        running.wasRunning = true
        running.progress = ComposeProgress(phase: .downloading, completed: 1, total: 4, fraction: 0.25)
        coordinator.actionWillStart(running)

        // Old interrupted actions for the waiting stack finish outside this run: one succeeds,
        // one fails. Neither may touch the batch's counts, title or failure state.
        var oldSuccess = ActionCenter.Activity(key: .init(server: server, ref: .local("immich")), serverName: "Home", action: .update, startedAt: start.addingTimeInterval(-100))
        oldSuccess.outcome = .succeeded
        oldSuccess.finishedAt = start
        coordinator.actionFinished(oldSuccess)
        var oldFailure = oldSuccess
        oldFailure.id = UUID()
        oldFailure.outcome = .failed("old failure")
        coordinator.actionFinished(oldFailure)

        running.progress = ComposeProgress(phase: .downloading, completed: 1, total: 4, fraction: 0.3)
        coordinator.actionProgress(running)
        let content = live.updates.last?.content
        #expect(content?.title == "Updating jellyfin")
        #expect(content?.queueTotal == 2)
        #expect(content?.queueDone == 0)
        #expect(content?.queueFailed == 0)
        #expect(content?.queueWaiting == 1)

        var doneRunning = running
        doneRunning.outcome = .succeeded
        doneRunning.finishedAt = start.addingTimeInterval(1)
        doneRunning.progress.fraction = 1
        coordinator.actionFinished(doneRunning)

        var waiting = ActionCenter.Activity(key: .init(server: server, ref: .local("immich")), serverName: "Home", action: .update, startedAt: start.addingTimeInterval(2))
        waiting.wasRunning = true
        waiting.progress = ComposeProgress(phase: .starting, containers: 4, fraction: 0.5)
        coordinator.actionWillStart(waiting)
        var doneWaiting = waiting
        doneWaiting.outcome = .succeeded
        doneWaiting.finishedAt = start.addingTimeInterval(3)
        doneWaiting.progress.fraction = 1
        coordinator.actionFinished(doneWaiting)

        let final = live.finishes.last?.content
        #expect(final?.title == "Updated 2 stacks")
        #expect(final?.phase == .succeeded)
        #expect(final?.queueDone == 2)
        #expect(final?.queueFailed == 0)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == true)
        #expect(!coordinator.hasQueuedWork(server: server))
    }

    @Test func pendingPlansAreKeptPerServerAndSurviveOtherRuns() {
        let taskDriver = FakeBackgroundTaskDriver()
        let live = FakeLiveActivityDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: live)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)
        let serverA = UUID()
        let serverB = UUID()
        let start = Date(timeIntervalSince1970: 4_000)

        coordinator.planBatch(server: serverA, serverName: "A", refs: [.local("a1"), .local("a2")])
        coordinator.planBatch(server: serverB, serverName: "B", refs: [.local("b1"), .local("b2")])
        #expect(coordinator.hasQueuedWork(server: serverA))
        #expect(coordinator.hasQueuedWork(server: serverB))

        // B starts first: only B's plan is taken; A's plan stays queued and busy.
        var b1 = ActionCenter.Activity(key: .init(server: serverB, ref: .local("b1")), serverName: "B", action: .update, startedAt: start)
        b1.wasRunning = true
        coordinator.actionWillStart(b1)
        let bStart = live.starts.last?.content
        #expect(bStart?.queue.map(\.name) == ["b1", "b2"])
        #expect(bStart?.queueTotal == 2)
        #expect(coordinator.hasQueuedWork(server: serverA))
        #expect(coordinator.hasQueuedWork(server: serverB))

        var b1Done = b1
        b1Done.outcome = .succeeded
        b1Done.finishedAt = start.addingTimeInterval(1)
        b1Done.progress.fraction = 1
        coordinator.actionFinished(b1Done)
        var b2 = ActionCenter.Activity(key: .init(server: serverB, ref: .local("b2")), serverName: "B", action: .update, startedAt: start.addingTimeInterval(2))
        b2.wasRunning = true
        coordinator.actionWillStart(b2)
        var b2Done = b2
        b2Done.outcome = .succeeded
        b2Done.finishedAt = start.addingTimeInterval(3)
        b2Done.progress.fraction = 1
        coordinator.actionFinished(b2Done)

        // B's run ended; A's plan is still queued and busy for A, B is no longer busy.
        #expect(live.finishes.count == 1)
        #expect(coordinator.hasQueuedWork(server: serverA))
        #expect(!coordinator.hasQueuedWork(server: serverB))

        // A starts its own run with its own queue.
        var a1 = ActionCenter.Activity(key: .init(server: serverA, ref: .local("a1")), serverName: "A", action: .update, startedAt: start.addingTimeInterval(4))
        a1.wasRunning = true
        coordinator.actionWillStart(a1)
        let aStart = live.starts.last?.content
        #expect(aStart?.queue.map(\.name) == ["a1", "a2"])
        #expect(aStart?.queueTotal == 2)
        #expect(coordinator.hasQueuedWork(server: serverA))
        #expect(!coordinator.hasQueuedWork(server: serverB))

        var a1Done = a1
        a1Done.outcome = .succeeded
        a1Done.finishedAt = start.addingTimeInterval(5)
        a1Done.progress.fraction = 1
        coordinator.actionFinished(a1Done)
        var a2 = ActionCenter.Activity(key: .init(server: serverA, ref: .local("a2")), serverName: "A", action: .update, startedAt: start.addingTimeInterval(6))
        a2.wasRunning = true
        coordinator.actionWillStart(a2)
        var a2Done = a2
        a2Done.outcome = .succeeded
        a2Done.finishedAt = start.addingTimeInterval(7)
        a2Done.progress.fraction = 1
        coordinator.actionFinished(a2Done)

        #expect(live.finishes.count == 2)
        #expect(taskDriver.completions.count == 2)
        #expect(!coordinator.hasQueuedWork(server: serverA))
        #expect(!coordinator.hasQueuedWork(server: serverB))
    }

    @Test func secondServerPlanJoinsLiveRun() {
        let taskDriver = FakeBackgroundTaskDriver()
        let live = FakeLiveActivityDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: live)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)
        let serverA = UUID()
        let serverB = UUID()
        let start = Date(timeIntervalSince1970: 5_000)

        coordinator.planBatch(server: serverA, serverName: "A", refs: [.local("a1"), .local("a2")])
        coordinator.planBatch(server: serverB, serverName: "B", refs: [.local("b1"), .local("b2")])
        var a1 = ActionCenter.Activity(key: .init(server: serverA, ref: .local("a1")), serverName: "A", action: .update, startedAt: start)
        a1.wasRunning = true
        coordinator.actionWillStart(a1)
        #expect(live.starts.last?.content.queueTotal == 2)

        // B's action starts while A's run is live: B's pending queue joins that run.
        var b1 = ActionCenter.Activity(key: .init(server: serverB, ref: .local("b1")), serverName: "B", action: .update, startedAt: start.addingTimeInterval(1))
        b1.wasRunning = true
        coordinator.actionWillStart(b1)
        let joined = live.updates.last?.content
        #expect(joined?.queueTotal == 4)
        #expect(joined?.queue.map(\.name).contains("b2") == true)
        #expect(coordinator.hasQueuedWork(server: serverA))
        #expect(coordinator.hasQueuedWork(server: serverB))

        func finish(_ activity: ActionCenter.Activity, at offset: TimeInterval) -> ActionCenter.Activity {
            var done = activity
            done.outcome = .succeeded
            done.finishedAt = start.addingTimeInterval(offset)
            done.progress.fraction = 1
            return done
        }
        coordinator.actionFinished(finish(a1, at: 2))
        coordinator.actionFinished(finish(b1, at: 3))
        var a2 = ActionCenter.Activity(key: .init(server: serverA, ref: .local("a2")), serverName: "A", action: .update, startedAt: start.addingTimeInterval(4))
        a2.wasRunning = true
        coordinator.actionWillStart(a2)
        coordinator.actionFinished(finish(a2, at: 5))
        var b2 = ActionCenter.Activity(key: .init(server: serverB, ref: .local("b2")), serverName: "B", action: .update, startedAt: start.addingTimeInterval(6))
        b2.wasRunning = true
        coordinator.actionWillStart(b2)
        coordinator.actionFinished(finish(b2, at: 7))

        #expect(live.starts.count == 1)
        #expect(live.finishes.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(live.finishes.last?.content.title == "Updated 4 stacks")
        #expect(!coordinator.hasQueuedWork(server: serverA))
        #expect(!coordinator.hasQueuedWork(server: serverB))
    }

    @Test func finishedBatchNamesUnconfirmedStackNotTheLastOne() {
        let start = Date(timeIntervalSince1970: 6_000)
        func run(outcomes: [ActionCenter.Outcome]) -> ActionActivityContent? {
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: FakeBackgroundTaskDriver(), activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            let server = UUID()
            let refs = [StackRef.local("immich"), StackRef.local("jellyfin"), StackRef.local("paperless")]
            coordinator.planBatch(server: server, serverName: "Home", refs: refs)
            for (index, outcome) in outcomes.enumerated() {
                var activity = ActionCenter.Activity(key: .init(server: server, ref: refs[index]), serverName: "Home", action: .update, startedAt: start.addingTimeInterval(Double(index)))
                activity.wasRunning = true
                activity.progress = ComposeProgress(phase: .starting, containers: 1, fraction: 0.5)
                coordinator.actionWillStart(activity)
                activity.outcome = outcome
                activity.finishedAt = start.addingTimeInterval(Double(index) + 0.5)
                activity.progress.fraction = 1
                coordinator.actionFinished(activity)
            }
            return live.finishes.last?.content
        }

        let oneUnconfirmed = run(outcomes: [.succeeded, .unknown, .succeeded])
        #expect(oneUnconfirmed?.title == "Check jellyfin")
        #expect(oneUnconfirmed?.stack == "jellyfin")
        #expect(oneUnconfirmed?.phase == .unknown)
        #expect(oneUnconfirmed?.status == "Result unknown")

        let twoUnconfirmed = run(outcomes: [.succeeded, .unknown, .interrupted])
        #expect(twoUnconfirmed?.title == "Check 2 stacks")
        #expect(twoUnconfirmed?.phase == .unknown)
    }

    @Test func failedBatchFinishedTextReportsHowTheRestWent() {
        let live = FakeLiveActivityDriver()
        let taskDriver = FakeBackgroundTaskDriver()
        let coordinator = BackgroundRunCoordinator(taskDriver: taskDriver, activityDriver: live)
        coordinator.configuration.activityUpdateInterval = .zero
        coordinator.configuration.heartbeatInterval = .seconds(60)
        let server = UUID()
        let start = Date(timeIntervalSince1970: 7_000)
        let refs = [StackRef.local("a"), StackRef.local("b"), StackRef.local("c")]
        coordinator.planBatch(server: server, serverName: "Home", refs: refs)
        for (index, outcome) in [ActionCenter.Outcome.succeeded, .succeeded, .failed("daemon error")].enumerated() {
            var activity = ActionCenter.Activity(key: .init(server: server, ref: refs[index]), serverName: "Home", action: .update, startedAt: start.addingTimeInterval(Double(index)))
            activity.wasRunning = true
            coordinator.actionWillStart(activity)
            activity.outcome = outcome
            activity.finishedAt = start.addingTimeInterval(Double(index) + 0.5)
            activity.progress.fraction = 1
            coordinator.actionFinished(activity)
        }
        let final = live.finishes.last?.content
        #expect(final?.title == "Couldn't update c")
        #expect(final?.status == "2 done, 1 failed")
        #expect(final?.queueDone == 2)
        #expect(final?.queueFailed == 1)
        #expect(taskDriver.completions.first?.success == false)
    }

    @Test(.timeLimit(.minutes(1))) func updateAllWithIgnoredAndAlreadyUpdatingUsesOneRunForRemainingStack() async {
        let server = MockDockge.demo(actionDuration: .milliseconds(40))
        let session = makeSession(server: server, config: DeckhandRuntime.mockServer)
        let taskDriver = FakeBackgroundTaskDriver()
        let activityDriver = FakeLiveActivityDriver()

        let demoServer = DeckhandRuntime.mockServer.id
        var baselines = DeckhandRuntime.demoBaselines(server: demoServer)
        let paperlessImage = ImageReference("ghcr.io/paperless-ngx/paperless-ngx:latest")!
        baselines[UpdateChecker.baselineKey(server: demoServer, ref: .local("paperless"), image: paperlessImage)] = MockImageRegistry.digest("old paperless-ngx")
        let checker = UpdateChecker(source: MockImageRegistry.demo(), baselines: InMemoryUpdateBaselineStore(baselines))

        let preferencesName = "BackgroundRunTests-\(UUID().uuidString)"
        let preferences = StackPreferences(defaults: UserDefaults(suiteName: preferencesName)!, key: "test")
        let model = AppModel(
            mode: .mock,
            preferences: preferences,
            backgroundTaskDriver: taskDriver,
            liveActivityDriver: activityDriver,
            mockDemoSession: session,
            demoUpdates: checker
        )
        await waitUntil { session.isConnected && session.hasReceivedStackList }
        await model.updates(for: session.id).check(session)
        #expect(Set(model.stacksWithUpdates(in: session).map(\.name)) == ["immich", "jellyfin", "paperless"])

        // One ignored, one already updating: Update All queues only the remaining stack.
        model.preferences.setIgnoresUpdates(true, for: .local("paperless"), server: session.id)
        #expect(Set(model.stacksToUpdate(in: session).map(\.name)) == ["immich", "jellyfin"])

        let immich = Task { await model.actions.perform(.update, on: .local("immich"), in: session) }
        await waitUntil { model.actions.runningAction(for: .local("immich"), server: session.id) != nil }
        #expect(model.stacksToUpdate(in: session).map(\.name) == ["jellyfin"])

        await model.updateAll(in: session)
        let immichOutcome = await immich.value
        await waitUntil { model.actions.running.isEmpty && !session.isBusy }

        #expect(immichOutcome == .succeeded)
        #expect(model.actions.running.isEmpty)
        #expect(!session.isBusy)
        #expect(taskDriver.begins.count == 1)
        #expect(taskDriver.completions.count == 1)
        #expect(taskDriver.completions.first?.success == true)
        #expect(activityDriver.starts.count == 1)
        #expect(activityDriver.finishes.count == 1)

        let updated = model.actions.activities
            .filter { $0.key.server == session.id && $0.action == .update }
            .map(\.key.ref.name)
        #expect(Set(updated) == ["immich", "jellyfin"])
        let joined = (activityDriver.starts + activityDriver.updates)
            .map(\.content)
            .last { $0.queueTotal > 1 }
        #expect(joined?.queueTotal == 2)
        #expect(Set(joined?.queue.map(\.name) ?? []) == ["immich", "jellyfin"])
        #expect(joined?.queue.map(\.name).contains("paperless") == false)
    }

    @Test func sampleContentMatchesProductionPath() throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        // Running single action.
        do {
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: FakeBackgroundTaskDriver(), activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            var activity = ActionCenter.Activity(key: .init(server: UUID(), ref: .local("immich")), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-42))
            activity.wasRunning = true
            activity.progress = ComposeProgress(phase: .downloading, completed: 2, total: 4, containers: 4, downloadFraction: 0.42, fraction: 0.58)
            coordinator.actionWillStart(activity)
            let production = try #require(live.last?.content)
            let sample = ActivitySampleContent.running(now: now)
            expectSameContent(production, sample)
        }

        // Batch: 2 of 7 done, home-assistant-production running at 0.42.
        do {
            let task = FakeBackgroundTaskDriver()
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: task, activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            let server = UUID()
            let refs = ["plex", "uptime-kuma", "home-assistant-production", "jellyfin", "paperless", "homepage", "extra"].map { StackRef.local($0) }
            coordinator.planBatch(server: server, serverName: "Home Server", refs: refs)
            var first = ActionCenter.Activity(key: .init(server: server, ref: refs[0]), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-96))
            first.wasRunning = true
            coordinator.actionWillStart(first)
            first.outcome = .succeeded; first.finishedAt = now.addingTimeInterval(-80); first.progress.fraction = 1
            coordinator.actionFinished(first)
            var second = ActionCenter.Activity(key: .init(server: server, ref: refs[1]), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-70))
            second.wasRunning = true
            coordinator.actionWillStart(second)
            second.outcome = .succeeded; second.finishedAt = now.addingTimeInterval(-50); second.progress.fraction = 1
            coordinator.actionFinished(second)
            var third = ActionCenter.Activity(key: .init(server: server, ref: refs[2]), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-40))
            third.wasRunning = true
            third.progress = ComposeProgress(phase: .downloading, completed: 2, total: 4, containers: 4, downloadFraction: 0.42, fraction: 0.42)
            coordinator.actionWillStart(third)
            let production = try #require(live.updates.last?.content)
            let sample = ActivitySampleContent.batch(now: now)
            expectSameContent(production, sample)
        }

        // Reconnecting.
        do {
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: FakeBackgroundTaskDriver(), activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            var activity = ActionCenter.Activity(key: .init(server: UUID(), ref: .local("immich")), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-35))
            activity.wasRunning = true
            activity.progress = ComposeProgress(phase: .downloading, completed: 2, total: 4, containers: 4, downloadFraction: 0.42, fraction: 0.52)
            activity.isReconnecting = true
            coordinator.actionWillStart(activity)
            let production = try #require(live.last?.content)
            let sample = ActivitySampleContent.reconnecting(now: now)
            expectSameContent(production, sample)
        }

        // Succeeded (finished).
        do {
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: FakeBackgroundTaskDriver(), activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            var activity = ActionCenter.Activity(key: .init(server: UUID(), ref: .local("immich")), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-75))
            activity.wasRunning = true
            coordinator.actionWillStart(activity)
            activity.progress = ComposeProgress(phase: .downloading, completed: 4, total: 4, containers: 4, downloadFraction: 0.85, fraction: 0.99)
            coordinator.actionProgress(activity)
            activity.progress.fraction = 1
            activity.outcome = .succeeded
            activity.finishedAt = now
            coordinator.actionFinished(activity)
            let production = try #require(live.last?.content)
            let sample = ActivitySampleContent.succeeded(now: now)
            expectSameContent(production, sample)
        }

        // Failed.
        do {
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: FakeBackgroundTaskDriver(), activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            var activity = ActionCenter.Activity(key: .init(server: UUID(), ref: .local("immich")), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-24))
            activity.wasRunning = true
            coordinator.actionWillStart(activity)
            activity.progress = ComposeProgress(phase: .downloading, completed: 1, total: 4, containers: 0, downloadFraction: 0.34, fraction: 0.34)
            coordinator.actionProgress(activity)
            activity.outcome = .failed("Error response from daemon: manifest unknown")
            activity.finishedAt = now
            coordinator.actionFinished(activity)
            let production = try #require(live.last?.content)
            let sample = ActivitySampleContent.failed(now: now)
            expectSameContent(production, sample)
        }

        // Unknown.
        do {
            let live = FakeLiveActivityDriver()
            let coordinator = BackgroundRunCoordinator(taskDriver: FakeBackgroundTaskDriver(), activityDriver: live)
            coordinator.configuration.activityUpdateInterval = .zero
            coordinator.configuration.heartbeatInterval = .seconds(60)
            var activity = ActionCenter.Activity(key: .init(server: UUID(), ref: .local("immich")), serverName: "Home Server", action: .update, startedAt: now.addingTimeInterval(-60))
            activity.wasRunning = true
            coordinator.actionWillStart(activity)
            activity.progress = ComposeProgress(phase: .downloading, completed: 4, total: 4, containers: 4, downloadFraction: 0.8, fraction: 0.8)
            coordinator.actionProgress(activity)
            activity.outcome = .unknown
            activity.finishedAt = now
            coordinator.actionFinished(activity)
            let production = try #require(live.last?.content)
            let sample = ActivitySampleContent.unknown(now: now)
            expectSameContent(production, sample)
        }
    }

    @Test func deepLinkParserAcceptsOnlyStrictActivityURLs() {
        let id = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
        let valid = ActivityDeepLink.url(for: id)
        #expect(ActivityDeepLink.activityID(from: valid) == id)

        let invalid = [
            "https://activity/\(id.uuidString)",
            "deckhand://other/\(id.uuidString)",
            "deckhand://activity/not-a-uuid",
            "deckhand://activity/\(id.uuidString)/extra",
            "deckhand://activity/\(id.uuidString)?x=1",
            "deckhand://activity/\(id.uuidString)#fragment",
            "deckhand://activity/\(id.uuidString)/",
            "deckhand://user@activity/\(id.uuidString)",
            "deckhand://activity:443/\(id.uuidString)",
            "deckhand://activity/",
            "deckhand://activity/\(id.uuidString.uppercased())x",
        ]
        for string in invalid {
            guard let url = URL(string: string) else {
                Issue.record("could not parse \(string)")
                continue
            }
            #expect(ActivityDeepLink.activityID(from: url) == nil, "should reject \(string)")
        }
    }

    private func expectSameContent(_ production: ActionActivityContent, _ sample: ActionActivityContent) {
        #expect(production.stack == sample.stack)
        #expect(production.action == sample.action)
        #expect(production.title == sample.title)
        #expect(production.status == sample.status)
        #expect(abs(production.fraction - sample.fraction) < 0.0001)
        #expect(production.stages == sample.stages)
        #expect(production.imagesDone == sample.imagesDone)
        #expect(production.imagesTotal == sample.imagesTotal)
        #expect(production.containers == sample.containers)
        #expect(production.queue == sample.queue)
        #expect(production.queueTotal == sample.queueTotal)
        #expect(production.queueDone == sample.queueDone)
        #expect(production.queueFailed == sample.queueFailed)
        #expect(production.queueUnknown == sample.queueUnknown)
        #expect(production.queueWaiting == sample.queueWaiting)
        #expect(production.startedAt == sample.startedAt)
        #expect(production.finishedAt == sample.finishedAt)
        #expect(production.phase == sample.phase)
    }
}

private final class TestJumpClock: @unchecked Sendable {
    private let lock = NSLock()
    private var offset: TimeInterval = 0

    func now() -> Date {
        lock.withLock { Date().addingTimeInterval(offset) }
    }

    func advance(_ seconds: TimeInterval) {
        lock.withLock { offset += seconds }
    }
}

/// Fails the first `failures` sends of an updateStack event with DockgeError.notConnected,
/// simulating the socket guard before anything reaches the server.
private final class NotConnectedPlan: @unchecked Sendable {
    private let lock = NSLock()
    private var failuresRemaining: Int
    private let stackName: String?
    private var targetAttempts = 0

    init(failures: Int, stackName: String? = nil) {
        failuresRemaining = failures
        self.stackName = stackName
    }

    func shouldFail(_ text: String) -> Bool {
        lock.withLock {
            guard text.contains("updateStack"), stackName.map({ text.contains($0) }) ?? true else { return false }
            targetAttempts += 1
            if failuresRemaining > 0 {
                failuresRemaining -= 1
                return true
            }
            return false
        }
    }

    var attempts: Int { lock.withLock { targetAttempts } }
}

private actor NotConnectedTransport: DockgeTransport {
    let inner: any DockgeTransport
    let plan: NotConnectedPlan

    init(inner: any DockgeTransport, plan: NotConnectedPlan) {
        self.inner = inner
        self.plan = plan
    }

    func connect(_ request: URLRequest) async throws { try await inner.connect(request) }

    func send(_ text: String) async throws {
        if plan.shouldFail(text) { throw DockgeError.notConnected }
        try await inner.send(text)
    }

    func receive() async throws -> String { try await inner.receive() }
    func close() async { await inner.close() }
}
