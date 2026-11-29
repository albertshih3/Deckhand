import SwiftUI
import DeckhandKit

/// Asks the editor to select a line (and show the keyboard). A new `id` repeats the request.
struct EditorJump: Equatable {
    let line: Int
    let id = UUID()
}

/// Plain monospace code editor: line numbers, issue markers in the gutter, a keyboard
/// accessory row with YAML punctuation and indent/outdent, Tab = two spaces, and
/// auto-indent on Return. Syntax highlighting is planned for v1.x.
struct CodeEditor: View {
    @Binding var text: String
    var issues: [EditorIssue] = []
    var jump: EditorJump?
    var accessibilityLabel: String

    var body: some View {
        #if os(iOS)
        CodeTextViewRepresentable(text: $text, issues: issues, jump: jump, accessibilityLabel: accessibilityLabel)
        #else
        TextEditor(text: $text)
            .font(.body.monospaced())
            .autocorrectionDisabled()
            .accessibilityLabel(accessibilityLabel)
        #endif
    }
}

#if os(iOS)
import UIKit

private struct CodeTextViewRepresentable: UIViewRepresentable {
    @Binding var text: String
    let issues: [EditorIssue]
    let jump: EditorJump?
    let accessibilityLabel: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> CodeTextView {
        // TextKit 2 is the default for text views created without a text container. (The
        // `init(usingTextLayoutManager:)` factory bypasses a subclass's initialisers.)
        let view = CodeTextView(frame: .zero, textContainer: nil)
        view.delegate = context.coordinator
        view.text = text
        view.accessibilityLabel = accessibilityLabel
        view.inputAccessoryView = context.coordinator.makeAccessory(for: view)
        context.coordinator.textView = view
        return view
    }

    func updateUIView(_ view: CodeTextView, context: Context) {
        context.coordinator.text = $text
        if view.text != text { view.text = text }
        let marks = Dictionary(issues.map { ($0.line, $0.severity) }, uniquingKeysWith: { $0 == .error ? $0 : $1 })
        if view.gutter.issueLines != marks {
            view.gutter.issueLines = marks
            view.gutter.setNeedsDisplay()
        }
        if let jump, jump != context.coordinator.lastJump {
            context.coordinator.lastJump = jump
            view.select(line: jump.line)
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var lastJump: EditorJump?
        weak var textView: CodeTextView?

        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            (textView as? CodeTextView)?.gutter.setNeedsDisplay()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            (scrollView as? CodeTextView)?.setNeedsLayout()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String) -> Bool {
            guard let view = textView as? CodeTextView else { return true }
            switch replacement {
            case "\n":
                view.apply(EditorCommands.newline(view.text, selection: range.lowerBound..<range.upperBound))
                return false
            case "\t": // hardware Tab
                view.apply(EditorCommands.insert(EditorCommands.indentUnit, into: view.text, selection: range.lowerBound..<range.upperBound))
                return false
            default:
                return true
            }
        }

        func makeAccessory(for view: CodeTextView) -> UIView {
            let host = UIHostingController(rootView: KeyboardAccessoryRow { [weak view] key in
                view?.perform(key)
            })
            host.view.backgroundColor = .clear
            host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 56)
            host.view.autoresizingMask = [.flexibleWidth]
            host.sizingOptions = []
            return host.view
        }
    }
}

/// A key on the accessory row.
enum AccessoryKey: Hashable {
    case tab, indent, outdent, dismiss
    case insert(String)
}

private struct KeyboardAccessoryRow: View {
    let perform: (AccessoryKey) -> Void
    private let characters = [":", "-", "\"", "#", "{", "}", "[", "]", "$"]

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    key(.tab, label: "Tab", systemImage: "arrow.right.to.line")
                    key(.outdent, label: "Outdent", systemImage: "decrease.indent")
                    key(.indent, label: "Indent", systemImage: "increase.indent")
                    ForEach(characters, id: \.self) { character in
                        Button { perform(.insert(character)) } label: {
                            Text(character)
                                .font(.body.monospaced().weight(.medium))
                                .frame(minWidth: 22)
                        }
                        .accessibilityLabel(Self.spokenName(character))
                    }
                }
                .padding(.horizontal, 8)
                .buttonStyle(.glass)
            }
            .scrollIndicators(.hidden)
            Button { perform(.dismiss) } label: {
                Label("Hide Keyboard", systemImage: "keyboard.chevron.compact.down")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.glass)
            .padding(.trailing, 8)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
    }

    private func key(_ key: AccessoryKey, label: LocalizedStringKey, systemImage: String) -> some View {
        Button { perform(key) } label: {
            Label(label, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .frame(minWidth: 22)
        }
    }

    private static func spokenName(_ character: String) -> String {
        switch character {
        case ":": String(localized: "Colon")
        case "-": String(localized: "Hyphen")
        case "\"": String(localized: "Quote")
        case "#": String(localized: "Number Sign")
        case "{": String(localized: "Left Brace")
        case "}": String(localized: "Right Brace")
        case "[": String(localized: "Left Bracket")
        case "]": String(localized: "Right Bracket")
        case "$": String(localized: "Dollar Sign")
        default: character
        }
    }
}

