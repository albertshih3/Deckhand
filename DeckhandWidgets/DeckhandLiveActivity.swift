import ActivityKit
import SwiftUI
import WidgetKit

/// The Live Activity for the current background run. Tapping opens that action's detail in
/// the Activity tab via `deckhand://activity/<uuid>`.
struct DeckhandLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ActionActivityAttributes.self) { context in
            ActivityRootView(state: context.state, attributes: context.attributes, isStale: context.isStale)
                .widgetURL(ActivityDeepLink.url(for: context.attributes.runID))
        } dynamicIsland: { context in
            let views = DynamicIslandViews(context: context)
            let accent = AccentChoice(rawValue: context.attributes.accent)?.color ?? .deckhandTeal
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    views.expandedLeading()
                }
                DynamicIslandExpandedRegion(.trailing) {
                    views.expandedTrailing()
                }
                DynamicIslandExpandedRegion(.bottom) {
                    views.expandedBottom()
                }
            } compactLeading: {
                views.compactLeading()
            } compactTrailing: {
                views.compactTrailing()
            } minimal: {
                views.minimal()
            }
            .widgetURL(ActivityDeepLink.url(for: context.attributes.runID))
            .keylineTint(accent)
            .contentMargins(.horizontal, 16, for: .expanded)
        }
        .supplementalActivityFamilies([.small])
    }
}
