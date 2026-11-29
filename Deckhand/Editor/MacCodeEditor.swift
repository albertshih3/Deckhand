#if os(macOS)
import AppKit
import SwiftUI
import DeckhandKit

/// The Mac code editor: an `NSTextView` with a line-number ruler that marks lines with
/// issues, auto-indent on Return, Tab = two spaces, Shift-Tab to outdent, and the find bar.
struct MacCodeTextViewRepresentable: NSViewRepresentable {
    @Binding var text: String
    let issues: [EditorIssue]
    let jump: EditorJump?
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        // TextKit 1: the ruler reads line fragments from the layout manager.
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let textView = MacCodeTextView(frame: .zero, textContainer: container)
        textView.string = text
        textView.delegate = context.coordinator
        textView.setAccessibilityLabel(accessibilityLabel)

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView

        let ruler = LineNumberRuler(textView: textView, scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        textView.ruler = ruler

        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MacCodeTextView else { return }
        context.coordinator.text = $text
        if textView.string != text {
            textView.string = text
            textView.ruler?.textDidChange()
        }
        let marks = Dictionary(issues.map { ($0.line, $0.severity) }, uniquingKeysWith: { $0 == .error ? $0 : $1 })
        if textView.ruler?.issueLines != marks {
            textView.ruler?.issueLines = marks
        }
        if let jump, jump != context.coordinator.lastJump {
            context.coordinator.lastJump = jump
            // The view may not be in a window yet on first appearance.
            DispatchQueue.main.async { textView.select(line: jump.line) }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var lastJump: EditorJump?
        weak var textView: MacCodeTextView?

        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? MacCodeTextView else { return }
            text.wrappedValue = textView.string
            textView.ruler?.textDidChange()
        }
    }
}

final class MacCodeTextView: NSTextView {
    weak var ruler: LineNumberRuler?

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure() {
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFindBar = true
        isIncrementalSearchingEnabled = true
        font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textColor = .textColor
        backgroundColor = .textBackgroundColor
        drawsBackground = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        isAutomaticLinkDetectionEnabled = false
        smartInsertDeleteEnabled = false
        textContainerInset = NSSize(width: 6, height: 10)
        minSize = .zero
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
    }

    private var selection: Range<Int> {
        let range = selectedRange()
        return range.location..<(range.location + range.length)
    }

    // MARK: Editing

    override func insertNewline(_ sender: Any?) {
        apply(EditorCommands.newline(string, selection: selection))
    }

    override func insertTab(_ sender: Any?) {
        let multiline = (string as NSString).substring(with: selectedRange()).contains("\n")
        apply(multiline ? EditorCommands.indent(string, selection: selection)
                        : EditorCommands.insert(EditorCommands.indentUnit, into: string, selection: selection))
    }

    override func insertBacktab(_ sender: Any?) {
        apply(EditorCommands.outdent(string, selection: selection))
    }

    /// Applies an edit as a minimal replacement, so it joins the undo stack.
    private func apply(_ edit: EditorCommands.Edit) {
        let old = Array(string.utf16)
        let new = Array(edit.text.utf16)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let replaced = NSRange(location: prefix, length: old.count - prefix - suffix)
        let insertion = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        if shouldChangeText(in: replaced, replacementString: insertion) {
            textStorage?.replaceCharacters(in: replaced, with: insertion)
            didChangeText()
        }
        setSelectedRange(NSRange(location: edit.selection.lowerBound, length: edit.selection.count))
        scrollRangeToVisible(selectedRange())
    }

    func select(line: Int) {
        let range = EditorCommands.range(ofLine: line, in: string)
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        window?.makeFirstResponder(self)
        setSelectedRange(nsRange)
        scrollRangeToVisible(nsRange)
    }
}

/// Line numbers for the visible text, with lines that have issues in red or orange.
final class LineNumberRuler: NSRulerView {
    private weak var textView: NSTextView?
    var issueLines: [Int: EditorIssue.Severity] = [:] {
        didSet { needsDisplay = true }
    }

    private let numberFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
    private let boldNumberFont = NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .bold)

    init(textView: NSTextView, scrollView: NSScrollView) {
        self.textView = textView
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        updateThickness()
        NotificationCenter.default.addObserver(self, selector: #selector(boundsDidChange),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        scrollView.contentView.postsBoundsChangedNotifications = true
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Only numbers and markers: no ruler border (it would run past the text area).
    override func draw(_ dirtyRect: NSRect) {
        drawHashMarksAndLabels(in: dirtyRect)
    }

    @objc private func boundsDidChange() { needsDisplay = true }

    func textDidChange() {
        updateThickness()
        needsDisplay = true
    }

    private var lineCount: Int {
        (textView?.string ?? "").utf16.reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
    }

    private func updateThickness() {
        let digits = max(2, String(lineCount).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: numberFont]).width
        let thickness = ceil(CGFloat(digits) * digitWidth + 20)
        if ruleThickness != thickness { ruleThickness = thickness }
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        // Like Xcode: the gutter shares the text's background.
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer else { return }
        let text = textView.string as NSString
        let visible = textView.visibleRect
        let glyphs = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let origin = textView.textContainerOrigin
        let bodyFont = textView.font ?? numberFont

        func draw(_ number: Int, fragment: NSRect) {
            let top = convert(NSPoint(x: 0, y: fragment.minY + origin.y), from: textView).y
            let severity = issueLines[number]
            let color: NSColor = switch severity {
            case .error: .systemRed
            case .warning: .systemOrange
            case nil: .tertiaryLabelColor
            }
            let font = severity == nil ? numberFont : boldNumberFont
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let label = "\(number)" as NSString
            let size = label.size(withAttributes: attributes)
            // Align baselines with the body text.
            let y = top + (bodyFont.ascender - font.ascender)
            label.draw(at: NSPoint(x: bounds.width - size.width - 10, y: y), withAttributes: attributes)
            if severity != nil {
                color.setFill()
                NSBezierPath(roundedRect: NSRect(x: 0, y: top, width: 3, height: fragment.height), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Number of the first visible line.
        var number = 1
        if characters.location > 0 {
            let prefix = text.substring(to: characters.location)
            number += prefix.utf16.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        }
        var index = characters.location
        while index < NSMaxRange(characters) {
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            draw(number, fragment: layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil))
            number += 1
            index = NSMaxRange(line)
        }
        // The empty line after a final newline (or in an empty file).
        if layoutManager.extraLineFragmentTextContainer != nil {
            draw(number, fragment: layoutManager.extraLineFragmentRect)
        }
    }
}
#endif
