import SwiftUI
#if os(macOS)
import AppKit
#endif
import DeckhandKit

/// The stack shown in the focused window, for the Stack menu (⌘U, ⌘R, ⌘E).
struct FocusedStack {
    let session: ServerSession
    let ref: StackRef
    let status: StackStatus
    let isBusy: Bool
    let isManaged: Bool
    let canEdit: Bool
    /// Opens the editor in the view that published this value.
    let relay: StackCommandRelay

    /// Dockge can't act on stacks outside its stacks folder.
    var canAct: Bool { isManaged && session.isConnected && !isBusy }
}

/// Carries menu commands that a view has to handle itself (opening a sheet, focusing a field).
@MainActor
@Observable
final class StackCommandRelay {
    private(set) var editRequests = 0
    func requestEdit() { editRequests += 1 }
}

/// Per-window: ⌘F asks the window to show and focus stack search.
@MainActor
@Observable
final class SearchCommandRelay {
    private(set) var requests = 0
    func requestSearch() { requests += 1 }
}

extension FocusedValues {
    @Entry var focusedStack: FocusedStack?
    @Entry var searchRelay: SearchCommandRelay?
}

/// A stack in its own window.
struct StackWindowID: Codable, Hashable {
    var server: UUID
    var ref: StackRef
}

struct DeckhandCommands: Commands {
    let actions: ActionCenter
    @FocusedValue(\.focusedStack) private var stack
    @FocusedValue(\.searchRelay) private var search

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Button("Find…") { find() }
                .keyboardShortcut("f")
                .disabled(search == nil && !Self.textViewHasFocus)
        }
        CommandMenu("Stack") {
            Button("Update", systemImage: StackAction.update.systemImage) { run(.update) }
                .keyboardShortcut("u")
                .disabled(!(stack?.canAct ?? false))
            Button("Restart", systemImage: StackAction.restart.systemImage) { run(.restart) }
                .keyboardShortcut("r")
                .disabled(!(stack.map { $0.canAct && $0.status.isRunning } ?? false))
            Divider()
            Button("Edit Configuration", systemImage: "pencil") { stack?.relay.requestEdit() }
                .keyboardShortcut("e")
                .disabled(!(stack?.canEdit ?? false))
        }
    }

    /// In the editor, ⌘F opens its find bar; elsewhere it focuses stack search.
    private func find() {
        #if os(macOS)
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.usesFindBar {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            textView.performFindPanelAction(item)
            return
        }
        #endif
        search?.requestSearch()
    }

    private static var textViewHasFocus: Bool {
        #if os(macOS)
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.usesFindBar ?? false
        #else
        false
        #endif
    }

    private func run(_ action: StackAction) {
        guard let stack else { return }
        Task { await actions.perform(action, on: stack.ref, in: stack.session) }
    }
}
