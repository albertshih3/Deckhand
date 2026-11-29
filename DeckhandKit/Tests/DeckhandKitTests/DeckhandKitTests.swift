import Testing
@testable import DeckhandKit

@Test func reExportsDockgeClient() {
    // DeckhandKit re-exports DockgeClient, so app targets need a single import.
    #expect(!Dockge.supportedVersion.isEmpty)
}
