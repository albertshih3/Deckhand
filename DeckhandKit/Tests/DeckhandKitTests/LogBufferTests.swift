import Testing
@testable import DeckhandKit

@Suite struct LogBufferTests {
    @Test func splitsSourcesAndStripsColors() {
        var buffer = LogBuffer()
        buffer.append("\u{1B}[36mweb-1  |\u{1B}[0m GET / 200\r\ndb-1    | ready\n")
        #expect(buffer.lines.map(\.source) == ["web-1", "db-1"])
        #expect(buffer.lines.map(\.message) == ["GET / 200", "ready"])
        #expect(buffer.sources == ["web-1", "db-1"])
    }

    @Test func holdsPartialLinesUntilComplete() {
        var buffer = LogBuffer()
        buffer.append("web-1  | hel")
        #expect(buffer.lines.isEmpty)
        buffer.append("lo\nweb-1  | next")
        #expect(buffer.lines.map(\.message) == ["hello"])
    }

    @Test func keepsLinesWithoutPrefixAndSkipsBlank() {
        var buffer = LogBuffer()
        buffer.append("Attaching to web-1\n\n   \nplain | with spaces before bar\n")
        #expect(buffer.lines.map(\.source) == [nil, "plain"])
        #expect(buffer.lines[0].message == "Attaching to web-1")
    }

    @Test func dropsOldestButKeepsStableIDs() {
        var buffer = LogBuffer(maxLines: 2)
        buffer.append("a\nb\nc\n")
        #expect(buffer.lines.map(\.message) == ["b", "c"])
        #expect(buffer.lines.map(\.id) == [1, 2])
    }
}
