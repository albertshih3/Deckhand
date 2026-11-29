import SwiftUI
import DeckhandKit

/// Read-only compose file with line numbers. Editing arrives in M5.
struct ComposeFileView: View {
    let title: String
    let text: String

    var body: some View {
        ScrollView([.vertical, .horizontal]) {
            HStack(alignment: .top, spacing: 12) {
                Text(lineNumbers)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.trailing)
                    .accessibilityHidden(true)
                Text(text.isEmpty ? " " : text)
                    .textSelection(.enabled)
            }
            .font(.callout.monospaced())
            .padding()
        }
        .navigationTitle(title)
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .trailingAction) {
                ShareLink(item: text, preview: SharePreview(title))
            }
        }
    }

    private var lineNumbers: String {
        let count = max(1, text.split(separator: "\n", omittingEmptySubsequences: false).count)
        return (1...count).map(String.init).joined(separator: "\n")
    }
}

/// Environment variables with values hidden until revealed.
struct EnvFileView: View {
    let text: String
    @State private var revealed = false

    var body: some View {
        let variables = EnvFile(text).variables
        List {
            ForEach(variables) { variable in
                LabeledContent {
                    Text(revealed ? variable.value : String(repeating: "•", count: min(12, max(4, variable.value.count))))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(2)
                        .truncationMode(.middle)
                } label: {
                    Text(variable.key)
                        .font(.callout.monospaced().weight(.medium))
                }
            }
        }
        .groupedListStyle()
        .overlay {
            if variables.isEmpty {
                ContentUnavailableView("No Variables", systemImage: "list.bullet.rectangle",
                                       description: Text("This stack's .env file is empty."))
            }
        }
        .navigationTitle(".env")
        .inlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .trailingAction) {
                Button(revealed ? "Hide Values" : "Show Values", systemImage: revealed ? "eye.slash" : "eye") {
                    withAnimation { revealed.toggle() }
                }
            }
        }
    }
}
