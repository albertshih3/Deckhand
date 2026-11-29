import Foundation

/// Structured progress for a running compose action, parsed from the output
/// Dockge streams for it (`docker compose pull`, `up`, `stop`, `restart`, `down`).
///
/// Dockge runs compose in a PTY, so the output is fed through ``ANSIScreen`` first:
/// compose redraws its "[+] Pulling 2/4" block in place with cursor-up sequences, and
/// the rendered screen holds the latest state of every line. Both the TTY layout and
/// compose's plain (`--progress plain`) layout are understood.
public struct ComposeProgress: Sendable, Hashable {
    public enum Phase: String, Sendable, Hashable, CaseIterable {
        /// No recognisable compose output yet.
        case waiting
        /// Resolving or pulling images; ``completed``/``total`` count images.
        case pulling
        /// Image layers downloading; ``downloadFraction`` holds the percentage.
        case downloading
        /// Layers downloaded and being extracted.
        case extracting
        case creating
        case recreating
        case starting
        case stopping
        case restarting
        case removing
    }

    public var phase: Phase
    /// Finished items in the current phase (images while pulling, resources otherwise).
    public var completed: Int
    /// Items in the current phase (0 when unknown).
    public var total: Int
    /// Containers the current (non-pull) step touches.
    public var containers: Int
    /// Download progress across the layers seen so far, while ``phase`` is `.downloading`.
    public var downloadFraction: Double?
    /// Overall progress of the action, 0...1, weighted across its steps.
    public var fraction: Double

    public init(phase: Phase = .waiting, completed: Int = 0, total: Int = 0, containers: Int = 0,
                downloadFraction: Double? = nil, fraction: Double = 0) {
        self.phase = phase
        self.completed = completed
        self.total = total
        self.containers = containers
        self.downloadFraction = downloadFraction
        self.fraction = fraction
    }

    /// What the action is expected to run, which decides how its steps are weighted.
    public enum Plan: Sendable, Equatable {
        /// `compose pull` only (updating a stack that isn't running).
        case pull
        /// `compose pull`, then `up` (updating a running stack): pull ≈ 80%, up ≈ 20%.
        case pullThenApply
        /// A single compose command (start, stop, restart, down, deploy). If it pulls
        /// images first (deploy, or start with missing images), pull and apply share it.
        case apply
    }
}

/// Feeds raw PTY output and keeps both the rendered text and the parsed ``ComposeProgress``.
public struct ComposeProgressTracker: Sendable {
    public let plan: ComposeProgress.Plan
    public private(set) var screen: ANSIScreen
    public private(set) var progress = ComposeProgress()
    private var isDrawingFrame = false
    private var escapeTail = ""

    public init(plan: ComposeProgress.Plan, maxLines: Int = 2_000) {
        self.plan = plan
        self.screen = ANSIScreen(maxLines: maxLines)
    }

    /// The rendered output so far.
    public var text: String { screen.text }

    public mutating func feed(_ chunk: String) {
        screen.feed(chunk)
        // Compose hides the cursor while it redraws a frame and shows it when done; halfway
        // through a redraw the screen mixes old and new lines, so wait for the frame to end.
        let probe = escapeTail + chunk
        escapeTail = String(probe.suffix(5))
        let hide = probe.range(of: "\u{1B}[?25l", options: .backwards)?.lowerBound
        let show = probe.range(of: "\u{1B}[?25h", options: .backwards)?.lowerBound
        switch (hide, show) {
        case let (hide?, show?): isDrawingFrame = hide > show
        case (_?, nil): isDrawingFrame = true
        case (nil, _?): isDrawingFrame = false
        case (nil, nil): break
        }
        guard !isDrawingFrame else { return }

        // A line the cursor is still writing may be cut mid-word ("10MB/4" of "10MB/40MB").
        var lines = screen.lines
        let cursor = screen.cursorLine
        if cursor.isPartial, lines.indices.contains(cursor.index) { lines.remove(at: cursor.index) }
        var next = ComposeOutput(lines: lines).progress(plan: plan)
        // Totals can grow as compose discovers work; never let the bar go backwards.
        next.fraction = max(progress.fraction, next.fraction)
        progress = next
    }
}

