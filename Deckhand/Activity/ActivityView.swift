import SwiftUI
import DeckhandKit

struct ActivityView: View {
    @Environment(ActionCenter.self) private var actions
    @Environment(AppModel.self) private var model
    @State private var path: [ActionCenter.Activity.ID] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ActivitySections()
            }
            .modifier(ActivityListChrome())
            .navigationDestination(for: ActionCenter.Activity.ID.self) { ActivityDetailView(activityID: $0) }
            .onAppear(perform: openRequestedActivity)
            .onChange(of: model.openActivityRequest) { openRequestedActivity() }
        }
    }
}

/// In Progress and Recent, as navigation links to each activity's ID.
struct ActivitySections: View {
    @Environment(ActionCenter.self) private var actions

    var body: some View {
        let active = actions.activities.filter(\.isActive)
        if !active.isEmpty {
            Section("In Progress") {
                ForEach(active) { activity in
                    NavigationLink(value: activity.id) { ActivityRow(activity: activity) }
                }
            }
        }
        if !actions.finished.isEmpty {
            Section("Recent") {
                ForEach(actions.finished) { activity in
                    NavigationLink(value: activity.id) { ActivityRow(activity: activity) }
                }
            }
        }
    }
}

/// Title, empty state and the Clear button of the activity list.
struct ActivityListChrome: ViewModifier {
    @Environment(ActionCenter.self) private var actions

    func body(content: Content) -> some View {
        content
            .groupedListStyle()
            .overlay {
                if actions.activities.isEmpty {
                    ContentUnavailableView("No Activity", systemImage: "clock",
                                           description: Text("Updates, restarts and other actions you run appear here."))
                }
            }
            .navigationTitle("Activity")
            .toolbar {
                if !actions.finished.isEmpty {
                    ToolbarItem(placement: .trailingAction) {
                        Button("Clear") { withAnimation { actions.clearFinished() } }
                    }
                }
            }
    }
}

extension ActivityView {
    /// Opens the activity a tapped notification points at.
    fileprivate func openRequestedActivity() {
        guard let id = model.openActivityRequest else { return }
        model.openActivityRequest = nil
        if actions.activity(id: id) != nil { path = [id] }
    }
}

struct ActivityRow: View {
    let activity: ActionCenter.Activity

    var body: some View {
        HStack(alignment: activity.isActive ? .top : .center, spacing: 12) {
            icon.frame(width: 24)
            VStack(alignment: .leading, spacing: activity.isActive ? 10 : 2) {
                Text(activity.displayTitle)
                    .font(.body)
                if activity.isActive {
                    ActionProgressBar(status: activity.status, fraction: activity.progress.fraction)
                } else if activity.outcome == .interrupted {
                    Text(String(localized: "Checking result…"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(finishedSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// "Home Server · 2 min ago · 2s", adding how long the action took.
    private var finishedSubtitle: String {
        let started = activity.startedAt.formatted(.relative(presentation: .named))
        guard let finishedAt = activity.finishedAt else {
            return "\(activity.serverName) · \(started)"
        }
        let seconds = max(0, finishedAt.timeIntervalSince(activity.startedAt))
        let duration = Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
        return String(localized: "\(activity.serverName) · \(started) · \(duration)")
    }

    @ViewBuilder
    private var icon: some View {
        switch activity.outcome {
        case nil:
            if activity.isReconnecting {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
                    .accessibilityLabel("Reconnecting")
            } else {
                ProgressView()
            }
        case .succeeded:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityLabel("Succeeded")
        case .failed:
            Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                .accessibilityLabel("Failed")
        case .interrupted:
            Image(systemName: "arrow.triangle.2.circlepath.circle.fill").foregroundStyle(.orange)
                .accessibilityLabel(activity.isReconnecting ? "Reconnecting" : "Still running on the server")
        case .unknown:
            Image(systemName: "questionmark.circle.fill").foregroundStyle(.secondary)
                .accessibilityLabel("Result unknown")
        }
    }
}

/// The compose output of one action, following along while it runs.
struct ActivityDetailView: View {
    let activityID: ActionCenter.Activity.ID
    @Environment(ActionCenter.self) private var actions

    var body: some View {
        if let activity = actions.activity(id: activityID) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    outcomeBanner(activity)
                    Text(activity.output.isEmpty ? String(localized: "Waiting for output…") : activity.output)
                        .font(.footnote.monospaced())
                        .foregroundStyle(activity.output.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .defaultScrollAnchor(.bottom)
            .navigationTitle(activity.key.ref.name)
            .navigationSubtitle(activity.action.title)
            .inlineNavigationTitle()
            .toolbar {
                if !activity.output.isEmpty {
                    ToolbarItem(placement: .trailingAction) {
                        ShareLink(item: activity.output)
                    }
                }
            }
        } else {
            ContentUnavailableView("Activity Cleared", systemImage: "clock")
        }
    }

    @ViewBuilder
    private func outcomeBanner(_ activity: ActionCenter.Activity) -> some View {
        switch activity.outcome {
        case nil:
            ActivityProgressRow(action: activity.action, status: activity.status, fraction: activity.progress.fraction)
        case .succeeded:
            Label(activity.title, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
        case .interrupted:
            Label("The connection dropped before Dockge replied. The action keeps running on your server; Deckhand will check the result when it reconnects.", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                .foregroundStyle(.orange)
        case .unknown:
            Label("Deckhand couldn't confirm how this action ended. Check the stack's status.", systemImage: "questionmark.circle.fill")
                .foregroundStyle(.secondary)
        }
    }
}
