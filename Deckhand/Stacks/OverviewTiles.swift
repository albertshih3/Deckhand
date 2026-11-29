import SwiftUI
import DeckhandKit

/// A status the overview tiles count and filter the stack list by.
enum OverviewFilter: String, CaseIterable, Identifiable, Hashable {
    case running, partial, stopped, notDeployed, inProgress

    var id: Self { self }

    var title: String {
        switch self {
        case .running: String(localized: "Running")
        case .partial: String(localized: "Partially Running")
        case .stopped: String(localized: "Stopped")
        case .notDeployed: String(localized: "Not Deployed")
        case .inProgress: String(localized: "In Progress")
        }
    }

    var symbol: String {
        switch self {
        case .running: StackStatus.running.symbol
        case .partial: "circle.lefthalf.filled"
        case .stopped: StackStatus.exited.symbol
        case .notDeployed: StackStatus.createdFile.symbol
        case .inProgress: "arrow.trianglehead.2.clockwise.rotate.90.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .running: .green
        case .partial: .orange
        case .stopped: .gray
        case .notDeployed: .blue
        case .inProgress: .accentColor
        }
    }

    /// Partially running stacks count only as partial, so the running tiles add up.
    func matches(_ stack: StackSummary, health: StackHealth?, isBusy: Bool) -> Bool {
        switch self {
        case .running: stack.status.isRunning && health?.isPartial != true
        case .partial: stack.status.isRunning && health?.isPartial == true
        case .stopped: stack.status.group == .stopped
        case .notDeployed: stack.status.group == .notDeployed
        case .inProgress: isBusy
        }
    }

    /// Always shown; the others appear when something matches (or they're selected).
    var isAlwaysShown: Bool { self == .running || self == .stopped || self == .notDeployed }
}

/// At-a-glance counts at the top of the stack list, in the style of Reminders' smart lists.
/// Tapping a tile filters the list to it; tapping it again clears the filter.
struct OverviewTiles: View {
    let counts: [OverviewFilter: Int]
    @Binding var selection: OverviewFilter?

    @ScaledMetric(relativeTo: .body) private var minimumWidth = 150

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: 10)], spacing: 10) {
                ForEach(visible) { filter in
                    OverviewTile(filter: filter, count: counts[filter] ?? 0, isSelected: selection == filter) {
                        withAnimation(.snappy) { selection = selection == filter ? nil : filter }
                    }
                }
            }
        }
        .animation(.snappy, value: visible)
    }

    private var visible: [OverviewFilter] {
        OverviewFilter.allCases.filter { $0.isAlwaysShown || (counts[$0] ?? 0) > 0 || selection == $0 }
    }
}

private struct OverviewTile: View {
    let filter: OverviewFilter
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: filter.symbol)
                        .font(.title2)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(filter.color))
                    Spacer(minLength: 4)
                    Text(count, format: .number)
                        .font(.title2.weight(.bold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(count)))
                        .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                }
                Text(filter.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isSelected ? AnyShapeStyle(.white.opacity(0.9)) : AnyShapeStyle(.secondary))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .contentShape(ConcentricRectangle(corners: .concentric(minimum: 16), isUniform: false))
        }
        .buttonStyle(.plain)
        // Concentric with the list section that holds the grid: outer corners follow the
        // section's curve (so its clip doesn't cut them), inner corners stay at 16.
        .glassEffect(.regular.tint(isSelected ? filter.color : filter.color.opacity(0.08)).interactive(),
                     in: ConcentricRectangle(corners: .concentric(minimum: 16), isUniform: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(filter.title)
        .accessibilityValue(Text(count, format: .number))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

#Preview {
    @Previewable @State var selection: OverviewFilter? = .running
    List {
        Section {} header: {
            OverviewTiles(counts: [.running: 8, .partial: 1, .stopped: 3, .notDeployed: 1, .inProgress: 1], selection: $selection)
                .textCase(nil)
        }
    }
    .tint(.deckhandTeal)
}
