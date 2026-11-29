import SwiftUI
import DeckhandKit

/// Edit a server's addresses, Cloudflare Access, Wi-Fi rules and connection mode.
struct ServerEditorView: View {
    let serverID: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ServerDraft?
    @State private var original: ServerConfig?
    @State private var test = ConnectionTest()
    @State private var reader = WiFiNetworkReader()
    @State private var wifiMessage: String?
    @State private var saveError: String?
    @State private var showSignIn = false
    @State private var confirmSignOut = false
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if let draft {
                form(draft)
            } else {
                ProgressView()
            }
        }
        .navigationTitle(draft?.displayName ?? "")
        .inlineNavigationTitle()
        .task {
            guard draft == nil, let config = model.servers.first(where: { $0.id == serverID }) else { return }
            original = config
            draft = ServerDraft(config: config, secrets: model.secrets)
        }
    }

    private var session: ServerSession? { model.sessions[serverID] }

    @ViewBuilder
    private func form(_ draft: ServerDraft) -> some View {
        @Bindable var draft = draft
        Form {
            Section("Name") {
                TextField("Name", text: $draft.name, prompt: Text("Server Name"))
            }

            Section {
                TextField("Home Address", text: $draft.localAddress, prompt: Text("192.168.1.10:5001"))
                    .urlEntry()
                if draft.hasLocal && draft.hasRemote && AppCapabilities.wifiRules {
                    ForEach(draft.wifiNames, id: \.self) { Label($0, systemImage: "wifi") }
                        .onDelete { draft.wifiNames.remove(atOffsets: $0) }
                    Button("Add Current Wi-Fi Network", systemImage: "plus.circle") {
                        Task { await addCurrentNetwork(draft) }
                    }
                }
            } header: {
                Text("At Home · Optional")
            } footer: {
                if let wifiMessage {
                    Text(wifiMessage).foregroundStyle(.orange)
                } else if draft.hasLocal && draft.hasRemote {
                    Text(AppCapabilities.wifiRules
                         ? "On these Wi-Fi networks Deckhand uses your home address. Without any, it checks whether the home address answers."
                         : "Deckhand uses your home address whenever it answers, and the remote address otherwise.")
                }
            }

            Section {
                TextField("Remote Address", text: $draft.remoteAddress, prompt: Text("dockge.example.com"))
                    .urlEntry()
                if draft.hasRemote {
                    Toggle("Cloudflare Access", isOn: $draft.usesCloudflareAccess.animation())
                    if draft.usesCloudflareAccess {
                        TextField("Client ID", text: $draft.cloudflareClientID, prompt: Text("Client ID"))
                            .plainTextEntry()
                        SecureField("Client Secret", text: $draft.cloudflareClientSecret, prompt: Text("Client Secret"))
                            .plainTextEntry()
                    }
                }
            } header: {
                Text("On the Go")
            } footer: {
                if draft.remoteIsInsecure {
                    Label("This address isn't encrypted. Use https://.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if draft.hasRemote && draft.usesCloudflareAccess {
                    Text("This token will be stored in your Keychain.")
                }
            }

            if draft.hasLocal && draft.hasRemote {
                Section {
                    Picker("Use", selection: $draft.selectionMode) {
                        Text("Automatically").tag(EndpointSelectionMode.automatic)
                        Text("Home Address").tag(EndpointSelectionMode.local)
                        Text("Remote Address").tag(EndpointSelectionMode.remote)
                    }
                } header: {
                    Text("Connection")
                } footer: {
                    if let session { Text("Currently: \(ConnectionDescription(session).text)") }
                }
            }

            Section {
                Button {
                    Task { await test.run(draft.endpointsForTesting()) }
                } label: {
                    HStack {
                        Text("Test Connection")
                        Spacer()
                        if test.isRunning { ProgressView() }
                    }
                }
                .disabled(test.isRunning || !draft.canSave)
                ForEach(test.checks) { check in
                    LabeledContent(check.kind == .local ? "Home Address" : "Remote Address") {
                        switch check.state {
                        case .pending, .running: ProgressView()
                        case .passed: Label("Reachable", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        case .failed(let reason): Text(reason).foregroundStyle(.red).font(.footnote)
                        }
                    }
                }
            }

            Section("Account") {
                if session?.hasStoredLogin == true {
                    LabeledContent("Status", value: String(localized: "Signed In"))
                    RowButton("Sign Out", role: .destructive) { confirmSignOut = true }
                        .confirmationDialog("Sign out of \(draft.displayName)?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                            Button("Sign Out", role: .destructive) {
                                Task { await session?.logout() }
                            }
                        }
                } else {
                    Button("Sign In") { showSignIn = true }
                }
            }

            if let saveError {
                Section { Text(saveError).foregroundStyle(.red) }
            }

            Section {
                RowButton("Delete Server", role: .destructive) { confirmDelete = true }
                    .confirmationDialog("Delete \(draft.displayName)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("Delete Server", role: .destructive) {
                            Task {
                                await model.deleteServer(id: serverID)
                                dismiss()
                            }
                        }
                    } message: {
                        Text("Your stacks keep running. You can add the server again anytime.")
                    }
            } footer: {
                Text("Removes the server and its saved credentials from Deckhand. Nothing changes on the server.")
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(draft) }
                    .disabled(!draft.canSave)
            }
        }
        .sheet(isPresented: $showSignIn) {
            if let session { SignInSheet(session: session) }
        }
    }

    private func save(_ draft: ServerDraft) {
        let (config, headers) = draft.makeConfig()
        do {
            try model.save(config, headerValues: headers)
            saveError = nil
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func addCurrentNetwork(_ draft: ServerDraft) async {
        switch await reader.currentNetworkName() {
        case .success(let name):
            wifiMessage = nil
            if !draft.wifiNames.contains(name) { draft.wifiNames.append(name) }
        case .failure(let failure):
            wifiMessage = failure.message
        }
    }
}

/// "Add Server" from inside the app: the setup steps without the welcome screens.
struct AddServerFlow: View {
    var exitsDemoOnFinish = false
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var path: [SetupStep] = []
    @State private var draft = ServerDraft()
    @State private var session: ServerSession?

    var body: some View {
        NavigationStack(path: $path) {
            ServerSetupSteps(step: .address, draft: draft, session: $session, path: $path, onFinish: finish)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
                .navigationDestination(for: SetupStep.self) { step in
                    ServerSetupSteps(step: step, draft: draft, session: $session, path: $path, onFinish: finish)
                }
        }
        .interactiveDismissDisabled(!path.isEmpty)
    }

    private func finish() {
        if exitsDemoOnFinish { Task { await model.exitDemo() } }
        dismiss()
    }
}
