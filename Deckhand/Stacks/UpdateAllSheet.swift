import SwiftUI
import DeckhandKit

/// Confirms which stacks Update All should update, showing what changed in each.
/// Starts the updates and closes once they begin.
struct UpdateAllSheet: View {
    let session: ServerSession

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<StackRef> = []
    @State private var initialized = false

    var body: some View {
        let stacks = model.stacksToUpdate(in: session)
        let ignored = model.ignoredStacks(in: session)
        let skipped = model.skippedStacks(in: session)
        let checker = model.updates(for: session.id)

        NavigationStack {
            List {
                Section {
                    ForEach(stacks) { stack in
                        UpdateSelectionRow(
                            stack: stack,
                            updates: checker.updates(for: stack.ref, server: session.id),
                            notes: checker.releaseNotes(for: stack.ref, server: session.id),
                            isSelected: selected.contains(stack.ref)
                        ) {
                            toggle(stack.ref)
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Updates run one stack at a time. You can leave; Deckhand keeps going and notifies you when each finishes.")
                        if stacks.contains(where: { !$0.status.isRunning }) {
                            Text("Stopped stacks only download the new image; Dockge doesn't start them.")
                        }
                    }
                }

                if !ignored.isEmpty || !skipped.isEmpty {
                    Section {
                        NavigationLink {
                            IgnoredUpdatesView(session: session, autoDismissWhenEmpty: true)
                        } label: {
                            Label("Ignored Updates", systemImage: "bell.slash")
                        }
                    }
                }
            }
            .groupedListStyle()
            .navigationTitle("Update All")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    start(stacks)
                } label: {
                    Text("Update ^[\(selected.count) Stack](inflect: true)")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(selected.isEmpty || !session.isConnected)
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .onAppear {
                guard !initialized else { return }
                selected = Set(stacks.map(\.ref))
                initialized = true
            }
            .onChange(of: stacks.map(\.ref)) { old, new in
                let newRefs = Set(new)
                let oldRefs = Set(old)
                selected.formIntersection(newRefs)
                selected.formUnion(newRefs.subtracting(oldRefs))
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 460, idealHeight: 680)
        #endif
    }

    private func toggle(_ ref: StackRef) {
        if selected.contains(ref) {
            selected.remove(ref)
        } else {
            selected.insert(ref)
        }
    }

    private func start(_ stacks: [StackSummary]) {
        let refs = stacks.map(\.ref).filter(selected.contains)
        dismiss()
        Task { await model.update(refs, in: session) }
    }
}

private struct UpdateSelectionRow: View {
    let stack: StackSummary
    let updates: [ServiceUpdate]
    let notes: [ReleaseNote]
    let isSelected: Bool
    let toggle: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: toggle) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(stack.name)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    if !images.isEmpty {
                        Text(images)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                    if !stack.status.isRunning {
                        Label(stack.status.title, systemImage: stack.status.symbol)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .labelStyle(.titleAndIcon)
                    }
                    if let version {
                        Text("Version \(version)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("update-\(stack.name)")
    }

    private var images: String {
        var seen = Set<String>()
        return updates.map { ImageDisplayName.short($0.image.description) }
            .filter { seen.insert($0).inserted }
            .joined(separator: ", ")
    }

    private var version: String? {
        var seen = Set<String>()
        let tags = notes.map(\.release.tagName).filter { seen.insert($0).inserted }
        return tags.isEmpty ? nil : tags.joined(separator: ", ")
    }
}

/// Ignored and skipped updates as a sheet of their own, opened from the stack list menu.
struct IgnoredUpdatesSheet: View {
    let session: ServerSession

    var body: some View {
        NavigationStack {
            IgnoredUpdatesView(session: session, showsDoneButton: true)
        }
    }
}

/// Stacks whose updates were ignored or skipped, with ways to turn each back on.
struct IgnoredUpdatesView: View {
    let session: ServerSession
    var showsDoneButton = false
    var autoDismissWhenEmpty = false

    @Environment(AppModel.self) private var model
    @Environment(StackPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let ignored = model.ignoredStacks(in: session)
        let skipped = model.skippedStacks(in: session)
        List {
            if ignored.isEmpty && skipped.isEmpty {
                ContentUnavailableView("No Ignored or Skipped Updates", systemImage: "bell.slash",
                                       description: Text("Stacks whose updates you ignore or skip appear here."))
                    .listRowBackground(Color.clear)
            }
            if !ignored.isEmpty {
                Section {
                    ForEach(ignored) { stack in
                        PreferenceStackRow(stack: stack, health: session.health[stack.ref], buttonTitle: "Turn On Updates") {
                            withAnimation(.snappy) {
                                preferences.setIgnoresUpdates(false, for: stack.ref, server: session.id)
                            }
                        }
                    }
                } footer: {
                    Text("Ignored stacks are left out of Updates Available and Update All until you turn their updates back on.")
                }
            }
            if !skipped.isEmpty {
                Section {
                    ForEach(skipped) { stack in
                        PreferenceStackRow(stack: stack, health: session.health[stack.ref], buttonTitle: "Offer Update") {
                            withAnimation(.snappy) {
                                preferences.clearSkipped(stack.ref, server: session.id)
                            }
                        }
                    }
                } header: {
                    Text("Skipped")
                } footer: {
                    Text("Skipped stacks show up again when a newer image is published, or when you offer the update again.")
                }
            }
        }
        .groupedListStyle()
        .navigationTitle("Ignored Updates")
        .inlineNavigationTitle()
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .trailingAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onChange(of: ignored.isEmpty && skipped.isEmpty) { wasEmpty, isEmpty in
            if autoDismissWhenEmpty, !wasEmpty, isEmpty { dismiss() }
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 460, idealHeight: 680)
        #endif
    }
}

private struct PreferenceStackRow: View {
    let stack: StackSummary
    let health: StackHealth?
    let buttonTitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stack.name)
                    .font(.body.weight(.medium))
                Text(stack.status.title(health: health))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button(buttonTitle, action: action)
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
        }
    }
}
