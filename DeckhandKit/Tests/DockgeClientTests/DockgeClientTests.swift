import Testing
@testable import DockgeClient

@Test func supportsLatestDockgeRelease() {
    #expect(DockgeClient.supportedDockgeVersion == "1.5.0")
}
