import Testing
@testable import DockgeClient

@Suite struct ANSIScreenTests {
    func render(_ chunks: String...) -> [String] {
        var screen = ANSIScreen()
        for chunk in chunks { screen.feed(chunk) }
        return screen.lines
    }

    @Test func plainLines() {
        #expect(render("hello\r\nworld\r\n") == ["hello", "world"])
    }

    @Test func carriageReturnOverwrites() {
        #expect(render("50%\r100%\n") == ["100%"])
    }

    @Test func stripsColours() {
        #expect(render("\u{1B}[32mgreen\u{1B}[0m text\n") == ["green text"])
    }

    @Test func composeStyleProgressRedraw() {
        // Two progress lines, then the cursor moves up two lines and redraws both.
        let output = render(
            " ⠋ web Pulling\n ⠋ db Pulling\n",
            "\u{1B}[2A\u{1B}[2K ✔ web Pulled\n\u{1B}[2K ✔ db Pulled\n"
        )
        #expect(output == [" ✔ web Pulled", " ✔ db Pulled"])
    }

    @Test func escapeSplitAcrossChunks() {
        #expect(render("abc\u{1B}[", "2Dx\n") == ["axc"])
    }

    @Test func eraseToEndOfLine() {
        #expect(render("hello world\r\u{1B}[6C\u{1B}[K\n") == ["hello "])
    }

    @Test func ignoresPrivateModesAndOSC() {
        #expect(render("\u{1B}[?25l\u{1B}]0;title\u{07}ok\u{1B}[?25h\n") == ["ok"])
    }

    @Test func backspaceAndTab() {
        #expect(render("ab\u{08}c\tx\n") == ["ac      x"])
    }

    @Test func cursorForwardPadsWithSpaces() {
        #expect(render("a\u{1B}[3Cb\n") == ["a   b"])
    }

    @Test func saveAndRestoreCursor() {
        #expect(render("\u{1B}7line1\nline2\u{1B}8X\n") == ["Xine1", "line2"])
    }

    @Test func dropsOldestLinesBeyondLimit() {
        var screen = ANSIScreen(maxLines: 3)
        for i in 1...5 { screen.feed("line\(i)\n") }
        #expect(screen.lines == ["line4", "line5"])
    }

    @Test func cursorUpDoesNotEscapeHistory() {
        #expect(render("a\n\u{1B}[10Ab\n") == ["b"])
    }
}