/// `UITextView` (TextKit 2) with a line-number gutter.
final class CodeTextView: UITextView {
    let gutter = LineNumberGutter()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configure() {
        font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 15, weight: .regular))
        adjustsFontForContentSizeCategory = true
        backgroundColor = .systemBackground
        autocorrectionType = .no
        autocapitalizationType = .none
        spellCheckingType = .no
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        keyboardType = .asciiCapable
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        gutter.textView = self
        gutter.isUserInteractionEnabled = false
        gutter.isAccessibilityElement = false
        addSubview(gutter)
        updateInsets()
    }

    override var text: String! {
        didSet { updateInsets(); gutter.setNeedsDisplay() }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        updateInsets()
    }

    private var gutterWidth: CGFloat {
        let digits = max(2, String(max(1, lineCount)).count)
        let digitWidth = ("8" as NSString).size(withAttributes: [.font: gutter.font]).width
        return CGFloat(digits) * digitWidth + 22
    }

    private var lineCount: Int { text.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) } }

    private func updateInsets() {
        let inset = UIEdgeInsets(top: 12, left: gutterWidth + 6, bottom: 24, right: 12)
        if textContainerInset != inset { textContainerInset = inset }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateInsets()
        gutter.frame = CGRect(x: contentOffset.x, y: contentOffset.y, width: gutterWidth, height: bounds.height)
        bringSubviewToFront(gutter)
        gutter.setNeedsDisplay()
    }

    // MARK: Editing

    /// Applies an edit as a minimal replacement so it joins the undo stack.
    func apply(_ edit: EditorCommands.Edit) {
        let old = Array((text ?? "").utf16)
        let new = Array(edit.text.utf16)
        var prefix = 0
        while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < new.count - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let replaced = NSRange(location: prefix, length: old.count - prefix - suffix)
        let insertion = String(decoding: new[prefix..<(new.count - suffix)], as: UTF16.self)
        if let start = position(from: beginningOfDocument, offset: replaced.location),
           let end = position(from: start, offset: replaced.length),
           let range = textRange(from: start, to: end) {
            replace(range, withText: insertion)
        }
        selectedRange = NSRange(location: edit.selection.lowerBound, length: edit.selection.count)
        delegate?.textViewDidChange?(self)
    }

    func perform(_ key: AccessoryKey) {
        let selection = selectedRange.location..<(selectedRange.location + selectedRange.length)
        switch key {
        case .tab:
            let multiline = (text as NSString).substring(with: selectedRange).contains("\n")
            apply(multiline ? EditorCommands.indent(text, selection: selection)
                            : EditorCommands.insert(EditorCommands.indentUnit, into: text, selection: selection))
        case .indent: apply(EditorCommands.indent(text, selection: selection))
        case .outdent: apply(EditorCommands.outdent(text, selection: selection))
        case .insert(let string): insertText(string)
        case .dismiss: resignFirstResponder()
        }
        UIDevice.current.playInputClick()
    }

    func select(line: Int) {
        let range = EditorCommands.range(ofLine: line, in: text)
        let nsRange = NSRange(location: range.lowerBound, length: range.count)
        becomeFirstResponder()
        selectedRange = nsRange
        scrollRangeToVisible(nsRange)
    }
}

extension CodeTextView: UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

/// Draws line numbers for the visible text, marking lines with issues.
final class LineNumberGutter: UIView {
    weak var textView: UITextView?
    var issueLines: [Int: EditorIssue.Severity] = [:]
    var font: UIFont { UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .regular)) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ rect: CGRect) {
        guard let textView, let layoutManager = textView.textLayoutManager else { return }
        UIColor.secondarySystemBackground.setFill()
        UIRectFill(bounds)

        let inset = textView.textContainerInset
        let offset = textView.contentOffset.y
        let font = self.font
        let bodyFont = textView.font ?? font
        var number = 1
        var lastBottom: CGFloat = inset.top
        var lastFragment: NSTextLayoutFragment?

        func drawNumber(_ number: Int, lineTop: CGFloat) {
            let y = lineTop - offset
            guard y > -40, y < bounds.height + 40 else { return }
            let severity = issueLines[number]
            let color: UIColor = switch severity {
            case .error: .systemRed
            case .warning: .systemOrange
            case nil: .tertiaryLabel
            }
            let attributes: [NSAttributedString.Key: Any] = [
                .font: severity == nil ? font : UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .monospacedDigitSystemFont(ofSize: 12, weight: .bold)),
                .foregroundColor: color,
            ]
            let string = "\(number)" as NSString
            let size = string.size(withAttributes: attributes)
            // Align baselines with the body text's first line.
            let baselineOffset = bodyFont.ascender - font.ascender
            string.draw(at: CGPoint(x: bounds.width - size.width - 10, y: y + baselineOffset), withAttributes: attributes)
            if severity != nil {
                color.setFill()
                UIBezierPath(roundedRect: CGRect(x: 0, y: y, width: 3, height: bodyFont.lineHeight), cornerRadius: 1.5).fill()
            }
        }

        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            let top = frame.minY + inset.top
            if top - offset > self.bounds.height + 40 { return false }
            drawNumber(number, lineTop: top)
            lastBottom = frame.maxY + inset.top
            lastFragment = fragment
            number += 1
            return true
        }
        // The empty line after a final newline has no fragment of its own: it's an extra
        // line fragment at the end of the last paragraph.
        if textView.text.isEmpty || textView.text.hasSuffix("\n") {
            var top = textView.text.isEmpty ? inset.top : lastBottom
            if let lastFragment, lastFragment.textLineFragments.count > 1, let extra = lastFragment.textLineFragments.last {
                top = lastFragment.layoutFragmentFrame.minY + extra.typographicBounds.minY + inset.top
            }
            drawNumber(number, lineTop: top)
        }
    }
}
#endif
