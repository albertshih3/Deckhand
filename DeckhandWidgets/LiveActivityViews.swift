import SwiftUI
import WidgetKit

extension ActionActivityContent.Phase {
    var isSucceeded: Bool { if case .succeeded = self { true } else { false } }
    var isFailed: Bool { if case .failed = self { true } else { false } }
    var isFinished: Bool {
        switch self {
        case .running, .reconnecting: false
        case .succeeded, .failed, .unknown: true
        }
    }
    var failureMessage: String? { if case .failed(let message) = self { message } else { nil } }
}

/// The accent gradient background, legible in light, dark, tinted and Always-On modes.
struct ActivityBackground: View {
    let accent: Color
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isLuminanceReduced) private var luminanceReduced
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        ZStack {
            if luminanceReduced {
                Color.black
            } else {
                Color(.systemBackground)
            }
            if renderingMode != .accented {
                LinearGradient(
                    colors: [
                        accent.opacity(luminanceReduced ? 0.10 : (colorScheme == .dark ? 0.30 : 0.16)),
                        accent.opacity(luminanceReduced ? 0.02 : 0.04),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }
}

/// Ring with the action's SF Symbol inside; turns into a green checkmark or red cross when done.
struct ActivityRing: View {
    let fraction: Double
    let action: ActivityAction
    let accent: Color
    let phase: ActionActivityContent.Phase
    let size: CGFloat
    let lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(ringColor.opacity(0.20), lineWidth: lineWidth)
            if phase.isSucceeded {
                Circle().fill(Color.green.opacity(0.16))
                Image(systemName: "checkmark")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.green)
            } else if phase.isFailed {
                Circle().fill(Color.red.opacity(0.16))
                Image(systemName: "xmark")
                    .font(.system(size: size * 0.40, weight: .bold))
                    .foregroundStyle(.red)
            } else {
                Circle()
                    .trim(from: 0, to: max(0.04, min(1, fraction)))
                    .stroke(
                        AngularGradient(colors: [ringColor.opacity(0.55), ringColor], center: .center,
                                        startAngle: .degrees(-90), endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                Image(systemName: phase == .reconnecting ? "arrow.triangle.2.circlepath" : action.symbolName)
                    .font(.system(size: size * 0.36, weight: .semibold))
                    .foregroundStyle(phase == .reconnecting ? Color.orange : ringColor)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(ringAccessibilityLabel))
    }

    private var ringColor: Color {
        switch phase {
        case .succeeded: .green
        case .failed: .red
        case .reconnecting: .orange
        case .running, .unknown: accent
        }
    }

    private var ringAccessibilityLabel: String {
        let percent = Int((min(1, max(0, fraction)) * 100).rounded())
        switch phase {
        case .succeeded: return String(localized: "Finished")
        case .failed: return String(localized: "Failed")
        case .reconnecting: return String(localized: "Reconnecting, \(percent) percent")
        case .unknown: return String(localized: "Result unknown")
        case .running: return String(localized: "\(percent) percent complete")
        }
    }
}

/// One stage in the segmented track: label, checkmark when done, emphasised while active.
struct ActivityStageSegment: View {
    let stage: ActivityStageState
    let label: String
    let isActive: Bool
    let isDone: Bool
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                if isDone {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 9, weight: .bold))
                } else if isActive {
                    Circle().fill(accent).frame(width: 5, height: 5)
                }
                Text(label)
                    .font(.caption2)
                    .fontWeight(isActive ? .semibold : .regular)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isActive || isDone ? Color.primary : Color.secondary)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(accent.opacity(isActive ? 0.22 : 0.14))
                    Capsule()
                        .fill(LinearGradient(colors: [accent.opacity(0.7), accent], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(stage.fraction > 0 ? 3 : 0, proxy.size.width * min(1, max(0, stage.fraction))))
                }
            }
            .frame(height: 4)
            .overlay {
                if isActive {
                    Capsule().stroke(accent.opacity(0.55), lineWidth: 0.75)
                        .padding(-1.5)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(label), \(isDone ? String(localized: "done") : isActive ? String(localized: "in progress") : String(localized: "waiting"))"))
    }
}

struct ActivityStageTrack: View {
    let stages: [ActivityStageState]
    let action: ActivityAction
    let accent: Color

