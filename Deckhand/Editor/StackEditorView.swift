import SwiftUI
import DeckhandKit

enum StackFile: Hashable {
    case compose, env
}

/// Edits a stack's compose file and `.env`, validates them, and saves (or saves and deploys).
/// Hosts present it inside their own `NavigationStack` and decide what finishing means.
struct StackEditorView: View {
    let session: ServerSession
    let ref: StackRef
    let isNew: Bool
    let composeFileName: String
    let onCancel: () -> Void
    /// Called after a successful save; deploying (if asked) continues in the action center.
    let onSaved: () -> Void

    @Environment(ActionCenter.self) private var actions
    @State private var compose: String
    @State private var env: String
    @State private var savedCompose: String
    @State private var savedEnv: String
    @State private var file: StackFile
    @State private var composeIssues: [EditorIssue] = []
    @State private var envIssues: [EditorIssue] = []
    @State private var jump: EditorJump?
    @State private var isSaving = false
    @State private var saveError: SaveError?
    @State private var confirmDiscard = false

    init(session: ServerSession, ref: StackRef, isNew: Bool, composeYAML: String, composeENV: String,
         composeFileName: String = "compose.yaml", file: StackFile = .compose,
         onCancel: @escaping () -> Void, onSaved: @escaping () -> Void) {
        self.session = session
        self.ref = ref
        self.isNew = isNew
        self.composeFileName = composeFileName
        self.onCancel = onCancel
        self.onSaved = onSaved
        self.compose = composeYAML
        self.env = composeENV
        // A new stack counts as changed until it's saved.
        self.savedCompose = isNew ? "" : composeYAML
        self.savedEnv = isNew ? "" : composeENV
        self.file = file
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("File", selection: $file) {
                Text(composeFileName).tag(StackFile.compose)
                Text(".env").tag(StackFile.env)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.vertical, 8)

            Group {
                switch file {
                case .compose:
                    CodeEditor(text: $compose, issues: composeIssues, jump: jump, accessibilityLabel: composeFileName)
                case .env:
                    CodeEditor(text: $env, issues: envIssues, jump: jump, accessibilityLabel: ".env")
                }
            }
            .id(file)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !allIssues.isEmpty {
                IssuesBar(issues: allIssues) { show($0) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 820, minHeight: 460, idealHeight: 680)
        #endif
        .navigationTitle(isNew ? String(localized: "New Stack") : ref.name)
        .navigationSubtitle(isNew ? ref.name : (isDirty ? String(localized: "Edited") : ""))
        .inlineNavigationTitle()
        .toolbar { toolbar }
        .modifier(DiscardOnSwipe(isDirty: isDirty, isSaving: isSaving, isNew: isNew, name: ref.name, onDiscard: onCancel))
        .disabled(isSaving)
        #if DEBUG
        .onAppear {
            // Screenshot hook: -DeckhandEditorBroken adds a service without an image and a bad .env line.
            if ProcessInfo.processInfo.arguments.contains("-DeckhandEditorBroken"), !compose.contains("worker:") {
                compose += "  worker:\n    restart: always\n"
                env += "NOT A VARIABLE\n"
            }
            // Screenshot hook: -DeckhandEditorFocus shows the keyboard and accessory row.
            if ProcessInfo.processInfo.arguments.contains("-DeckhandEditorFocus") {
                jump = EditorJump(line: 2)
            }
            // Screenshot hook: -DeckhandEditorAutoDeploy saves and deploys right away.
            if ProcessInfo.processInfo.arguments.contains("-DeckhandEditorAutoDeploy") {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    await save(deploy: true)
                }
            }
        }
        #endif
        .task(id: compose) {
            try? await Task.sleep(for: .milliseconds(250))
            composeIssues = StackFileValidator.validateCompose(compose)
        }
        .task(id: env) {
            try? await Task.sleep(for: .milliseconds(250))
            envIssues = StackFileValidator.validateEnv(env)
        }
        .confirmationDialog(isNew ? String(localized: "Discard this new stack?") : String(localized: "Discard your changes to \(ref.name)?"),
                            isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive, action: onCancel)
            Button("Keep Editing", role: .cancel) {}
        }
        .alert(saveError?.title ?? "", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } }), presenting: saveError) { error in
            if let line = error.line {
                Button("Show Line \(line)") { show(EditorIssue(line: line, message: error.message)) }
            }
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.message)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel) {
                if isDirty { confirmDiscard = true } else { onCancel() }
            }
        }
        #if os(macOS)
        // Mac sheets show one confirmation item: Save and Deploy side by side.
        ToolbarItem(placement: .confirmationAction) {
            HStack {
                saveButton.buttonStyle(.glass)
                deployButton
            }
        }
        #else
        ToolbarItem(placement: .primaryAction) { saveButton }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .confirmationAction) { deployButton }
        #endif
    }

    private var saveButton: some View {
        Button("Save") { Task { await save(deploy: false) } }
            .disabled(!canSave || !isDirty)
    }

    @ViewBuilder
    private var deployButton: some View {
        if isSaving {
            ProgressView()
        } else {
            Button("Deploy") { Task { await save(deploy: true) } }
                .buttonStyle(.glassProminent)
                .disabled(!canSave)
                .accessibilityLabel("Save and Deploy")
        }
    }

    // MARK: State

    private var isDirty: Bool { compose != savedCompose || env != savedEnv }
    private var canSave: Bool { session.isConnected && !isSaving }

    private var allIssues: [FileIssue] {
        composeIssues.map { FileIssue(file: .compose, fileName: composeFileName, issue: $0) }
            + envIssues.map { FileIssue(file: .env, fileName: ".env", issue: $0) }
    }

    private func show(_ issue: FileIssue) {
        file = issue.file
        jump = EditorJump(line: issue.issue.line)
    }

    private func show(_ issue: EditorIssue) {
        jump = EditorJump(line: issue.line)
    }

    // MARK: Saving

    private func save(deploy: Bool) async {
        // Validate now (the live check is debounced) and stop at the first error.
        composeIssues = StackFileValidator.validateCompose(compose)
        envIssues = StackFileValidator.validateEnv(env)
        if let first = allIssues.first(where: { $0.issue.severity == .error }) {
            show(first)
            saveError = SaveError(
                title: String(localized: "Fix the Problems First"),
                message: String(localized: "\(first.fileName), line \(first.issue.line): \(first.issue.message)"),
                line: nil
            )
            return
        }

        isSaving = true
        defer { isSaving = false }
        let ref = ref, compose = compose, env = env, isNew = isNew
        do {
            try await session.withConnection { connection in
                try await connection.saveStack(ref, composeYAML: compose, composeENV: env, isNew: isNew)
            }
        } catch {
            saveError = SaveError(dockge: error, stack: ref.name)
            return
        }
        savedCompose = compose
        savedEnv = env
        if deploy {
            // Runs in the action center: progress, background continuation and a notification.
            let session = session, actions = actions
            Task { await actions.deploy(ref, composeYAML: compose, composeENV: env, isNew: false, in: session) }
        }
        onSaved()
    }
}

