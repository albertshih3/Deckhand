import SwiftUI
import DeckhandKit

enum SetupStep: Hashable {
    case connect
    case address
    case wifi
    case test
    case signIn
    case done
}

/// First-run experience: Welcome → Connect (or demo) → server setup → sign in → done.
struct OnboardingFlow: View {
    let onFinish: () -> Void
    @Environment(AppModel.self) private var model
    @State private var path: [SetupStep] = []
    @State private var draft = ServerDraft()
    @State private var session: ServerSession?

    var body: some View {
        NavigationStack(path: $path) {
            WelcomeView { path.append(.connect) }
                .hiddenNavigationBar()
                .navigationDestination(for: SetupStep.self) { step in
                    destination(for: step)
                }
        }
        #if DEBUG
        .task {
            // Screenshot hook: -DeckhandOnboardingStep connect|server
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "-DeckhandOnboardingStep"), index + 1 < arguments.count else { return }
            path = arguments[index + 1] == "server" ? [.connect, .address] : [.connect]
        }
        #endif
    }

    @ViewBuilder
    private func destination(for step: SetupStep) -> some View {
        switch step {
        case .connect:
            ConnectChoiceView(
                onConnect: { path.append(.address) },
                onDemo: {
                    model.startDemo()
                    onFinish()
                }
            )
        default:
            ServerSetupSteps(step: step, draft: draft, session: $session, path: $path, onFinish: onFinish)
        }
    }
}

/// The steps shared by first-run setup and "Add Server".
struct ServerSetupSteps: View {
    let step: SetupStep
    let draft: ServerDraft
    @Binding var session: ServerSession?
    @Binding var path: [SetupStep]
    let onFinish: () -> Void

    var body: some View {
        switch step {
        case .connect, .address:
            ServerDetailsStep(draft: draft) { path.append(.test) }
        case .wifi:
            WiFiRuleStep(draft: draft) { path.append(.test) }
        case .test:
            ConnectionTestStep(draft: draft) { saved in
                session = saved
                path.append(.signIn)
            }
        case .signIn:
            if let session {
                SignInStep(session: session) { path.append(.done) }
            }
        case .done:
            if let session {
                AllSetStep(session: session, onFinish: onFinish)
            }
        }
    }
}

struct WelcomeView: View {
    let onContinue: () -> Void

    var body: some View {
        WhatsNewLayout(features: WhatsNewRelease.current.features, buttonTitle: "Continue", action: onContinue) {
            Text("Welcome to\n\(Text("Deckhand").foregroundStyle(.tint))")
        } footer: {
            PrivacyNote()
        }
    }
}

struct ConnectChoiceView: View {
    let onConnect: () -> Void
    let onDemo: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 16) {
                Image(systemName: "server.rack")
                    .font(.system(size: 72))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce, options: .nonRepeating)
                    .accessibilityHidden(true)
                Text("Connect to Dockge")
                    .font(.largeTitle.bold())
                Text("Connect to your existing Dockge instance or try out the demo.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            .frame(maxWidth: 560)
            Spacer()
            VStack(spacing: 12) {
                PrimaryActionButton(title: "Connect Your Server", action: onConnect)
                SecondaryActionButton(title: "Explore the Demo", action: onDemo)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
            .frame(maxWidth: 560)
        }
        .inlineNavigationTitle()
    }
}

// MARK: - Server

/// Server name and URL, an optional local IP with its Wi-Fi network, and Cloudflare Access.
struct ServerDetailsStep: View {
    @Bindable var draft: ServerDraft
    let onContinue: () -> Void
    @State private var usesLocalIP: Bool
    @FocusState private var focused: Field?

    private enum Field { case name, url, localIP, ssid }

    init(draft: ServerDraft, onContinue: @escaping () -> Void) {
        self.draft = draft
        self.onContinue = onContinue
        self.usesLocalIP = draft.hasLocal
    }

