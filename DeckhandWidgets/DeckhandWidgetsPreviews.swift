import SwiftUI
import WidgetKit

#if DEBUG
private let sampleAttributes = ActionActivityAttributes.sample()

#Preview("Lock Screen — Running") {
    LockScreenActivityView(state: ActivitySampleContent.running(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
        .preferredColorScheme(.light)
}

#Preview("Lock Screen — Running Dark") {
    LockScreenActivityView(state: ActivitySampleContent.running(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
        .preferredColorScheme(.dark)
}

#Preview("Lock Screen — Batch") {
    LockScreenActivityView(state: ActivitySampleContent.batch(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
}

#Preview("Lock Screen — Reconnecting") {
    LockScreenActivityView(state: ActivitySampleContent.reconnecting(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
}

#Preview("Lock Screen — Succeeded") {
    LockScreenActivityView(state: ActivitySampleContent.succeeded(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
}

#Preview("Lock Screen — Failed") {
    LockScreenActivityView(state: ActivitySampleContent.failed(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
}

#Preview("Lock Screen — Unknown") {
    LockScreenActivityView(state: ActivitySampleContent.unknown(), attributes: sampleAttributes, isStale: false)
        .frame(width: 360)
}

#Preview("Lock Screen — Stale") {
    LockScreenActivityView(state: ActivitySampleContent.running(), attributes: sampleAttributes, isStale: true)
        .frame(width: 360)
}

#Preview("Watch Smart Stack — Running") {
    WatchCompactActivityView(state: ActivitySampleContent.running(), attributes: sampleAttributes, isStale: false)
        .frame(width: 170, height: 90)
        .environment(\.activityFamily, .small)
}

#Preview("Watch Smart Stack — Finished") {
    WatchCompactActivityView(state: ActivitySampleContent.succeeded(), attributes: sampleAttributes, isStale: false)
        .frame(width: 170, height: 90)
        .environment(\.activityFamily, .small)
}

#Preview("Activity — Running", as: .content, using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.running()
}

#Preview("Activity — Batch", as: .content, using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.batch()
}

#Preview("Activity — Finished", as: .content, using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.succeeded()
}

#Preview("Activity — Failed", as: .content, using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.failed()
}

#Preview("Dynamic Island — Compact", as: .dynamicIsland(.compact), using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.running()
    ActivitySampleContent.batch()
    ActivitySampleContent.succeeded()
}

#Preview("Dynamic Island — Expanded", as: .dynamicIsland(.expanded), using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.running()
    ActivitySampleContent.batch()
    ActivitySampleContent.succeeded()
}

#Preview("Dynamic Island — Minimal", as: .dynamicIsland(.minimal), using: ActionActivityAttributes.sample()) {
    DeckhandLiveActivity()
} contentStates: {
    ActivitySampleContent.running()
}
#endif
