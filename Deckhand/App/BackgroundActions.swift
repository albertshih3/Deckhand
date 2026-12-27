import Foundation
import OSLog
import UserNotifications
#if os(iOS)
import ActivityKit
import BackgroundTasks
import UIKit
#endif

/// Keeps a run alive while actions finish after the user leaves Deckhand, using one
/// `BGContinuedProcessingTask` per run. No-op on macOS.
///
/// iOS always shows its own system card for a `BGContinuedProcessingTask` and the SDK has no
/// API to hide it, so the title and subtitle here are kept short and correct. The rich Live
/// Activity is separate (`LiveActivityController`).
@MainActor
final class BackgroundActionKeeper: BackgroundTaskDriving {
    static let identifierPrefix = "net.hackfoundry.Deckhand.action"
    static let totalUnitCount: Int64 = 10_000
    private let log = Logger(subsystem: "net.hackfoundry.Deckhand", category: "background")

    /// Called when the system ends a task early (user cancelled, or resource pressure).
    var onExpired: ((UUID) -> Void)?

    #if os(iOS)
    private struct State {
        var title: String
        var subtitle: String
        var fraction: Double = 0
        var shownSubtitle: String?
        var task: BGContinuedProcessingTask?
        var fallback: UIBackgroundTaskIdentifier?
        var completed = false
        var expired = false
    }

    private var runs: [UUID: State] = [:]
    private var registered: Set<String> = []

