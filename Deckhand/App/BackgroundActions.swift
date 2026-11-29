import Foundation
import OSLog
import UserNotifications
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

/// Keeps the app running while an action finishes after the user leaves Deckhand,
/// using `BGContinuedProcessingTask` (the system shows its progress). No-op elsewhere.
@MainActor
final class BackgroundActionKeeper {
    static let identifierPrefix = "net.hackfoundry.Deckhand.action"
    private let log = Logger(subsystem: "net.hackfoundry.Deckhand", category: "background")

    #if os(iOS)
    private var tasks: [UUID: BGContinuedProcessingTask] = [:]
    private var progress: [UUID: Double] = [:]
    private var subtitles: [UUID: String] = [:]
    private var shownSubtitles: [UUID: String] = [:]
    private var registered: Set<String> = []
    /// Fallback when a continued-processing task can't be submitted: ~30 s of background time.
    private var fallbacks: [UUID: UIBackgroundTaskIdentifier] = [:]
    #endif

    /// Called when the system ends a task early (user cancelled, or resource pressure).
    var onExpired: ((UUID) -> Void)?

    func begin(activity id: UUID, title: String, subtitle: String) {
        #if os(iOS)
        let identifier = "\(Self.identifierPrefix).\(id.uuidString)"
        if !registered.contains(identifier) {
            // Continued-processing handlers may be registered any time, per identifier.
            let ok = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
                MainActor.assumeIsolated {
                    guard let task = task as? BGContinuedProcessingTask else { return }
                    self?.attach(task, to: id)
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
        do {
            try BGTaskScheduler.shared.submit(request)
            log.info("Submitted continued-processing task \(identifier, privacy: .public)")
        } catch {
            // Not permitted (e.g. Background App Refresh off) or ineligible: the action still runs while the app is open.
            log.error("Continued-processing submit failed: \(error.localizedDescription, privacy: .public)")
            fallbacks[id] = UIApplication.shared.beginBackgroundTask(withName: title) { [weak self] in
                MainActor.assumeIsolated { self?.endFallback(id) }
            }
        }
        #endif
    }

    /// `fraction` in 0...1; `status` replaces the subtitle (a short status such as "Pulling 2 of 4 images…").
    func update(activity id: UUID, fraction: Double, status: String) {
        #if os(iOS)
        progress[id] = fraction
        subtitles[id] = status
        guard let task = tasks[id] else { return }
        apply(to: task, id: id)
        #endif
    }

    func finish(activity id: UUID, success: Bool) {
        #if os(iOS)
        progress[id] = nil
        subtitles[id] = nil
        shownSubtitles[id] = nil
        endFallback(id)
        guard let task = tasks.removeValue(forKey: id) else { return }
        task.progress.completedUnitCount = task.progress.totalUnitCount
        task.setTaskCompleted(success: success)
        #endif
    }

    #if os(iOS)
    private func endFallback(_ id: UUID) {
        guard let identifier = fallbacks.removeValue(forKey: id) else { return }
        UIApplication.shared.endBackgroundTask(identifier)
    }

    /// Pushes the latest progress and status to the system UI; the subtitle only when it changed.
    private func apply(to task: BGContinuedProcessingTask, id: UUID) {
        // Never report 100% before the action has actually finished.
        let fraction = min(0.99, max(0.01, progress[id] ?? 0.01))
        task.progress.completedUnitCount = Int64(fraction * 1_000)
        if let subtitle = subtitles[id], !subtitle.isEmpty, shownSubtitles[id] != subtitle {
            shownSubtitles[id] = subtitle
            task.updateTitle(task.title, subtitle: subtitle)
        }
    }

    private func attach(_ task: BGContinuedProcessingTask, to id: UUID) {
        task.progress.totalUnitCount = 1_000
        apply(to: task, id: id)
        log.info("Continued-processing task started for \(id.uuidString, privacy: .public)")
        task.expirationHandler = { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks[id] = nil
                self?.onExpired?(id)
            }
        }
        tasks[id] = task
    }
    #endif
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
