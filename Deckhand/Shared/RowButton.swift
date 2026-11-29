import SwiftUI

/// A list-row button whose frame spans the row, so a confirmation dialog anchored to it
/// (a popover on iPhone 26+) points at the middle of the row rather than at its text.
struct RowButton: View {
    let title: LocalizedStringKey
    var role: ButtonRole?
    let action: () -> Void

    init(_ title: LocalizedStringKey, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        #if os(macOS)
        // Mac list buttons are bordered and don't color destructive roles.
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? AnyShapeStyle(.red) : AnyShapeStyle(.tint))
        #endif
    }
}
