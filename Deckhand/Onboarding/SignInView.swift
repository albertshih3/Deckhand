import SwiftUI
import DeckhandKit

/// Dockge sign-in, with a second step for a two-factor code when the account needs one.
struct SignInStep: View {
    let session: ServerSession
    let onSignedIn: () -> Void

    @State private var username = ""
    @State private var password = ""
    @State private var code = ""
    @State private var needsCode = false
    @State private var isWorking = false
    @State private var error: String?
    @FocusState private var focused: Field?

    private enum Field { case username, password, code }

    var body: some View {
        OnboardingPage(
            symbol: needsCode ? "lock.rotation" : "person.crop.circle.fill",
            title: needsCode ? "Two-Factor Code" : "Sign In to Dockge",
            subtitle: needsCode
                ? "Enter the 6-digit code from your authenticator app."
                : "Use the account you sign in to \(session.config.name) with."
        ) {
            if needsCode {
                Section {
                    TextField("Code", text: $code, prompt: Text("123456"))
                        .oneTimeCodeEntry()
                        .font(.title2.monospacedDigit())
                        .focused($focused, equals: .code)
                        .onChange(of: code) { _, new in
                            if new.count == 6, new.allSatisfy(\.isNumber) { Task { await signIn() } }
                        }
                }
            } else {
                Section {
                    TextField("Username", text: $username)
                        .plainTextEntry()
                        .textContentType(.username)
                        .focused($focused, equals: .username)
                        .submitLabel(.next)
                        .onSubmit { focused = .password }
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .focused($focused, equals: .password)
                        .submitLabel(.go)
                        .onSubmit { Task { await signIn() } }
                } footer: {
                    Text("Deckhand keeps a sign-in token in your Keychain, never your password.")
                }
            }
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                }
            }
        } actions: {
            PrimaryActionButton(title: needsCode ? "Verify" : "Sign In", isLoading: isWorking) {
                Task { await signIn() }
            }
            .disabled(!canSubmit)
        }
        .onAppear { focused = .username }
        .animation(.smooth, value: needsCode)
    }

    private var canSubmit: Bool {
        !isWorking && !username.isEmpty && !password.isEmpty && (!needsCode || code.count >= 6)
    }

    private func signIn() async {
        guard canSubmit else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            switch try await session.login(username: username, password: password, twoFactorCode: needsCode ? code : nil) {
            case .loggedIn:
                error = nil
                onSignedIn()
            case .twoFactorRequired:
                error = nil
                needsCode = true
                focused = .code
            }
        } catch DockgeError.authenticationFailed(let message) {
            error = Self.friendly(message)
            if needsCode { code = "" }
        } catch {
            self.error = (error as? any LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Dockge sends i18n keys for auth errors.
    static func friendly(_ message: String) -> String {
        switch message {
        case "authIncorrectCreds": String(localized: "Incorrect username or password.")
        case "authInvalidToken": String(localized: "That code didn't work. Try the current one.")
        case "authUserInactiveOrDeleted": String(localized: "This account is inactive.")
        default:
            message.localizedCaseInsensitiveContains("too many")
                ? String(localized: "Too many attempts. Wait a minute, then try again.")
                : message
        }
    }
}

/// Sign-in presented from the app (session expired, signed out).
struct SignInSheet: View {
    let session: ServerSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SignInStep(session: session) { dismiss() }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
        }
    }
}
