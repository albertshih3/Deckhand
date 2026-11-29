//
//  DeckhandTests.swift
//  DeckhandTests
//
//  Created by Albert Shih on 11/28/26.
//

import Testing
@testable import Deckhand
import DeckhandKit

struct DeckhandTests {
    @Test func appLinksDeckhandKit() {
        // Placeholder: replace with real app-layer tests (view models, formatting).
        #expect(Bool(true))
    }
}

@Suite struct ReconcileTests {
    @Test func judgesFromStatusAndOutput() {
        #expect(ActionCenter.judge(.stop, status: .exited, output: "") == .succeeded)
        #expect(ActionCenter.judge(.start, status: .exited, output: "") == .unknown)
        #expect(ActionCenter.judge(.delete, status: nil, output: "") == .succeeded)
        #expect(ActionCenter.judge(.down, status: .createdFile, output: "") == .succeeded)
        #expect(ActionCenter.judge(.update, status: .exited, output: "[+] Pulling 1/1") == .succeeded)
        if case .failed(let message) = ActionCenter.judge(.restart, status: .running, output: "Error response from daemon: no such container") {
            #expect(message.contains("no such container"))
        } else {
            Issue.record("expected a failure")
        }
    }
}