/// One parse of the rendered compose output.
struct ComposeOutput {
    struct Header {
        var verb: String
        var done: Int
        var total: Int
    }

    struct Bytes {
        var current: Double
        var total: Double
    }

    struct Entry {
        var name: String
        var status: String
        var bytes: Bytes?
    }

    struct Image {
        var entry: Entry
        var layers: [String: Entry] = [:]
        var layerOrder: [String] = []
    }

    var pullHeader: Header?
    var applyHeader: Header?
    var images: [String: Image] = [:]
    var imageOrder: [String] = []
    /// Containers, networks and volumes.
    var resources: [String: (kind: String, entry: Entry)] = [:]
    var resourceOrder: [String] = []

    init(lines: [String]) {
        var currentImage: String?
        for line in lines {
            if let header = Self.header(line) {
                if header.verb == "Pulling" { pullHeader = header } else if header.verb != "Building" { applyHeader = header }
                continue
            }
            guard let (kind, entry) = Self.entry(line) else { continue }
            switch kind {
            case "Container", "Network", "Volume":
                if resources[kind + entry.name] == nil { resourceOrder.append(kind + entry.name) }
                resources[kind + entry.name] = (kind, entry)
            case "Layer":
                // Layers belong to the image listed above them; plain output may omit it.
                let owner = currentImage ?? ""
                if images[owner] == nil {
                    images[owner] = Image(entry: Entry(name: owner, status: "Pulling"))
                    imageOrder.append(owner)
                }
                if images[owner]?.layers[entry.name] == nil { images[owner]?.layerOrder.append(entry.name) }
                images[owner]?.layers[entry.name] = entry
            default: // an image / service being pulled
                guard Self.pullStatuses.contains(entry.status.firstWord) else { continue }
                if images[entry.name] == nil {
                    images[entry.name] = Image(entry: entry)
                    imageOrder.append(entry.name)
                } else {
                    images[entry.name]?.entry = entry
                }
                currentImage = entry.name
            }
        }
    }

    // MARK: Progress

    func progress(plan: ComposeProgress.Plan) -> ComposeProgress {
        let pulled = pullState
        let applied = applyState

        let fraction: Double
        switch plan {
        case .pull:
            fraction = pulled?.fraction ?? 0
        case .pullThenApply:
            fraction = 0.8 * (pulled?.fraction ?? 0) + 0.2 * (applied?.fraction ?? 0)
        case .apply:
            if let pulled {
                fraction = 0.5 * pulled.fraction + 0.5 * (applied?.fraction ?? 0)
            } else {
                fraction = applied?.fraction ?? 0
            }
        }

        var result = applied?.progress ?? pulled?.progress ?? ComposeProgress()
        result.fraction = min(1, max(0, fraction))
        return result
    }

