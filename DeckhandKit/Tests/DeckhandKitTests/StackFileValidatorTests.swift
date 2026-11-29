import Testing
@testable import DeckhandKit

@Suite struct StackFileValidatorTests {
    @Test func starterTemplateIsValid() {
        #expect(StackFileValidator.validateCompose(StackTemplate.starterCompose).isEmpty)
        #expect(StackFileValidator.validateEnv(StackTemplate.starterEnv).isEmpty)
    }

    @Test func demoStylesComposeIsValid() {
        let yaml = """
        services:
          web:
            image: nginx:alpine
            ports:
              - "8080:80"
            environment:
              - TZ=${TZ}
          worker:
            build: ./worker
        volumes:
          data: {}
        """
        #expect(StackFileValidator.validateCompose(yaml) == [])
    }

    @Test func emptyFile() {
        let issues = StackFileValidator.validateCompose("  \n")
        #expect(issues.map(\.line) == [1])
        #expect(issues.first?.severity == .error)
    }

    @Test func syntaxErrorReportsItsLine() {
        let yaml = """
        services:
          web:
            image: nginx
           ports: [80
        """
        let issues = StackFileValidator.validateCompose(yaml)
        #expect(issues.count == 1)
        #expect(issues.first?.severity == .error)
        #expect((3...4).contains(issues.first?.line ?? 0))
    }

    @Test func tabIndentationIsExplained() {
        let yaml = "services:\n\tweb:\n    image: nginx\n"
        let issue = StackFileValidator.validateCompose(yaml).first
        #expect(issue?.line == 2)
        #expect(issue?.message.contains("tab") == true)
    }

    @Test func missingServices() {
        let issues = StackFileValidator.validateCompose("version: \"3\"\nvolumes:\n  data: {}\n")
        #expect(issues.map(\.line) == [1])
        #expect(issues.first?.message.contains("services") == true)
    }

    @Test func topLevelMustBeAMapping() {
        #expect(StackFileValidator.validateCompose("- web\n- db\n").first?.line == 1)
    }

    @Test func serviceNeedsAnImageOrBuild() {
        let yaml = """
        services:
          web:
            image: nginx
          worker:
            restart: always
        """
        let issues = StackFileValidator.validateCompose(yaml)
        #expect(issues.map(\.line) == [4])
        #expect(issues.first?.message.contains("worker") == true)
    }

    @Test func serviceMustBeAMapping() {
        let issues = StackFileValidator.validateCompose("services:\n  web: nginx\n")
        #expect(issues.map(\.line) == [2])
    }

    @Test func duplicateKeys() {
        let yaml = """
        services:
          web:
            image: nginx
          web:
            image: caddy
        """
        let issues = StackFileValidator.validateCompose(yaml)
        #expect(issues.contains { $0.line == 4 && $0.message.contains("web") })
    }

    // MARK: .env

    @Test func envAcceptsCommentsBlanksExportAndQuotes() {
        let env = """
        # Database
        DB_PASSWORD=change-me

        export TZ=Europe/Berlin
        EMPTY=
        QUOTED="a b c"
        """
        #expect(StackFileValidator.validateEnv(env).isEmpty)
    }

    @Test func envFlagsLinesWithoutEquals() {
        let issues = StackFileValidator.validateEnv("A=1\nNOT A VARIABLE\nB=2\n")
        #expect(issues.map(\.line) == [2])
        #expect(issues.first?.severity == .error)
    }

    @Test func envFlagsInvalidNames() {
        let issues = StackFileValidator.validateEnv("1ABC=x\nGOOD_ONE=y\nBAD-NAME=z\n")
        #expect(issues.map(\.line) == [1, 3])
    }

    @Test func envWarnsAboutDuplicates() {
        let issues = StackFileValidator.validateEnv("A=1\nA=2\n")
        #expect(issues.map(\.line) == [2])
        #expect(issues.first?.severity == .warning)
    }
}

@Suite struct EditorCommandsTests {
    /// Text with "|" marking the caret, or "[" "]" marking a selection.
    func parse(_ marked: String) -> (String, Range<Int>) {
        var text = ""
        var start = 0
        var end: Int?
        for character in marked {
            switch character {
            case "|": start = text.utf16.count; end = start
            case "[": start = text.utf16.count
            case "]": end = text.utf16.count
            default: text.append(character)
            }
        }
        return (text, start..<(end ?? start))
    }

    func render(_ edit: EditorCommands.Edit) -> String {
        var utf16 = Array(edit.text.utf16)
        let range = edit.selection
        if range.isEmpty {
            utf16.insert(contentsOf: "|".utf16, at: range.lowerBound)
        } else {
            utf16.insert(contentsOf: "]".utf16, at: range.upperBound)
            utf16.insert(contentsOf: "[".utf16, at: range.lowerBound)
        }
        return String(decoding: utf16, as: UTF16.self)
    }

    @Test func indentCurrentLine() {
        let (text, selection) = parse("services:\nweb|:\n")
        #expect(render(EditorCommands.indent(text, selection: selection)) == "services:\n  web|:\n")
    }

    @Test func indentSelectedLines() {
        let (text, selection) = parse("[a: 1\nb: 2]\nc: 3")
        #expect(render(EditorCommands.indent(text, selection: selection)) == "[  a: 1\n  b: 2]\nc: 3")
    }

    @Test func outdentRemovesUpToTwoSpaces() {
        let (text, selection) = parse("    im|age: x\n x\n")
        #expect(render(EditorCommands.outdent(text, selection: selection)) == "  im|age: x\n x\n")
        let (text2, selection2) = parse("[ a\n    b]")
        #expect(render(EditorCommands.outdent(text2, selection: selection2)) == "[a\n  b]")
    }

    @Test func outdentAtColumnZeroDoesNothing() {
        let (text, selection) = parse("a|bc")
        #expect(render(EditorCommands.outdent(text, selection: selection)) == "a|bc")
    }

    @Test func newlineKeepsIndentation() {
        let (text, selection) = parse("services:\n  web:\n    image: nginx|")
        #expect(render(EditorCommands.newline(text, selection: selection)) == "services:\n  web:\n    image: nginx\n    |")
    }

    @Test func newlineAfterColonIndentsMore() {
        let (text, selection) = parse("services:\n  web:|")
        #expect(render(EditorCommands.newline(text, selection: selection)) == "services:\n  web:\n    |")
    }

    @Test func newlineInListContinuesAtItemIndent() {
        let (text, selection) = parse("    ports:\n      - \"80:80\"|")
        #expect(render(EditorCommands.newline(text, selection: selection)) == "    ports:\n      - \"80:80\"\n      |")
    }

    @Test func tabInsertsTwoSpaces() {
        let (text, selection) = parse("a|b")
        #expect(render(EditorCommands.insert("  ", into: text, selection: selection)) == "a  |b")
    }

    @Test func lineRangeForJumpingToIssues() {
        let text = "one\ntwo\nthree"
        #expect(EditorCommands.range(ofLine: 2, in: text) == 4..<7)
        #expect(EditorCommands.range(ofLine: 3, in: text) == 8..<13)
        #expect(EditorCommands.range(ofLine: 9, in: text) == 13..<13)
    }

    @Test func lineNumberAtOffset() {
        #expect(EditorCommands.line(at: 0, in: "a\nb\nc") == 1)
        #expect(EditorCommands.line(at: 2, in: "a\nb\nc") == 2)
        #expect(EditorCommands.line(at: 5, in: "a\nb\nc") == 3)
    }
}
