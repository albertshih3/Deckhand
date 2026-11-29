import SwiftUI
import DeckhandKit

/// New Stack: choose a name, then edit the starter compose file.
struct NewStackSheet: View {
    let session: ServerSession
    /// Called with the new stack once it's saved.
    let onCreated: (StackRef) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var agent = ""
    @State private var showEditor = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text(verbatim: "my-app"))
                        .font(.body.monospaced())
                        .plainTextEntry()
                        .focused($nameFocused)
                        .submitLabel(.next)
                        .onSubmit(next)
                        .onChange(of: name) { _, newValue in
                            // Dockge only allows lowercase; help instead of failing.
                            let lowered = newValue.lowercased().replacingOccurrences(of: " ", with: "-")
                            if lowered != newValue { name = lowered }
                        }
                } header: {
                    Text("Stack Name")
                } footer: {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                    } else {
                        Text("Lowercase letters, numbers, - and _. It's also the stack's folder name on the server.")
                    }
                }
                if session.agents.count > 1 {
                    Section {
                        Picker("Create On", selection: $agent) {
                            ForEach(session.agents, id: \.endpoint) { info in
                                Text(info.endpoint.isEmpty ? session.config.name : ((info.name ?? "").isEmpty ? info.endpoint : info.name ?? info.endpoint))
                                    .tag(info.endpoint)
                            }
                        }
                    }
                }
            }
            .groupedListStyle()
            .navigationTitle("New Stack")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Next", action: next)
                        .disabled(!isValid)
                }
            }
            .navigationDestination(isPresented: $showEditor) {
                StackEditorView(
                    session: session,
                    ref: StackRef(agent: agent, name: name),
                    isNew: true,
                    composeYAML: StackTemplate.starterCompose,
                    composeENV: StackTemplate.starterEnv,
                    onCancel: { dismiss() },
                    onSaved: {
                        onCreated(StackRef(agent: agent, name: name))
                        dismiss()
                    }
                )
                .navigationBarBackButtonHiddenIfAvailable()
            }
            .onAppear { nameFocused = true }
            #if DEBUG
            .task {
                // Screenshot hook: -DeckhandNewStackName <name> goes straight to the editor.
                let arguments = ProcessInfo.processInfo.arguments
                if let index = arguments.firstIndex(of: "-DeckhandNewStackName"), index + 1 < arguments.count {
                    name = arguments[index + 1]
                    try? await Task.sleep(for: .milliseconds(600))
                    next()
                }
            }
            #endif
        }
    }

    private var isValid: Bool { !name.isEmpty && problem == nil }

    private var problem: String? {
        guard !name.isEmpty else { return nil }
        if !StackRef.isValidName(name) {
            return String(localized: "Use only lowercase letters, numbers, - and _.")
        }
        if session.stacks.contains(where: { $0.agent == agent && $0.name == name }) {
            return String(localized: "A stack named “\(name)” already exists.")
        }
        return nil
    }

    private func next() {
        guard isValid else { return }
        showEditor = true
    }
}

private extension View {
    func navigationBarBackButtonHiddenIfAvailable() -> some View {
        navigationBarBackButtonHidden(true)
    }
}
