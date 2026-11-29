import Testing
@testable import DockgeClient

@Suite struct PollingTransportTests {
    @Test func splitsPayloadOnRecordSeparator() {
        #expect(PollingTransport.split("2\u{1E}42[\"info\",{}]\u{1E}") == ["2", #"42["info",{}]"#])
        #expect(PollingTransport.split(#"0{"sid":"a"}"#) == [#"0{"sid":"a"}"#])
        #expect(PollingTransport.split("") == [])
    }
}