    func begin(runID: UUID, title: String, subtitle: String) {
        runs[runID] = State(title: title, subtitle: subtitle)
        // Hold a short assertion from the start until the continued-processing task attaches.
        startFallback(runID: runID, name: title)

        let identifier = "\(Self.identifierPrefix).\(runID.uuidString)"
        if !registered.contains(identifier) {
            // Continued-processing handlers may be registered any time, per identifier.
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
                MainActor.assumeIsolated {
                    guard let task = task as? BGContinuedProcessingTask else { return }
                    self?.attach(task, to: runID)
                }
            }
            guard ok else {
                log.error("Couldn't register \(identifier, privacy: .public): not in BGTaskSchedulerPermittedIdentifiers?")
                return
            }
            registered.insert(identifier)
        }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        request.strategy = .fail
        submit(runID: runID, request: request)
    }

    func update(runID: UUID, fraction: Double, title: String, subtitle: String) {
        guard var state = runs[runID], !state.completed else { return }
        state.fraction = max(state.fraction, min(0.99, max(0, fraction)))
        state.title = title
        state.subtitle = subtitle
        runs[runID] = state
        if let task = state.task {
            apply(to: task, state: &state)
            runs[runID] = state
        }
    }

    func complete(runID: UUID, success: Bool) {
        guard var state = runs[runID] else { return }
        if let task = state.task {
            if !state.completed {
                task.progress.completedUnitCount = task.progress.totalUnitCount
                task.setTaskCompleted(success: success)
            }
            state.task = nil
        } else if !state.completed, !state.expired {
            // Completed before the request attached: don't let a late launch show a stale card.
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: "\(Self.identifierPrefix).\(runID.uuidString)")
        }
        state.completed = true
        runs[runID] = state
        endFallback(runID)
        runs[runID] = nil
        log.info("Continued-processing run ended for \(runID.uuidString, privacy: .public) success=\(success, privacy: .public)")
    }

    func completeExpired(runID: UUID, title: String, subtitle: String) {
        guard var state = runs[runID] else { return }
        if let task = state.task, !state.completed {
            task.updateTitle(title, subtitle: subtitle)
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
            state.task = nil
        }
        state.completed = true
        state.expired = true
        runs[runID] = state
        // Hold an assertion again after expiration so the app can wrap up or the server can finish.
        startFallback(runID: runID, name: title)
    }

    private func submit(runID: UUID, request: BGContinuedProcessingTaskRequest) {
        Task { @MainActor [weak self] in
            do {
                try await Self.submit(request)
                self?.log.info("Submitted continued-processing task \(request.identifier, privacy: .public)")
            } catch {
                if let self, Self.isImmediateRunIneligible(error), request.strategy == .fail {
                    // System is busy but will queue it: retry with .queue.
                    request.strategy = .queue
                    do {
                        try await Self.submit(request)
                        self.log.info("Queued continued-processing task \(request.identifier, privacy: .public)")
                    } catch {
                        self.log.error("Continued-processing submit failed: \(error.localizedDescription, privacy: .public)")
                    }
                } else {
                    self?.log.error("Continued-processing submit failed: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    private static func submit(_ request: BGContinuedProcessingTaskRequest) async throws {
        if #available(iOS 27.0, *) {
            try await BGTaskScheduler.shared.submitTaskRequest(request)
        } else {
            try submitLegacy(request)
        }
    }

    @available(iOS, introduced: 26.0, deprecated: 27.0, message: "Fallback for iOS 26")
    private static func submitLegacy(_ request: BGContinuedProcessingTaskRequest) throws {
        try BGTaskScheduler.shared.submit(request)
    }

    private static func isImmediateRunIneligible(_ error: any Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == BGTaskScheduler.errorDomain
            && nsError.code == BGTaskScheduler.Error.immediateRunIneligible.rawValue
    }

    private func startFallback(runID: UUID, name: String) {
        endFallback(runID)
        let identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.endFallback(runID) }
        }
        if identifier != .invalid, var state = runs[runID] {
            state.fallback = identifier
            runs[runID] = state
        }
    }

    private func endFallback(_ runID: UUID) {
        guard var state = runs[runID], let identifier = state.fallback else { return }
        state.fallback = nil
        runs[runID] = state
        UIApplication.shared.endBackgroundTask(identifier)
    }

    /// Pushes the latest progress and title/subtitle to the system card.
    private func apply(to task: BGContinuedProcessingTask, state: inout State) {
        let fraction = min(0.99, max(0.01, state.fraction))
        let completed = Int64(fraction * Double(Self.totalUnitCount))
        task.progress.completedUnitCount = max(task.progress.completedUnitCount, completed)
        if state.shownSubtitle != state.subtitle {
            state.shownSubtitle = state.subtitle
            task.updateTitle(state.title, subtitle: state.subtitle)
        }
    }

    private func attach(_ task: BGContinuedProcessingTask, to runID: UUID) {
        guard var state = runs[runID], !state.completed else {
            task.setTaskCompleted(success: true)
            return
        }
        task.progress.totalUnitCount = Self.totalUnitCount
        state.task = task
        runs[runID] = state
        apply(to: task, state: &state)
        runs[runID] = state
        // The continued-processing task attached: release the initial short assertion.
        endFallback(runID)
        log.info("Continued-processing task started for \(runID.uuidString, privacy: .public)")
        task.expirationHandler = { [weak self] in
            MainActor.assumeIsolated { self?.expire(runID) }
        }
    }

    private func expire(_ runID: UUID) {
        guard let state = runs[runID], !state.expired else { return }
        onExpired?(runID)
    }
    #else
    func begin(runID: UUID, title: String, subtitle: String) {}
    func update(runID: UUID, fraction: Double, title: String, subtitle: String) {}
    func complete(runID: UUID, success: Bool) {}
    func completeExpired(runID: UUID, title: String, subtitle: String) {}
    #endif
}

/// The rich Live Activity for the current run. No-op on macOS; silently disabled when the
/// user turned Live Activities off.
@MainActor
final class LiveActivityController: LiveActivityDriving {
    private let log = Logger(subsystem: "net.hackfoundry.Deckhand", category: "live-activity")

    #if os(iOS)
    private var activity: Activity<ActionActivityAttributes>?
    private var runID: UUID?
    private var updateTask: Task<Void, Never>?
    /// Activities already ended with a 10-minute dismissal; a new run ends them immediately
    /// so several finished cards don't pile up on the Lock Screen.
    private var retiredActivities: [Activity<ActionActivityAttributes>] = []

