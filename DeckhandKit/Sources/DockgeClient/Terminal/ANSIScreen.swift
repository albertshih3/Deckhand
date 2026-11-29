/// Renders raw PTY output (as Dockge streams it) into plain lines, applying the
/// cursor movement and erase sequences that progress bars use (e.g. `docker compose pull`).
///
/// Supports CR, LF, BS, TAB, CSI cursor movement (A B C D E F G H f), erase (K J),
/// save/restore cursor (ESC 7/8). Colours (SGR), OSC titles and private modes are dropped.
/// Escape sequences split across `feed` calls are handled.
public struct ANSIScreen: Sendable {
    /// Characters kept per line; the rest of a longer line is dropped. Also bounds cursor
    /// movement, so a hostile server can't make the screen allocate without limit.
    public static let maxColumns = 4_096
    /// Longest escape sequence buffered while waiting for its end; longer ones are discarded.
    static let maxPendingEscape = 4_096
    /// Largest numeric parameter honoured in a CSI sequence.
    static let maxParameter = 10_000

    /// Lines kept before the oldest are dropped.
    public let maxLines: Int
    /// Height used to interpret absolute positioning (`CSI H`) and screen erases.
    public let screenRows: Int

    private var rows: [[Unicode.Scalar]] = [[]]
    private var row = 0
    private var col = 0
    private var saved: (row: Int, col: Int) = (0, 0)
    private var pending: [Unicode.Scalar] = []

    public init(maxLines: Int = 5_000, screenRows: Int = 24) {
        self.maxLines = max(1, maxLines)
        self.screenRows = max(1, screenRows)
    }

    /// Rendered lines. A trailing empty line (after a final newline) is omitted.
    public var lines: [String] {
        var result = rows.map { String(String.UnicodeScalarView($0)) }
        if result.count > 1, result.last?.isEmpty == true { result.removeLast() }
        return result
    }

    public var text: String { lines.joined(separator: "\n") }

    /// The line being written (an index into `lines`), and whether it has text before the cursor.
    public var cursorLine: (index: Int, isPartial: Bool) { (row, col > 0) }

    public mutating func feed(_ chunk: String) {
        let input = pending + Array(chunk.unicodeScalars)
        pending = []
        var i = 0
        while i < input.count {
            let scalar = input[i]
            switch scalar {
            case "\u{1B}":
                guard let consumed = escape(input, from: i) else {
                    // Incomplete: wait for more, unless it's grown implausibly long (then drop it).
                    if input.count - i <= Self.maxPendingEscape { pending = Array(input[i...]) }
                    return
                }
                i += consumed
                continue
            case "\r": col = 0
            case "\n": lineFeed()
            case "\u{08}": col = max(0, col - 1)
            case "\t": col = (col / 8 + 1) * 8
            default:
                if scalar.value >= 0x20 && scalar.value != 0x7F { put(scalar) }
            }
            i += 1
        }
    }

    // MARK: Escape sequences

    /// Applies the escape sequence at `start`; returns its length, or nil if incomplete.
    private mutating func escape(_ input: [Unicode.Scalar], from start: Int) -> Int? {
        guard start + 1 < input.count else { return nil }
        switch input[start + 1] {
        case "[":
            var j = start + 2
            while j < input.count {
                let value = input[j].value
                if (0x40...0x7E).contains(value) {
                    csi(params: String(String.UnicodeScalarView(input[(start + 2)..<j])), final: input[j])
                    return j - start + 1
                }
                j += 1
            }
            return nil
        case "]":
            // OSC ... BEL or ST (ESC \)
            var j = start + 2
            while j < input.count {
                if input[j] == "\u{07}" { return j - start + 1 }
                if input[j] == "\u{1B}" {
                    guard j + 1 < input.count else { return nil }
                    if input[j + 1] == "\\" { return j - start + 2 }
                }
                j += 1
            }
            return nil
        case "(", ")", "*", "+", "#", "%":
            return start + 2 < input.count ? 3 : nil
        case "7":
            saved = (row, col)
            return 2
        case "8":
            (row, col) = saved
            ensureRow()
            return 2
        default:
            return 2
        }
    }

    private mutating func csi(params: String, final: Unicode.Scalar) {
        if params.hasPrefix("?") || params.hasPrefix(">") || params.hasPrefix("=") { return } // private modes
        let numbers = params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) }
        func arg(_ index: Int, default value: Int) -> Int {
            guard index < numbers.count, let number = numbers[index] else { return value }
            return min(max(0, number), Self.maxParameter)
        }
        let n = max(1, arg(0, default: 1))
        switch final {
        case "A": row = max(screenTop, row - n)
        case "B": moveDown(n)
        case "C": col = min(col + n, Self.maxColumns)
        case "D": col = max(0, col - n)
        case "E": moveDown(n); col = 0
        case "F": row = max(screenTop, row - n); col = 0
        case "G": col = min(n - 1, Self.maxColumns)
        case "H", "f":
            row = min(screenTop + max(1, arg(0, default: 1)) - 1, lowestRow)
            col = min(max(1, arg(1, default: 1)) - 1, Self.maxColumns)
            ensureRow()
            trim()
        case "K":
            ensureRow()
            switch arg(0, default: 0) {
            case 0: if col < rows[row].count { rows[row].removeSubrange(col...) }
            case 1:
                let end = min(col, rows[row].count - 1)
                if end >= 0 { for k in 0...end { rows[row][k] = " " } }
            default: rows[row] = []
            }
        case "J":
            ensureRow()
            switch arg(0, default: 0) {
            case 0:
                if col < rows[row].count { rows[row].removeSubrange(col...) }
                if row + 1 < rows.count { rows.removeSubrange((row + 1)...) }
            case 1: break
            default:
                let top = screenTop
                rows.removeSubrange(top...)
                rows.append([])
                row = top
                col = 0
            }
        default:
            break // SGR (m) and anything else: ignore
        }
    }

    // MARK: Writing

    private var screenTop: Int { max(0, rows.count - screenRows) }

    /// The lowest row the cursor may move to: one screen below the last written line.
    private var lowestRow: Int { rows.count - 1 + screenRows }

    private mutating func moveDown(_ n: Int) {
        row = min(row + n, lowestRow)
        ensureRow()
        trim()
    }

    private mutating func ensureRow() {
        while rows.count <= row { rows.append([]) }
    }

    private mutating func lineFeed() {
        row += 1
        col = 0
        ensureRow()
        trim()
    }

    private mutating func put(_ scalar: Unicode.Scalar) {
        guard col < Self.maxColumns else { return }
        ensureRow()
        if col > rows[row].count {
            rows[row].append(contentsOf: repeatElement(" ", count: col - rows[row].count))
        }
        if col < rows[row].count {
            rows[row][col] = scalar
        } else {
            rows[row].append(scalar)
        }
        col += 1
    }

    private mutating func trim() {
        let excess = rows.count - maxLines
        guard excess > 0 else { return }
        rows.removeFirst(excess)
        row = max(0, row - excess)
        saved.row = max(0, saved.row - excess)
    }
}