    var body: some View {
        OnboardingPage(symbol: "server.rack", title: "Your Server") {
            Section {
                TextField("Server Name", text: $draft.name, prompt: Text("Server Name"))
                    .focused($focused, equals: .name)
                    .submitLabel(.next)
                    .onSubmit { focused = .url }
                TextField("Server URL", text: $draft.remoteAddress, prompt: Text("Server URL"))
                    .urlEntry()
                    .focused($focused, equals: .url)
            } footer: {
                if draft.hasRemote && draft.remoteURL == nil {
                    Text("That doesn't look like a URL.").foregroundStyle(.red)
                } else if draft.remoteIsInsecure {
                    Label("This address isn't encrypted. Use https://.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Text("Enter the URL used to access your Dockge instance.")
                }
            }

            if draft.hasRemote {
                Section {
                    Toggle("Protected by Cloudflare Access", isOn: $draft.usesCloudflareAccess.animation())
                    if draft.usesCloudflareAccess {
                        TextField("Client ID", text: $draft.cloudflareClientID, prompt: Text("Client ID"))
                            .plainTextEntry()
                            .textContentType(.username)
                        SecureField("Client Secret", text: $draft.cloudflareClientSecret, prompt: Text("Client Secret"))
                            .plainTextEntry()
                    }
                } footer: {
                    if draft.usesCloudflareAccess {
                        Text("This token will be stored in your Keychain.")
                    }
                }
            }

            Section {
                Toggle("Local IP", isOn: $usesLocalIP.animation())
                if usesLocalIP {
                    TextField("Local IP", text: $draft.localAddress, prompt: Text("Local IP"))
                        .urlEntry()
                        .focused($focused, equals: .localIP)
                        .submitLabel(.next)
                        .onSubmit { focused = .ssid }
                    TextField("Wi-Fi SSID", text: ssid, prompt: Text("Wi-Fi SSID"))
                        .plainTextEntry()
                        .focused($focused, equals: .ssid)
                }
            } footer: {
                if usesLocalIP && draft.hasLocal && !draft.isLocalValid {
                    Text("That doesn't look like an address. Try something like 192.168.1.10:5001.")
                        .foregroundStyle(.red)
                } else {
                    Text("Enter the local IP address of your Dockge server along with the name of your network. When you are connected to your home network, Deckhand will use your local IP address. This is optional. You can also enter your local IP in the server URL field to always use the local address.")
                }
            }
        } actions: {
            PrimaryActionButton(title: "Continue", action: onContinue)
                .disabled(!draft.hasRemote || !draft.canSave)
        }
        .onChange(of: usesLocalIP) { _, on in
            if !on {
                draft.localAddress = ""
                draft.wifiNames = []
            }
        }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-DeckhandNoAutoFocus") { return }
            #endif
            focused = .name
        }
    }

    /// One network name, stored as the draft's Wi-Fi rule.
    private var ssid: Binding<String> {
        Binding(
            get: { draft.wifiNames.first ?? "" },
            set: { name in
                let trimmed = name.trimmingCharacters(in: .whitespaces)
                draft.wifiNames = trimmed.isEmpty ? [] : [trimmed]
            }
        )
    }
}

// MARK: - Wi-Fi

struct WiFiRuleStep: View {
    @Bindable var draft: ServerDraft
    let onContinue: () -> Void
    @State private var reader = WiFiNetworkReader()
    @State private var isReading = false
    @State private var message: String?

    var body: some View {
        OnboardingPage(
            symbol: "wifi",
            title: "Switch Automatically",
            subtitle: "Deckhand can use your home address on your home Wi-Fi and the remote address everywhere else."
        ) {
            Section {
                ForEach(draft.wifiNames, id: \.self) { name in
                    Label(name, systemImage: "wifi")
                }
                .onDelete { draft.wifiNames.remove(atOffsets: $0) }
                Button {
                    Task { await addCurrentNetwork() }
                } label: {
                    HStack {
                        Label("Add Current Wi-Fi Network", systemImage: "plus.circle.fill")
                        Spacer()
                        if isReading { ProgressView() }
                    }
                }
                .disabled(isReading)
            } footer: {
                if let message {
                    Text(message).foregroundStyle(.orange)
                } else {
                    Text("Reading your Wi-Fi network's name requires location permission. Deckhand never stores or shares your location. If you skip this, Deckhand checks whether your home address answers instead.")
                }
            }
        } actions: {
            PrimaryActionButton(title: draft.wifiNames.isEmpty ? "Skip" : "Continue", action: onContinue)
        }
    }