    /// Every update carries a stale date ~90 s ahead, so a frozen activity turns into
    /// "Still running on <server>" instead of a stuck bar if the app stops updating.
    private func activityContent(_ state: ActionActivityContent) -> ActivityContent<ActionActivityContent> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(90))
    }

    func start(runID: UUID, serverName: String, accent: String, content: ActionActivityContent) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            log.info("Live Activities are disabled; skipping the Live Activity")
            return
        }
        // A new run starts: dismiss any previous finished activity immediately, after its
        // queued final update/finish so it can't overwrite the immediate dismissal.
        let oldActive = activity
        let oldRetired = retiredActivities
        retiredActivities = []
        activity = nil
        self.runID = nil
        let previous = updateTask
        let cleanup = Task { @MainActor in
            await previous?.value
            for old in ([oldActive].compactMap { $0 } + oldRetired) {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }
        updateTask = cleanup
        do {
            let attributes = ActionActivityAttributes(runID: runID, serverName: serverName, accent: accent)
            let requested = try Activity.request(attributes: attributes, content: activityContent(content), pushType: nil)
            self.activity = requested
            self.runID = runID
            log.info("Started Live Activity for \(runID.uuidString, privacy: .public)")
        } catch {
            // Live Activities disabled, or the system limit reached: everything else still works.
            log.error("Live Activity request failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    func update(runID: UUID, content: ActionActivityContent) {
        guard let activity, self.runID == runID else { return }
        let next = activityContent(content)
        let previous = updateTask
        updateTask = Task { @MainActor in
            await previous?.value
            await activity.update(next)
        }
    }

    func finish(runID: UUID, content: ActionActivityContent) {
        guard let activity, self.runID == runID else { return }
        let final = activityContent(content)
        let previous = updateTask
        self.activity = nil
        self.runID = nil
        retiredActivities.append(activity)
        updateTask = Task { @MainActor in
            await previous?.value
            await activity.end(final, dismissalPolicy: .after(Date().addingTimeInterval(600)))
        }
    }

    func endLeftoverActivities() {
        retiredActivities = []
        for activity in Activity<ActionActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }
    #else
    func start(runID: UUID, serverName: String, accent: String, content: ActionActivityContent) {}
    func update(runID: UUID, content: ActionActivityContent) {}
    func finish(runID: UUID, content: ActionActivityContent) {}
    func endLeftoverActivities() {}
    #endif
}

/// No-op drivers used by SwiftUI previews (and tests can inject their own fakes).
@MainActor
final class NoopBackgroundTaskDriver: BackgroundTaskDriving {
    var onExpired: ((UUID) -> Void)?
    func begin(runID: UUID, title: String, subtitle: String) {}
    func update(runID: UUID, fraction: Double, title: String, subtitle: String) {}
    func complete(runID: UUID, success: Bool) {}
    func completeExpired(runID: UUID, title: String, subtitle: String) {}
}

@MainActor
final class NoopLiveActivityDriver: LiveActivityDriving {
    func start(runID: UUID, serverName: String, accent: String, content: ActionActivityContent) {}
    func update(runID: UUID, content: ActionActivityContent) {}
    func finish(runID: UUID, content: ActionActivityContent) {}
    func endLeftoverActivities() {}
}

/// Local notifications for finished actions, and routing taps back to the activity.
@MainActor
final class ActionNotifier: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let activityKey = "activity"

    /// Called with the activity id when the user taps a notification.
    var onOpenActivity: ((UUID) -> Void)?
    private var center: UNUserNotificationCenter { .current() }

    func activate() {
        center.delegate = self
    }

    /// Asks once, the first time the user runs an action.
    func requestAuthorizationIfNeeded() async {
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    func notify(title: String, body: String, activity id: UUID, server: UUID, failed: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = failed ? .defaultCritical : .default
        content.threadIdentifier = server.uuidString
        content.userInfo = [Self.activityKey: id.uuidString]
        center.add(UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // In the foreground the app already shows the result.
        [.list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let raw = response.notification.request.content.userInfo[Self.activityKey] as? String,
              let id = UUID(uuidString: raw) else { return }
        await MainActor.run { onOpenActivity?(id) }
    }
}
