import SwiftUI
import DeckhandKit

/// The stacks hidden from the list, with a way to bring each back. Unmanaged stacks
/// (outside Dockge's stacks folder) have their own section and toggle.
struct HiddenStacksView: View {
    let session: ServerSession

    @Environment(StackPreferences.self) private var preferences
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let hidden = hiddenStacks
        let managed = hidden.filter(\.isManagedByDockge)
        let unmanaged = hidden.filter { !$0.isManagedByDockge }
        let hasUnmanaged = unmanaged.isEmpty == false || session.stacks.contains { !$0.isManagedByDockge }

        List {
            if !managed.isEmpty {
                Section("Stacks") {
                    ForEach(managed) { stack in
                        HiddenStackRow(stack: stack, health: session.health[stack.ref], canUnhide: true) {
                            unhide(stack)
                        }
                    }
                }
            }

            if hasUnmanaged {
                Section {
                    Toggle("Hide Unmanaged Stacks", isOn: hidesUnmanaged)
                    ForEach(unmanaged) { stack in
                        HiddenStackRow(stack: stack, health: session.health[stack.ref], canUnhide: !preferences.hidesUnmanaged(server: session.id)) {
                            unhide(stack)
                        }
                    }
                } header: {
                    Text("Unmanaged")
                } footer: {
                    Text("Stacks Dockge doesn't manage, like apps created elsewhere on your server, can't be changed by Dockge.")
                }
            }

            if hidden.isEmpty {
                ContentUnavailableView("No Hidden Stacks", systemImage: "eye", description: Text("Stacks you hide appear here."))
                    .listRowBackground(Color.clear)
            }
        }
        .groupedListStyle()
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 460, idealHeight: 680)
        #endif
        .navigationTitle("Hidden Stacks")
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .trailingAction) {
                Button("Done") { dismiss() }
            }
        }
    }

    private var hiddenStacks: [StackSummary] {
        session.stacks.filter { preferences.isHidden($0, server: session.id) }
    }

    private var hidesUnmanaged: Binding<Bool> {
        Binding(
            get: { preferences.hidesUnmanaged(server: session.id) },
            set: { value in
                withAnimation(.snappy) { preferences.setHidesUnmanaged(value, server: session.id) }
            }
        )
    }

    private func unhide(_ stack: StackSummary) {
        withAnimation(.snappy) {
            preferences.setHidden(false, for: stack.ref, server: session.id)
        }
    }
}

private struct HiddenStackRow: View {
    let stack: StackSummary
    let health: StackHealth?
    let canUnhide: Bool
    let onUnhide: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            StatusDot(color: stack.status.color(health: health), label: stack.status.title(health: health))
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(stack.name)
                    .font(.body.weight(.medium))
                Text(stack.status.title(health: health))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if !stack.isManagedByDockge {
                Image(systemName: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .accessibilityLabel("Not managed by Dockge")
            }
            if canUnhide {
                Button("Unhide", action: onUnhide)
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
            }
        }
        .accessibilityElement(children: .contain)
    }
}
