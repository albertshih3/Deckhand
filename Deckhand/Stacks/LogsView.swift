import SwiftUI
import DeckhandKit

/// Live `docker compose logs -f` for a stack, with a service filter, search and pause.
struct LogsView: View {
    let session: ServerSession
    let ref: StackRef

    @State private var buffer = LogBuffer()
    @State private var held: [String] = []
    @State private var isPaused = false
    @State private var source: String?
    @State private var query = ""
    @State private var status: Status = .loading

    private enum Status: Equatable {
        case loading, live, reconnecting
        case failed(String)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 3) {
                ForEach(visibleLines) { line in
                    LogLineRow(line: line, source: source == nil && buffer.sources.count > 1 ? shortName(line.source) : nil)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 8)
        }
        .defaultScrollAnchor(.bottom)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .overlay { overlay }
        .safeAreaInset(edge: .bottom) {
            if isPaused && !held.isEmpty {
                Button("^[\(held.count) new line](inflect: true)", systemImage: "arrow.down") { resume() }
                    .buttonStyle(.glassProminent)
                    .padding(.bottom, 8)
            }
        }
        .navigationTitle("Logs")
        .navigationSubtitle(subtitle)
        .inlineNavigationTitle()
        .searchable(text: $query, prompt: "Filter Lines")
        .toolbar {
            ToolbarItemGroup(placement: .trailingAction) {
                if buffer.sources.count > 1 {
                    Menu {
                        Picker("Service", selection: $source) {
                            Text("All Services").tag(String?.none)
                            ForEach(buffer.sources, id: \.self) { Text(shortName($0) ?? $0).tag(String?.some($0)) }
                        }
                    } label: {
                        Label("Service", systemImage: source == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
                Button(isPaused ? "Resume" : "Pause", systemImage: isPaused ? "play.fill" : "pause.fill") {
                    isPaused ? resume() : (isPaused = true)
                }
                ShareLink(item: buffer.lines.map(\.text).joined(separator: "\n"))
            }
        }
        .task { await stream() }
    }

    // MARK: Streaming

    private func stream() async {
        while !Task.isCancelled {
            guard await waitForConnection() else { return }
            let terminal = session.terminal(TerminalName.combined(ref))
            do {
                let initial = try await session.openLogs(ref)
                if buffer.lines.isEmpty { buffer.append(initial) }
                status = .live
            } catch {
                status = .failed((error as? any LocalizedError)?.errorDescription ?? error.localizedDescription)
                return
            }
            for await event in terminal {
                if case .output(let text) = event { receive(text) }
            }
            // The stream ends when the view goes away (task cancelled) or the connection drops.
            await session.closeLogs(ref)
            if Task.isCancelled { return }
            status = .reconnecting
        }
    }

    private func waitForConnection() async -> Bool {
        while !session.isConnected {
            if Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return !Task.isCancelled
    }

    private func receive(_ text: String) {
        if isPaused {
            held.append(text)
        } else {
            buffer.append(text)
        }
    }

    private func resume() {
        for text in held { buffer.append(text) }
        held = []
        isPaused = false
    }

    // MARK: Presentation

    private var visibleLines: [LogLine] {
        buffer.lines.filter { line in
            (source == nil || line.source == source)
                && (query.isEmpty || line.message.localizedCaseInsensitiveContains(query))
        }
    }

    /// `immich-immich-server-1` → `immich-server`: drop the project prefix and replica suffix.
    private func shortName(_ source: String?) -> String? {
        guard var name = source else { return nil }
        if name.hasPrefix(ref.name + "-") { name.removeFirst(ref.name.count + 1) }
        if let dash = name.lastIndex(of: "-"), name[name.index(after: dash)...].allSatisfy(\.isNumber), dash != name.startIndex {
            name = String(name[..<dash])
        }
        return name
    }

    private var subtitle: String {
        switch status {
        case .loading: String(localized: "Loading…")
        case .live: isPaused ? String(localized: "Paused") : ref.name
        case .reconnecting: String(localized: "Reconnecting…")
        case .failed: String(localized: "Unavailable")
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch status {
        case .loading:
            ProgressView()
        case .failed(let message):
            ContentUnavailableView("Logs Unavailable", systemImage: "text.alignleft", description: Text(message))
        default:
            if buffer.lines.isEmpty {
                ContentUnavailableView("No Logs Yet", systemImage: "text.alignleft",
                                       description: Text("Output from \(ref.name)'s containers appears here."))
            } else if visibleLines.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }
}

private struct LogLineRow: View {
    let line: LogLine
    let source: String?

    var body: some View {
        (source.map { Text("\(Text($0).foregroundStyle(.tint)) \(line.message)") } ?? Text(line.message))
            .font(.caption.monospaced())
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
