import Foundation
import DeckhandKit

extension ComposeProgress {
    /// A short, friendly description of the current step, for the In Progress rows and
    /// the system's background-task progress (never raw compose output).
    func status(for action: StackAction) -> String {
        switch phase {
        case .waiting:
            action.progressTitle
        case .pulling:
            if total > 1 && completed < total {
                String(localized: "Pulling \(completed + 1) of \(total) images…")
            } else if total > 1 {
                String(localized: "Pulled \(total) images")
            } else {
                String(localized: "Pulling image…")
            }
        case .downloading:
            String(localized: "Downloading layers… \((downloadFraction ?? 0).formatted(.percent.precision(.fractionLength(0))))")
        case .extracting:
            String(localized: "Extracting…")
        case .creating:
            String(localized: "Creating containers…")
        case .recreating:
            String(localized: "Recreating containers…")
        case .starting:
            containers > 0 ? Self.inflected("Starting ^[\(containers) container](inflect: true)…") : String(localized: "Starting…")
        case .stopping:
            containers > 0 ? Self.inflected("Stopping ^[\(containers) container](inflect: true)…") : String(localized: "Stopping…")
        case .restarting:
            String(localized: "Restarting containers…")
        case .removing:
            String(localized: "Removing containers…")
        }
    }

    private static func inflected(_ resource: LocalizedStringResource) -> String {
        String(AttributedString(localized: resource).characters)
    }
}