    private var pullState: (progress: ComposeProgress, fraction: Double)? {
        guard pullHeader != nil || !images.isEmpty else { return nil }
        let doneCount = imageOrder.filter { Self.isPullDone(images[$0]!.entry.status) }.count
        let total = max(pullHeader?.total ?? 0, imageOrder.filter { !$0.isEmpty }.count, doneCount)
        let done = min(total, max(pullHeader?.done ?? 0, doneCount))

        var sum = 0.0
        var layerFractions: [Double] = []
        var downloading = false
        var extracting = false
        for name in imageOrder {
            let image = images[name]!
            let layers = image.layerOrder.map { image.layers[$0]! }
            for layer in layers {
                if layer.status.hasPrefix("Downloading") { downloading = true }
                if layer.status.hasPrefix("Extracting") { extracting = true }
                layerFractions.append(Self.layerFraction(layer))
            }
            if Self.isPullDone(image.entry.status) {
                sum += 1
            } else if !layers.isEmpty {
                sum += layers.map(Self.layerFraction).reduce(0, +) / Double(layers.count)
            } else if let bytes = image.entry.bytes, bytes.total > 0 {
                sum += min(1, bytes.current / bytes.total) * 0.85
                downloading = true
            }
        }
        let fraction = total > 0 ? min(1, sum / Double(total)) : 0

        var progress = ComposeProgress(phase: .pulling, completed: done, total: total)
        if done < total || total == 0 {
            if downloading {
                progress.phase = .downloading
                let download = layerFractions.isEmpty
                    ? fraction
                    : layerFractions.map { min(1, $0 / 0.85) }.reduce(0, +) / Double(layerFractions.count)
                progress.downloadFraction = min(1, download)
            } else if extracting {
                progress.phase = .extracting
            }
        }
        return (progress, fraction)
    }

    private var applyState: (progress: ComposeProgress, fraction: Double)? {
        guard applyHeader != nil || !resources.isEmpty else { return nil }
        let entries = resourceOrder.map { resources[$0]! }
        let doneCount = entries.filter { Self.isApplyDone($0.entry.status) }.count
        let total = max(applyHeader?.total ?? 0, entries.count)
        // Compose's own count is authoritative ("Recreated" is followed by "Starting").
        let done = min(total, applyHeader?.done ?? doneCount)
        let containers = entries.filter { $0.kind == "Container" }.count

        // The phase of the first item still in progress, else of the last one finished.
        let active = entries.first { !Self.isApplyDone($0.entry.status) }
        let phase = (active ?? entries.last).map { Self.applyPhase($0.entry.status) }
            ?? Self.applyPhase(verb: applyHeader?.verb ?? "")

        let progress = ComposeProgress(phase: phase, completed: done, total: total, containers: containers)
        return (progress, total > 0 ? Double(done) / Double(total) : 0)
    }

    // MARK: Statuses

    static let pullStatuses: Set<String> = ["Pulling", "Pulled", "Skipped", "Waiting", "Downloading", "Extracting", "Interrupted", "Error"]

    static func isPullDone(_ status: String) -> Bool {
        let word = status.firstWord
        return word == "Pulled" || word == "Skipped" || word == "Error"
    }

    static func isApplyDone(_ status: String) -> Bool {
        ["Created", "Recreated", "Started", "Healthy", "Running", "Stopped", "Restarted", "Removed", "Killed", "Exited", "Error"]
            .contains(status.firstWord)
    }

    /// 0...1 for one layer: downloading is ~85%, extracting the rest.
    static func layerFraction(_ layer: Entry) -> Double {
        let status = layer.status
        if status.hasPrefix("Pull complete") || status.hasPrefix("Already exists") { return 1 }
        if status.hasPrefix("Extracting") {
            if let bytes = layer.bytes, bytes.total > 0 { return 0.85 + 0.15 * min(1, bytes.current / bytes.total) }
            return 0.9
        }
        if status.hasPrefix("Download complete") || status.hasPrefix("Verifying Checksum") { return 0.85 }
        if status.hasPrefix("Downloading") {
            if let bytes = layer.bytes, bytes.total > 0 { return 0.85 * min(1, bytes.current / bytes.total) }
            return 0.05
        }
        return 0
    }

    static func applyPhase(_ status: String) -> ComposeProgress.Phase {
        switch status.firstWord {
        case "Recreate", "Recreated", "Recreating": .recreating
        case "Creating", "Created": .creating
        case "Stopping", "Stopped", "Killing", "Killed": .stopping
        case "Restarting", "Restarted": .restarting
        case "Removing", "Removed": .removing
        default: .starting // Starting, Started, Waiting, Healthy, Running
        }
    }

    static func applyPhase(verb: String) -> ComposeProgress.Phase {
        switch verb {
        case "Stopping": .stopping
        case "Restarting": .restarting
        case "Removing": .removing
        case "Creating": .creating
        default: .starting
        }
    }

