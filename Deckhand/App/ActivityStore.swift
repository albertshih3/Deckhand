import Foundation
import OSLog

/// Saves the Activity history as JSON in Application Support, so interrupted actions can be
/// checked (and the log read) after Deckhand is relaunched.
final class ActivityStore: Sendable {
    private let url: URL
    private let limit: Int
    /// Output kept per action, from the end.
    private let outputLimit = 32_000
    private let log = Logger(subsystem: "net.hackfoundry.Deckhand", category: "activity")

    init(fileName: String = "activity.json", limit: Int = 50) {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        url = base.appending(path: fileName)
        self.limit = limit
    }

    @MainActor
    func load() -> [ActionCenter.Activity] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        do {
            return try JSONDecoder().decode([ActionCenter.Activity].self, from: data)
        } catch {
            log.error("Couldn't read activity history: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    @MainActor
    func save(_ activities: [ActionCenter.Activity]) {
        let trimmed = activities.prefix(limit).map { activity in
            var activity = activity
            if activity.output.count > outputLimit { activity.output = String(activity.output.suffix(outputLimit)) }
            return activity
        }
        do {
            try JSONEncoder().encode(Array(trimmed)).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Compose output can include anything a container printed: keep it out of backups.
            var target = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? target.setResourceValues(values)
        } catch {
            log.error("Couldn't save activity history: \(error.localizedDescription, privacy: .public)")
        }
    }
}