    var body: some View {
        let activeIndex = stages.firstIndex { $0.fraction < 0.999 } ?? stages.count - 1
        HStack(alignment: .top, spacing: 6) {
            ForEach(Array(stages.enumerated()), id: \.offset) { index, stage in
                ActivityStageSegment(
                    stage: stage,
                    label: label(for: stage.kind),
                    isActive: index == activeIndex && stage.fraction < 0.999,
                    isDone: stage.fraction >= 0.999,
                    accent: accent
                )
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func label(for kind: ActivityStageKind) -> String {
        switch kind {
        case .download: String(localized: "Download")
        case .unpack: String(localized: "Unpack")
        case .restart: String(localized: "Restart")
        case .apply: action.stageLabel
        }
    }
}

/// One readable batch line: done/failed count on the left, the next waiting stack names
/// (in full, up to two, then "+N") on the right. Replaces the image detail line for batches.
struct ActivityBatchLine: View {
    let state: ActionActivityContent
    let accent: Color

    private var waitingNames: [String] {
        state.queue.filter { $0.status == .waiting }.map(\.name)
    }

    var body: some View {
        HStack(spacing: 6) {
            leftLabel
            Spacer(minLength: 4)
            if state.queueWaiting > 0 {
                BatchNextText(names: waitingNames, waitingCount: state.queueWaiting)
            } else if let label = state.imagesLabel() ?? state.containersLabel() {
                Text(label)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilitySentence))
    }

    @ViewBuilder
    private var leftLabel: some View {
        if state.queueFailed > 0 {
            HStack(spacing: 3) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(state.queueFailed == 1 ? String(localized: "1 failed") : String(localized: "\(state.queueFailed) failed"))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
            .fixedSize()
        } else if state.queueUnknown > 0 {
            HStack(spacing: 3) {
                Image(systemName: "questionmark.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(state.queueUnknown == 1 ? String(localized: "1 to check") : String(localized: "\(state.queueUnknown) to check"))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.orange)
            .fixedSize()
        } else {
            HStack(spacing: 3) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text(state.queueDone == 1 ? String(localized: "1 done") : String(localized: "\(state.queueDone) done"))
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
            .fixedSize()
        }
    }

    private var accessibilitySentence: String {
        var parts: [String] = []
        if state.queueFailed > 0 {
            parts.append(state.queueFailed == 1 ? String(localized: "1 stack failed") : String(localized: "\(state.queueFailed) stacks failed"))
        } else if state.queueUnknown > 0 {
            parts.append(state.queueUnknown == 1 ? String(localized: "1 stack needs to be checked") : String(localized: "\(state.queueUnknown) stacks need to be checked"))
        } else {
            parts.append(state.queueDone == 1 ? String(localized: "1 stack done") : String(localized: "\(state.queueDone) stacks done"))
        }
        if state.queueWaiting > 0 {
            let shown = Array(waitingNames.prefix(2))
            if shown.isEmpty {
                parts.append(String(localized: "\(state.queueWaiting) waiting"))
            } else {
                let remaining = max(0, state.queueWaiting - shown.count)
                let names = shown.joined(separator: ", ")
                parts.append(remaining > 0
                    ? String(localized: "Next: \(names), and \(remaining) more")
                    : String(localized: "Next: \(names)"))
            }
        }
        return parts.joined(separator: ". ") + "."
    }
}

/// Shows "Next: name, name +N" using as many full names as fit (up to two).
struct BatchNextText: View {
    let names: [String]
    let waitingCount: Int

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if names.count >= 2 {
                line(names: Array(names.prefix(2)), remaining: max(0, waitingCount - 2))
            }
            if let first = names.first {
                line(names: [first], remaining: max(0, waitingCount - 1))
            }
            Text("+\(waitingCount)")
                .font(.caption.weight(.semibold))
                .fixedSize()
        }
    }

    private func line(names: [String], remaining: Int) -> some View {
        HStack(spacing: 3) {
            Text("Next: \(names.joined(separator: ", "))")
                .lineLimit(1)
            if remaining > 0 {
                Text("+\(remaining)")
                    .fontWeight(.semibold)
                    .fixedSize()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Normal detail line for single actions, or the batch summary line when a batch has waiting
/// or failed stacks.
struct ActivityDetailOrBatchLine: View {
    let state: ActionActivityContent
    let accent: Color

    var body: some View {
        if state.queueTotal > 1 && (state.queueWaiting > 0 || state.queueFailed > 0 || state.queueUnknown > 0) {
            ActivityBatchLine(state: state, accent: accent)
        } else {
            ActivityDetailLine(state: state, accent: accent)
        }
    }
}

/// Single-action detail line: status left, "2 of 4 images" (or containers) right.
struct ActivityDetailLine: View {
    let state: ActionActivityContent
    let accent: Color

    var body: some View {
        HStack(spacing: 8) {
            Text(state.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            if let label = state.imagesLabel() ?? state.containersLabel() {
                Text(label)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

struct ActivityPercentText: View {
    let fraction: Double
    let phase: ActionActivityContent.Phase
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let percent = Int((min(1, max(0, fraction)) * 100).rounded())
        Text("\(percent)%")
            .font(.system(size: size, weight: .bold, design: .rounded).monospacedDigit())
            .contentTransition(reduceMotion ? .identity : .numericText(value: fraction))
            .animation(reduceMotion ? nil : .snappy, value: fraction)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityLabel(String(localized: "\(percent) percent"))
    }
}

struct ElapsedTimeText: View {
    let state: ActionActivityContent

    var body: some View {
        if let finishedAt = state.finishedAt {
            Text(Self.duration(from: state.startedAt, to: finishedAt))
                .monospacedDigit()
        } else {
            Text(timerInterval: state.startedAt...Date.distantFuture, countsDown: false)
                .monospacedDigit()
        }
    }

    static func duration(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start).rounded()))
        if seconds < 60 { return String(localized: "\(seconds) sec") }
        let minutes = seconds / 60
        let rest = seconds % 60
        return String(localized: "\(minutes) min \(rest) sec")
    }
}

/// The Lock Screen / banner layout.
struct LockScreenActivityView: View {
    let state: ActionActivityContent
    let attributes: ActionActivityAttributes
    let isStale: Bool

    private var accent: Color { AccentChoice(rawValue: attributes.accent)?.color ?? .deckhandTeal }
    private var action: ActivityAction { ActivityAction(rawValue: state.action) ?? .update }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if isStale && !state.isFinished {
                staleBody
            } else if state.isFinished {
                finishedBody
            } else {
                ActivityStageTrack(stages: state.stages, action: action, accent: accent)
                ActivityDetailOrBatchLine(state: state, accent: accent)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background {
            ActivityBackground(accent: accent)
        }
        .activityBackgroundTint(.clear)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            ActivityRing(fraction: state.fraction, action: action, accent: accent, phase: state.phase,
                         size: 42, lineWidth: 4.5)
            VStack(alignment: .leading, spacing: 1) {
                Text(state.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 4) {
                    Text(attributes.serverName)
                        .lineLimit(1)
                    Text("·")
                    ElapsedTimeText(state: state)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 4)
            if state.queueTotal > 1 && !state.isFinished && !(isStale) {
                Text("\(state.queueDone)/\(state.queueTotal)")
                    .font(.system(size: 24, weight: .bold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: Double(state.queueDone)))
                    .accessibilityLabel(String(localized: "\(state.queueDone) of \(state.queueTotal) stacks done"))
            } else {
                ActivityPercentText(fraction: state.fraction, phase: state.phase, size: 30)
            }
        }
    }

    /// Stale: don't show a frozen bar; tell the user the server is still working.
    private var staleBody: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Still running on \(attributes.serverName)")
                .font(.subheadline.weight(.semibold))
            Text("Open Deckhand to check")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var finishedBody: some View {
        if let message = state.phase.failureMessage {
            if state.queueTotal > 1 {
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.status)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("\(state.status). \(message)"))
            } else {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        } else {
            HStack(spacing: 4) {
                if state.phase.isSucceeded {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                        .accessibilityHidden(true)
                }
                Text(state.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if let label = state.imagesLabel() {
                    Text(label)
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Apple Watch Smart Stack compact layout.
struct WatchCompactActivityView: View {
    let state: ActionActivityContent
    let attributes: ActionActivityAttributes
    let isStale: Bool

    private var accent: Color { AccentChoice(rawValue: attributes.accent)?.color ?? .deckhandTeal }
    private var action: ActivityAction { ActivityAction(rawValue: state.action) ?? .update }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ActivityRing(fraction: state.fraction, action: action, accent: accent, phase: state.phase,
                             size: 30, lineWidth: 3.5)
                VStack(alignment: .leading, spacing: 0) {
                    Text(state.title)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if isStale && !state.isFinished {
                        Text("Still running on \(attributes.serverName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(state.isFinished ? state.status : (state.queueTotal > 1 ? "\(state.queueDone)/\(state.queueTotal)" : state.status))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 2)
                if !state.isFinished && !isStale {
                    ActivityPercentText(fraction: state.fraction, phase: state.phase, size: 18)
                }
            }
            if !state.isFinished && !isStale {
                ActivityStageTrack(stages: state.stages, action: action, accent: accent)
            }
            if isStale && !state.isFinished {
                Text("Open Deckhand to check")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            ActivityBackground(accent: accent)
        }
    }
}

/// Chooses the watch compact layout or the full Lock Screen layout.
struct ActivityRootView: View {
    let state: ActionActivityContent
    let attributes: ActionActivityAttributes
    let isStale: Bool
    @Environment(\.activityFamily) private var activityFamily

    var body: some View {
        if activityFamily == .small {
            WatchCompactActivityView(state: state, attributes: attributes, isStale: isStale)
        } else {
            LockScreenActivityView(state: state, attributes: attributes, isStale: isStale)
        }
    }
}

/// The detail line shared with the Dynamic Island expanded view.
struct DynamicIslandDetailView: View {
    let state: ActionActivityContent
    let accent: Color
    let isStale: Bool
    let serverName: String

    var body: some View {
        if isStale && !state.isFinished {
            HStack(spacing: 4) {
                Text("Still running on \(serverName)")
                Spacer(minLength: 2)
                Text("Open Deckhand to check")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        } else if state.isFinished {
            if let message = state.phase.failureMessage {
                Text(state.queueTotal > 1 ? "\(state.status) · \(message)" : message)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                ActivityDetailLine(state: state, accent: accent)
            }
        } else {
            ActivityDetailOrBatchLine(state: state, accent: accent)
        }
    }
}

/// Dynamic Island compact leading/trailing/minimal and expanded contents.
struct DynamicIslandViews {
    let context: ActivityViewContext<ActionActivityAttributes>

    private var state: ActionActivityContent { context.state }
    private var accent: Color { AccentChoice(rawValue: context.attributes.accent)?.color ?? .deckhandTeal }
    private var action: ActivityAction { ActivityAction(rawValue: state.action) ?? .update }

    func ring(size: CGFloat, lineWidth: CGFloat) -> some View {
        ActivityRing(fraction: state.fraction, action: action, accent: accent, phase: state.phase, size: size, lineWidth: lineWidth)
    }

    @ViewBuilder
    func compactLeading() -> some View {
        ring(size: 22, lineWidth: 2.5)
            .padding(.leading, 2)
    }

    @ViewBuilder
    func compactTrailing() -> some View {
        Group {
            if state.queueTotal > 1 {
                Text("\(state.queueDone)/\(state.queueTotal)")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
            } else {
                let percent = Int((min(1, max(0, state.fraction)) * 100).rounded())
                Text("\(percent)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: state.fraction))
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(maxWidth: 42, alignment: .trailing)
        .padding(.trailing, 2)
    }

    @ViewBuilder
    func minimal() -> some View {
        ring(size: 18, lineWidth: 2)
    }

    @ViewBuilder
    func expandedLeading() -> some View {
        ring(size: 30, lineWidth: 3)
    }

    @ViewBuilder
    func expandedTrailing() -> some View {
        Group {
            if state.queueTotal > 1 && !state.isFinished {
                Text("\(state.queueDone)/\(state.queueTotal)")
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
            } else {
                ActivityPercentText(fraction: state.fraction, phase: state.phase, size: 22)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    func expandedBottom() -> some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 0) {
                Text(state.title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if context.attributes.serverName.count <= 22 {
                    HStack(spacing: 3) {
                        Text(context.attributes.serverName)
                        if state.finishedAt != nil {
                            Text("·")
                            ElapsedTimeText(state: state)
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                }
            }
            if !(context.isStale && !state.isFinished) && !state.isFinished {
                ActivityStageTrack(stages: state.stages, action: action, accent: accent)
            }
            DynamicIslandDetailView(state: state, accent: accent, isStale: context.isStale, serverName: context.attributes.serverName)
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 12)
    }
}