    // MARK: Line parsing

    /// "[+] Pulling 2/4" → ("Pulling", 2, 4).
    static func header(_ line: String) -> Header? {
        let trimmed = line.drop { $0 == " " }
        guard trimmed.hasPrefix("[+]") else { return nil }
        let words = trimmed.dropFirst(3).split(separator: " ")
        guard let verb = words.first else { return nil }
        var header = Header(verb: String(verb), done: 0, total: 0)
        if let counts = words.dropFirst().first(where: { $0.contains("/") }) {
            let parts = counts.split(separator: "/")
            if parts.count == 2, let done = Int(parts[0]), let total = Int(parts[1]) {
                header.done = done
                header.total = total
            }
        }
        return header
    }

    /// " ✔ Container web-1  Started  0.3s" → ("Container", web-1, "Started").
    /// "   ⠋ 1a2b3c4d5e6f Downloading [=>  ] 1MB/9MB" → ("Layer", …, "Downloading").
    static func entry(_ line: String) -> (kind: String, entry: Entry)? {
        // Drop progress bars ("[==>   ]", "[⣿⣿⣄⠀]") first: they contain spaces.
        var cleaned = ""
        var depth = 0
        for character in line {
            if character == "[" { depth += 1; continue }
            if character == "]" { depth = max(0, depth - 1); continue }
            if depth == 0 { cleaned.append(character) }
        }
        var words = cleaned.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        if let first = words.first, first.unicodeScalars.count == 1, isGlyph(first.unicodeScalars.first!) {
            words.removeFirst()
        }
        var bytes: Bytes?
        words.removeAll { word in
            if let parsed = parseBytes(word) { bytes = parsed; return true }
            return isDuration(word)
        }
        guard words.count >= 2 else { return nil }

        let kind: String
        let name: String
        let statusWords: ArraySlice<String>
        if ["Container", "Network", "Volume", "Image"].contains(words[0]), words.count >= 3 {
            kind = words[0]
            name = words[1]
            statusWords = words[2...]
        } else if isLayerID(words[0]) {
            kind = "Layer"
            name = words[0]
            statusWords = words[1...]
        } else {
            kind = "Image"
            name = words[0]
            statusWords = words[1...]
        }
        let status = statusWords.joined(separator: " ")
        guard let first = status.unicodeScalars.first, ("A"..."Z").contains(first) else { return nil }
        return (kind, Entry(name: name, status: status, bytes: bytes))
    }

    static func isGlyph(_ scalar: Unicode.Scalar) -> Bool {
        (0x2800...0x28FF).contains(scalar.value) || ["✔", "✘", "✓", "✗", "-", "!", "⚠"].contains(scalar)
    }

    static func isLayerID(_ word: String) -> Bool {
        word.count == 12 && word.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    /// "1.2s", "0.0s", "12.3s".
    static func isDuration(_ word: String) -> Bool {
        guard word.hasSuffix("s"), word.count > 1 else { return false }
        return Double(word.dropLast()) != nil
    }

    /// "10.5MB/40MB" (also kB, GB, B).
    static func parseBytes(_ word: String) -> Bytes? {
        let parts = word.split(separator: "/")
        guard parts.count == 2, let current = size(parts[0]), let total = size(parts[1]), current <= total else { return nil }
        return Bytes(current: current, total: total)
    }

    static func size(_ text: Substring) -> Double? {
        let units: [(String, Double)] = [("GB", 1e9), ("MB", 1e6), ("kB", 1e3), ("KB", 1e3), ("B", 1)]
        for (unit, scale) in units where text.hasSuffix(unit) {
            guard let value = Double(text.dropLast(unit.count)) else { return nil }
            return value * scale
        }
        return nil
    }
}

private extension String {
    var firstWord: String { String(split(separator: " ").first ?? "") }
}