    private func addCurrentNetwork() async {
        isReading = true
        defer { isReading = false }
        switch await reader.currentNetworkName() {
        case .success(let name):
            message = nil
            if !draft.wifiNames.contains(name) {
                withAnimation { draft.wifiNames.append(name) }
            }
        case .failure(let failure):
            message = failure.message
        }
    }
}

// MARK: - Test

struct ConnectionTestStep: View {
    let draft: ServerDraft
    let onSaved: (ServerSession) -> Void
    @Environment(AppModel.self) private var model
    @State private var test = ConnectionTest()
    @State private var saveError: String?

    var body: some View {
        OnboardingPage(
            symbol: test.isFinished ? (test.anyPassed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill") : "antenna.radiowaves.left.and.right",
            title: test.isFinished ? (test.anyPassed ? "Dockge Found" : "Couldn't Connect") : "Checking Connection",
            subtitle: test.isFinished
                ? (test.anyPassed ? "Next, sign in with your Dockge account." : "Check the details below, then go back to fix the address.")
                : "Making sure Deckhand can reach \(draft.displayName)."
        ) {
            Section {
                ForEach(test.checks) { check in
                    CheckRow(check: check)
                }
            } footer: {
                if test.anyPassed, test.checks.contains(where: { if case .failed = $0.state { true } else { false } }) {
                    Text("You can continue. Deckhand uses whichever address works.")
                }
            }
            if let saveError {
                Section { Text(saveError).foregroundStyle(.red) }
            }
        } actions: {
            if test.isFinished && !test.anyPassed {
                PrimaryActionButton(title: "Try Again") { Task { await run() } }
            } else {
                PrimaryActionButton(title: "Continue", isLoading: test.isRunning) { save() }
                    .disabled(!test.anyPassed)
            }
        }
        .task { await run() }
    }

    private func run() async {
        await test.run(draft.endpointsForTesting())
    }

    private func save() {
        let (config, headers) = draft.makeConfig()
        do {
            onSaved(try model.save(config, headerValues: headers))
        } catch {
            saveError = error.localizedDescription
        }
    }
}

private struct CheckRow: View {
    let check: ConnectionTest.Check

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(check.kind == .local ? "Home Address" : "Remote Address")
                    .font(.body)
                Text(check.url.absoluteString)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if case .failed(let reason) = check.state {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        switch check.state {
        case .pending, .running:
            ProgressView()
        case .passed:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                .accessibilityLabel("Connected")
        case .failed:
            Image(systemName: check.kind == .local ? "minus.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(check.kind == .local ? Color.secondary : Color.red)
                .accessibilityLabel("Not reachable")
        }
    }
}

// MARK: - Done

struct AllSetStep: View {
    let session: ServerSession
    let onFinish: () -> Void
    @State private var appeared = false

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 16) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 80))
                    .foregroundStyle(.tint)
                    .symbolEffect(.bounce, value: appeared)
                    .accessibilityHidden(true)
                Text("You're All Set")
                    .font(.largeTitle.bold())
                Group {
                    if session.stacks.isEmpty {
                        Text("Connected to \(session.config.name).")
                    } else {
                        Text("Found ^[\(session.stacks.count) stack](inflect: true) on \(session.config.name).")
                    }
                }
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 32)
            Spacer()
            PrimaryActionButton(title: "Start Using Deckhand", action: onFinish)
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
                .frame(maxWidth: 560)
        }
        .navigationBarBackButtonHidden()
        .sensoryFeedback(.success, trigger: appeared)
        .onAppear { appeared = true }
    }
}

#Preview("Welcome") {
    NavigationStack { WelcomeView {} }
        .tint(.deckhandTeal)
}

#Preview("Connect") {
    NavigationStack { ConnectChoiceView(onConnect: {}, onDemo: {}) }
        .tint(.deckhandTeal)
}
