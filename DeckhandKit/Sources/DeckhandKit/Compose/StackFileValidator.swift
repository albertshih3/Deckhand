import Foundation
import Yams

/// A problem in a compose file or `.env`, at a 1-based line.
public struct EditorIssue: Sendable, Hashable, Identifiable {
    public enum Severity: Sendable, Hashable { case error, warning }

    public var line: Int
    public var column: Int?
    public var message: String
    public var severity: Severity

    public var id: String { "\(line):\(column ?? 0):\(message)" }

    public init(line: Int, column: Int? = nil, message: String, severity: Severity = .error) {
        self.line = max(1, line)
        self.column = column
        self.message = message
        self.severity = severity
    }

    static func error(_ line: Int, _ message: String, column: Int? = nil) -> EditorIssue {
        EditorIssue(line: line, column: column, message: message)
    }
}

/// Checks a stack's files before they're sent to Dockge (decision D20: Yams/libyaml),
/// so problems show at their line instead of as Dockge's one-line save error.
public enum StackFileValidator {
    // MARK: compose.yaml

    public static func validateCompose(_ yaml: String) -> [EditorIssue] {
        if yaml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return [.error(1, String(localized: "The compose file is empty. Add a services: section."))]
        }

        // libyaml's message for tabs ("found character that cannot start any token") is cryptic.
        let lines = yaml.split(separator: "\n", omittingEmptySubsequences: false)
        let tabbed = lines.enumerated().compactMap { index, line -> EditorIssue? in
            let indentation = line.prefix { $0 == " " || $0 == "\t" }
            guard indentation.contains("\t"), indentation.count < line.count else { return nil }
            return .error(index + 1, String(localized: "Indent with spaces: YAML doesn't allow tabs."))
        }
        if !tabbed.isEmpty { return tabbed }

        let root: Node?
        do {
            root = try Yams.compose(yaml: yaml)
        } catch let error as YamlError {
            return [issue(for: error, yaml: yaml)]
        } catch {
            return [.error(1, error.localizedDescription)]
        }

        guard let root, let mapping = root.mapping else {
            return [.error(root?.mark?.line ?? 1, String(localized: "A compose file is a set of keys such as services:, not a list or a single value."))]
        }
        guard let services = mapping.first(where: { $0.key.string == "services" }) else {
            return [.error(1, String(localized: "Add a services: section listing the stack's containers."))]
        }
        guard let serviceMap = services.value.mapping else {
            if services.value.null != nil {
                return [.error(services.key.mark?.line ?? 1, String(localized: "Add at least one service under services:"))]
            }
            return [.error(services.key.mark?.line ?? 1, String(localized: "services: must list each service by name."))]
        }

        var issues: [EditorIssue] = []
        if serviceMap.count == 0 {
            issues.append(.error(services.key.mark?.line ?? 1, String(localized: "Add at least one service under services:")))
        }
        for (key, value) in serviceMap {
            let name = key.string ?? "?"
            let line = key.mark?.line ?? 1
            guard let service = value.mapping else {
                issues.append(.error(line, String(localized: "Service “\(name)” needs settings such as image, indented below its name")))
                continue
            }
            if !service.contains(where: { $0.key.string == "image" || $0.key.string == "build" }) {
                issues.append(.error(line, String(localized: "Service “\(name)” needs an image or a build setting")))
            }
        }
        return issues
    }

    private static func issue(for error: YamlError, yaml: String) -> EditorIssue {
        switch error {
        case let .scanner(_, problem, mark, _), let .parser(_, problem, mark, _), let .composer(_, problem, mark, _):
            return .error(mark.line, friendly(problem), column: mark.column)
        case let .duplicatedKeysInMapping(duplicates, context):
            let name = duplicates.first ?? ""
            let line = secondOccurrence(ofKey: name, in: yaml) ?? context.mark.line
            return .error(line, String(localized: "“\(name)” appears more than once here."))
        case let .reader(problem, _, _, _):
            return .error(1, friendly(problem))
        default:
            return .error(1, String(describing: error))
        }
    }

    /// libyaml's wording, made a little friendlier and capitalised.
    private static func friendly(_ problem: String) -> String {
        switch problem {
        case "mapping values are not allowed in this context":
            String(localized: "Unexpected “:”. Check the indentation, or quote values that contain a colon.")
        case "did not find expected key":
            String(localized: "Expected a key here. Check the indentation of this line.")
        case "did not find expected '-' indicator":
            String(localized: "Expected a list item (“- ”). Check the indentation of this line.")
        case "found unexpected end of stream":
            String(localized: "The file ends early: a quote or bracket isn't closed.")
        case "found character that cannot start any token":
            String(localized: "This character can't start a value here. Quote the value.")
        default:
            problem.prefix(1).uppercased() + problem.dropFirst() + "."
        }
    }

    private static func secondOccurrence(ofKey key: String, in yaml: String) -> Int? {
        var seen = 0
        for (index, line) in yaml.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let trimmed = line.drop { $0 == " " }
            if trimmed.hasPrefix(key + ":") || trimmed.hasPrefix("\"\(key)\":") {
                seen += 1
                if seen == 2 { return index + 1 }
            }
        }
        return nil
    }

    // MARK: .env

    /// Lines are `KEY=value`, `export KEY=value`, comments or blank, like `docker compose` reads them.
    public static func validateEnv(_ env: String) -> [EditorIssue] {
        var issues: [EditorIssue] = []
        var seen: Set<String> = []
        for (index, raw) in env.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            var assignment = Substring(line)
            if assignment.hasPrefix("export ") { assignment = assignment.dropFirst(7).drop { $0 == " " } }
            guard let equals = assignment.firstIndex(of: "=") else {
                issues.append(.error(index + 1, String(localized: "Each line needs the form NAME=value.")))
                continue
            }
            let name = assignment[..<equals].trimmingCharacters(in: .whitespaces)
            guard isValidVariableName(name) else {
                issues.append(.error(index + 1, String(localized: "“\(name)” isn't a valid name. Use letters, digits and _, not starting with a digit.")))
                continue
            }
            if !seen.insert(name).inserted {
                issues.append(EditorIssue(line: index + 1, message: String(localized: "\(name) is set more than once; the last value wins."), severity: .warning))
            }
        }
        return issues
    }

    static func isValidVariableName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, !("0"..."9").contains(first) else { return false }
        return name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || $0 == "_" || $0 == "." }
    }
}

