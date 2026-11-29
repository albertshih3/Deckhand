import SwiftUI
import DeckhandKit

/// The GitHub release that goes with a stack's update: title, date, the notes and a link.
struct ReleaseNoteRow: View {
    let note: ReleaseNote

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(note.release.title)
                    .font(.headline)
                Spacer(minLength: 8)
                if let date = note.release.publishedAt {
                    Text(date, format: .dateTime.month().day().year())
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text(verbatim: note.repository.description)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if let body = Self.formatted(note.release.body) {
                Text(body)
                    .font(.subheadline)
                    .lineLimit(12)
                    .padding(.top, 2)
            }
            Link(destination: note.release.htmlURL) {
                Label("View on GitHub", systemImage: "arrow.up.right.square")
                    .font(.subheadline.weight(.semibold))
            }
            .padding(.top, 4)
        }
        .padding(.vertical, 4)
    }

    /// GitHub markdown as inline styling: headings lose their `#`s, list bullets become "•".
    static func formatted(_ body: String?) -> AttributedString? {
        guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("#") { text = "**" + text.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces) + "**" }
            if text.hasPrefix("- ") || text.hasPrefix("* ") { text = "• " + text.dropFirst(2) }
            // Drop HTML comments and images, common in release notes.
            if text.hasPrefix("<!--") || text.hasPrefix("![") { return "" }
            return text
        }
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? AttributedString(markdown: String(joined.prefix(4_000)), options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(joined)
    }
}
