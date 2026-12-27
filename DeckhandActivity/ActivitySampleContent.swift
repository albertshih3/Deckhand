import Foundation

/// Representative content for SwiftUI previews and DEBUG screenshot hooks.
public enum ActivitySampleContent {
    private static let start = Date(timeIntervalSince1970: 1_760_000_000)

    public static func running(now: Date = .now) -> ActionActivityContent {
        ActionActivityContent(
            stack: "immich", action: "update", title: "Updating immich",
            status: "Downloading layers…", fraction: 0.58,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.58),
            imagesDone: 2, imagesTotal: 4, containers: 4,
            queue: [ActivityQueueItem(name: "immich", status: .running)],
            queueTotal: 1, queueDone: 0, queueFailed: 0, queueUnknown: 0, queueWaiting: 0,
            startedAt: now.addingTimeInterval(-42), phase: .running
        )
    }

    public static func batch(now: Date = .now, accent: AccentChoice = .teal) -> ActionActivityContent {
        // Two of seven stacks are done and home-assistant-production is pulling; overall
        // progress is (2 + 0.42) / 7 = 0.3457, the same as the production batch path.
        let overall = (2 + 0.42) / 7
        return ActionActivityContent(
            stack: "home-assistant-production", action: "update", title: "Updating home-assistant-production",
            status: "Downloading layers…", fraction: overall,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.42),
            imagesDone: 2, imagesTotal: 4, containers: 4,
            queue: [
                ActivityQueueItem(name: "plex", status: .done),
                ActivityQueueItem(name: "uptime-kuma", status: .done),
                ActivityQueueItem(name: "home-assistant-production", status: .running),
                ActivityQueueItem(name: "jellyfin", status: .waiting),
                ActivityQueueItem(name: "paperless", status: .waiting),
            ],
            queueTotal: 7, queueDone: 2, queueFailed: 0, queueUnknown: 0, queueWaiting: 4,
            startedAt: now.addingTimeInterval(-96), phase: .running
        )
    }

    public static func reconnecting(now: Date = .now) -> ActionActivityContent {
        ActionActivityContent(
            stack: "immich", action: "update", title: "Updating immich",
            status: "Reconnecting…", fraction: 0.52,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.52),
            imagesDone: 2, imagesTotal: 4, containers: 4,
            queue: [ActivityQueueItem(name: "immich", status: .running)],
            queueTotal: 1, queueDone: 0, queueFailed: 0, queueUnknown: 0, queueWaiting: 0,
            startedAt: now.addingTimeInterval(-35), phase: .reconnecting
        )
    }

    public static func succeeded(now: Date = .now) -> ActionActivityContent {
        ActionActivityContent(
            stack: "immich", action: "update", title: "Updated immich",
            status: "Done", fraction: 1,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 1),
            imagesDone: 4, imagesTotal: 4, containers: 4,
            queue: [ActivityQueueItem(name: "immich", status: .done)],
            queueTotal: 1, queueDone: 1, queueFailed: 0, queueUnknown: 0, queueWaiting: 0,
            startedAt: now.addingTimeInterval(-75), finishedAt: now, phase: .succeeded
        )
    }

    public static func failed(now: Date = .now) -> ActionActivityContent {
        ActionActivityContent(
            stack: "immich", action: "update", title: "Couldn't update immich",
            status: "Error response from daemon: manifest unknown", fraction: 0.34,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.34),
            imagesDone: 1, imagesTotal: 4, containers: 0,
            queue: [ActivityQueueItem(name: "immich", status: .failed)],
            queueTotal: 1, queueDone: 0, queueFailed: 1, queueUnknown: 0, queueWaiting: 0,
            startedAt: now.addingTimeInterval(-24), finishedAt: now,
            phase: .failed("Error response from daemon: manifest unknown")
        )
    }

    public static func unknown(now: Date = .now) -> ActionActivityContent {
        ActionActivityContent(
            stack: "immich", action: "update", title: "Check immich",
            status: "Result unknown", fraction: 0.8,
            stages: ActivityStageMath.stages(action: "update", wasRunning: true, fraction: 0.8),
            imagesDone: 4, imagesTotal: 4, containers: 4,
            queue: [ActivityQueueItem(name: "immich", status: .unknown)],
            queueTotal: 1, queueDone: 0, queueFailed: 0, queueUnknown: 1, queueWaiting: 0,
            startedAt: now.addingTimeInterval(-60), finishedAt: now, phase: .unknown
        )
    }
}

#if os(iOS)
extension ActionActivityAttributes {
    public static func sample(accent: AccentChoice = .teal) -> ActionActivityAttributes {
        ActionActivityAttributes(runID: UUID(uuidString: "11111111-2222-4333-8444-555555555555")!,
                                 serverName: "Home Server", accent: accent.rawValue)
    }
}
#endif