/// Swiping the sheet down with unsaved changes asks before discarding them (iOS 27's
/// dismissal confirmation). Earlier systems block the swipe; Cancel still asks.
private struct DiscardOnSwipe: ViewModifier {
    let isDirty: Bool
    let isSaving: Bool
    let isNew: Bool
    let name: String
    let onDiscard: () -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 27, *) {
            content
                .interactiveDismissDisabled(isSaving)
                .dismissalConfirmationDialog(isNew ? "Discard this new stack?" : "Discard your changes to \(name)?",
                                             shouldPresent: isDirty && !isSaving) {
                    Button("Discard Changes", role: .destructive, action: onDiscard)
                    Button("Keep Editing", role: .cancel) {}
                }
        } else {
            content.interactiveDismissDisabled(isDirty || isSaving)
        }
        #else
        content.interactiveDismissDisabled(isDirty || isSaving)
        #endif
    }
}

/// An issue with the file it belongs to.
private struct FileIssue: Identifiable, Hashable {
    let file: StackFile
    let fileName: String
    let issue: EditorIssue
    var id: String { "\(fileName)#\(issue.id)" }
}

/// The first problem, with a menu of all of them; tapping one jumps to its line.
private struct IssuesBar: View {
    let issues: [FileIssue]
    let show: (FileIssue) -> Void

    var body: some View {
        let first = issues[0]
        HStack(spacing: 10) {
            Button { show(first) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    icon(first.issue.severity)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(first.fileName) · Line \(first.issue.line)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(first.issue.message)
                            .font(.footnote)
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(.plain)
            if issues.count > 1 {
                Menu {
                    ForEach(issues) { item in
                        Button { show(item) } label: {
                            Label("\(item.fileName) · Line \(item.issue.line): \(item.issue.message)",
                                  systemImage: item.issue.severity == .error ? "xmark.octagon" : "exclamationmark.triangle")
                        }
                    }
                } label: {
                    Text("^[\(issues.count) problem](inflect: true)")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.glass)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
    }

    private func icon(_ severity: EditorIssue.Severity) -> some View {
        Image(systemName: severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
            .foregroundStyle(severity == .error ? .red : .orange)
            .accessibilityLabel(severity == .error ? "Error" : "Warning")
    }
}

/// A failed save, made readable; Dockge's YAML errors often name a line.
private struct SaveError: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let line: Int?

    init(title: String, message: String, line: Int?) {
        self.title = title
        self.message = message
        self.line = line
    }

    init(dockge error: any Error, stack: String) {
        title = String(localized: "Couldn't Save \(stack)")
        let message: String = if case DockgeError.server(let text) = error {
            text
        } else {
            (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        self.message = message
        line = Self.line(in: message)
    }

    /// "… at line 4, column 3" → 4.
    static func line(in message: String) -> Int? {
        guard let range = message.range(of: "line ", options: [.caseInsensitive, .backwards]) else { return nil }
        return Int(message[range.upperBound...].prefix { $0.isNumber })
    }
}