/// What a new stack starts with.
public enum StackTemplate {
    public static let starterCompose = """
    services:
      app:
        image: nginx:alpine
        restart: unless-stopped
        ports:
          - "8080:80"

    """

    public static let starterEnv = """
    # Variables for compose.yaml, e.g. TZ=Europe/Berlin

    """
}

/// Text edits for the code editor, on UTF-16 offsets (what `UITextView` / `NSRange` use).
public enum EditorCommands {
    public struct Edit: Sendable, Equatable {
        public var text: String
        public var selection: Range<Int>

        public init(text: String, selection: Range<Int>) {
            self.text = text
            self.selection = selection
        }
    }

    public static let indentUnit = "  "

    /// Replaces the selection with `string`; the caret ends after it.
    public static func insert(_ string: String, into text: String, selection: Range<Int>) -> Edit {
        var units = Array(text.utf16)
        let range = clamp(selection, units.count)
        let inserted = Array(string.utf16)
        units.replaceSubrange(range, with: inserted)
        let caret = range.lowerBound + inserted.count
        return Edit(text: String(decoding: units, as: UTF16.self), selection: caret..<caret)
    }

    /// Adds two spaces at the start of every line the selection touches.
    public static func indent(_ text: String, selection: Range<Int>) -> Edit {
        var units = Array(text.utf16)
        let range = clamp(selection, units.count)
        let starts = lineStarts(units, covering: range)
        let unit = Array(indentUnit.utf16)
        for start in starts.reversed() { units.insert(contentsOf: unit, at: start) }
        let first = starts.first ?? 0
        let lower = range.lowerBound + ((range.lowerBound > first || range.isEmpty) ? unit.count : 0)
        let upper = range.isEmpty ? lower : range.upperBound + unit.count * starts.count
        return Edit(text: String(decoding: units, as: UTF16.self), selection: lower..<upper)
    }

    /// Removes up to two leading spaces from every line the selection touches.
    public static func outdent(_ text: String, selection: Range<Int>) -> Edit {
        var units = Array(text.utf16)
        let range = clamp(selection, units.count)
        let starts = lineStarts(units, covering: range)
        var lower = range.lowerBound
        var upper = range.upperBound
        for start in starts.reversed() {
            var count = 0
            while count < indentUnit.utf16.count, start + count < units.count, units[start + count] == 0x20 { count += 1 }
            guard count > 0 else { continue }
            units.removeSubrange(start..<(start + count))
            lower -= min(count, max(0, lower - start))
            upper -= min(count, max(0, upper - start))
        }
        return Edit(text: String(decoding: units, as: UTF16.self), selection: lower..<max(lower, upper))
    }

    /// Return: keeps the line's indentation, and indents one more level after a trailing `:`.
    public static func newline(_ text: String, selection: Range<Int>) -> Edit {
        let units = Array(text.utf16)
        let range = clamp(selection, units.count)
        let start = lineStart(units, at: range.lowerBound)
        var indent = 0
        while start + indent < range.lowerBound, units[start + indent] == 0x20 { indent += 1 }
        var end = range.lowerBound
        while end > start, units[end - 1] == 0x20 { end -= 1 }
        if end > start, units[end - 1] == 0x3A { indent += indentUnit.utf16.count } // ":"
        return insert("\n" + String(repeating: " ", count: indent), into: text, selection: range)
    }

    /// The UTF-16 range of a 1-based line (without its newline); past the end → an empty range at the end.
    public static func range(ofLine line: Int, in text: String) -> Range<Int> {
        let units = Array(text.utf16)
        var current = 1
        var start = 0
        while current < line {
            guard let newline = units[start...].firstIndex(of: 0x0A) else { return units.count..<units.count }
            start = newline + 1
            current += 1
        }
        let end = units[start...].firstIndex(of: 0x0A) ?? units.count
        return start..<end
    }

    /// The 1-based line containing a UTF-16 offset.
    public static func line(at offset: Int, in text: String) -> Int {
        text.utf16.prefix(max(0, offset)).reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
    }

    // MARK: Helpers

    private static func clamp(_ range: Range<Int>, _ count: Int) -> Range<Int> {
        let lower = min(max(0, range.lowerBound), count)
        return lower..<min(max(lower, range.upperBound), count)
    }

    private static func lineStart(_ units: [UInt16], at offset: Int) -> Int {
        var index = offset
        while index > 0, units[index - 1] != 0x0A { index -= 1 }
        return index
    }

    /// Starts of the lines a selection touches (a selection ending at a line start excludes that line).
    private static func lineStarts(_ units: [UInt16], covering range: Range<Int>) -> [Int] {
        var starts = [lineStart(units, at: range.lowerBound)]
        var index = starts[0]
        let last = range.isEmpty ? range.lowerBound : max(range.lowerBound, range.upperBound - 1)
        while let newline = units[index...].firstIndex(of: 0x0A), newline < last {
            index = newline + 1
            starts.append(index)
        }
        return starts
    }
}
