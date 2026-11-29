import Foundation
import DockgeClient

/// One line of `docker compose logs` output.
public struct LogLine: Identifiable, Hashable, Sendable {
    /// Monotonic, so identity stays stable when old lines are dropped.
    public let id: Int
    /// The container prefix (`web-1` in `web-1  | message`), when present.
    public let source: String?
    public let message: String

    public var text: String { source.map { "\($0) | \(message)" } ?? message }
}

/// Accumulates streamed log chunks into clean lines: ANSI codes stripped, partial
/// lines held until complete, oldest lines dropped past `maxLines`.
public struct LogBuffer: Sendable {
    /// Longest line kept. A line that grows past this without a newline is emitted as is,
    /// so a server streaming one endless line can't grow memory without bound.
    public static let maxPartialLength = 64 * 1024

    public let maxLines: Int
    public private(set) var lines: [LogLine] = []
    private var nextID = 0
    private var partial = ""

    public init(maxLines: Int = 5_000) {
        self.maxLines = max(1, maxLines)
    }

    /// Distinct sources in order of first appearance.
    public var sources: [String] {
        var seen = Set<String>()
        return lines.compactMap(\.source).filter { seen.insert($0).inserted }
    }

    public mutating func append(_ chunk: String) {
        // "\r\n" is a single Character in Swift, so normalize before splitting on "\n".
        let text = (partial + chunk).replacingOccurrences(of: "\r\n", with: "\n")
        var pieces = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        partial = pieces.removeLast()
        for piece in pieces { add(piece) }
        if partial.utf8.count > Self.maxPartialLength {
            add(partial)
            partial = ""
        }
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
    }

    /// Characters held for an unfinished line.
    var pendingLength: Int { partial.utf8.count }

    public mutating func removeAll() {
        lines = []
        partial = ""
    }

    private mutating func add(_ raw: String) {
        var screen = ANSIScreen(maxLines: 8)
        screen.feed(raw.utf8.count > Self.maxPartialLength ? String(raw.prefix(Self.maxPartialLength)) : raw)
        let plain = screen.lines.last ?? ""
        guard !plain.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let (source, message) = Self.split(plain)
        lines.append(LogLine(id: nextID, source: source, message: message))
        nextID += 1
    }

    /// `web-1  | message` → (`web-1`, `message`).
    static func split(_ line: String) -> (String?, String) {
        guard let bar = line.range(of: " | ") ?? line.range(of: " |") else { return (nil, line) }
        let prefix = line[..<bar.lowerBound].trimmingCharacters(in: .whitespaces)
        guard !prefix.isEmpty, !prefix.contains(" "), prefix.count <= 64 else { return (nil, line) }
        return (prefix, String(line[bar.upperBound...]))
    }
}
