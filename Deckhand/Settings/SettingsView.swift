import SwiftUI
import DeckhandKit

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage(StorageKeys.accent) private var accent: AccentChoice = .teal
    @AppStorage(StorageKeys.theme) private var theme: ThemeChoice = .system
    @AppStorage(StorageKeys.completedOnboarding) private var hasCompletedOnboarding = false
    @State private var showAddServer = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(model.servers) { server in
                        NavigationLink(value: server.id) {
                            ServerSettingsRow(server: server, session: model.sessions[server.id])
                        }
                    }
                    Button("Add Server", systemImage: "plus") { showAddServer = true }
                } header: {
                    Text("Servers")
                } footer: {
                    if let warning = model.storageWarning { Text(warning) }
                }

                Section {
                    if model.isDemoActive {
                        Button("Exit Demo", systemImage: "xmark.circle") {
                            Task { await model.exitDemo() }
                        }
                    } else {
                        Button("Explore the Demo", systemImage: "sparkles") { model.startDemo() }
                    }
                } footer: {
                    Text("The demo shows sample stacks on a simulated server.")
                }

                Section("Display") {
                    AccentPicker(selection: $accent)
                    Picker("Appearance", selection: $theme) {
                        ForEach(ThemeChoice.allCases) { Text($0.name).tag($0) }
                    }
                }

                Section {
                    Toggle(AppCapabilities.iCloudSync ? "Sync with iCloud" : "Sync with iCloud Keychain",
                           isOn: Binding(get: { model.iCloudSync }, set: { model.iCloudSync = $0 }))
                } header: {
                    Text("Privacy")
                } footer: {
                    if AppCapabilities.iCloudSync {
                        Text("Syncs your servers with iCloud and your credentials with iCloud Keychain. Turn off to keep everything on this device only. Server syncing changes take effect the next time Deckhand opens.")
                    } else {
                        Text("Syncs your sign-in and access tokens to your other devices with iCloud Keychain. Turn off to keep them on this device only.")
                    }
                }

                Section("About") {
                    LabeledContent("Version", value: Self.appVersion)
                    LabeledContent("Supported Dockge", value: Dockge.supportedVersion)
                    Link(destination: URL(string: "https://github.com/louislam/dockge")!) {
                        Label("Dockge on GitHub", systemImage: "arrow.up.right.square")
                    }
                }

                #if DEBUG
                Section("Developer") {
                    Button("Show Onboarding Again") { hasCompletedOnboarding = false }
                }
                #endif
            }
            .formStyle(.grouped)
            .navigationTitle("Settings")
            .navigationDestination(for: UUID.self) { ServerEditorView(serverID: $0) }
            .sheet(isPresented: $showAddServer) { AddServerFlow() }
        }
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}

private struct ServerSettingsRow: View {
    let server: ServerConfig
    let session: ServerSession?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(server.name)
                if let session {
                    let description = ConnectionDescription(session)
                    Text(description.text)
                        .font(.subheadline)
                        .foregroundStyle(description.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
            }
        }
    }
}

/// A row of color swatches, like Settings ▸ Accessibility or Freeform's color picker.
struct AccentPicker: View {
    @Binding var selection: AccentChoice

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LabeledContent("Accent Color", value: selection.name)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 36, maximum: 44), spacing: 12)], spacing: 12) {
                ForEach(AccentChoice.allCases) { choice in
                    Button {
                        withAnimation(.snappy) { selection = choice }
                    } label: {
                        Circle()
                            .fill(choice.color.gradient)
                            .frame(width: 30, height: 30)
                            .overlay {
                                if choice == selection {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(3)
                            .overlay(Circle().strokeBorder(choice == selection ? choice.color : .clear, lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(choice.name)
                    .accessibilityAddTraits(choice == selection ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 4)
    }
}
