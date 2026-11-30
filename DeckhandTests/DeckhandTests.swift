//
//  DeckhandTests.swift
//  DeckhandTests
//
//  Created by Albert Shih on 11/28/26.
//

import Foundation
import Testing
@testable import Deckhand
import DeckhandKit

struct DeckhandTests {
    @Test func appLinksDeckhandKit() {
        // Placeholder: replace with real app-layer tests (view models, formatting).
        #expect(Bool(true))
    }
}

@Suite struct OverviewFilterTests {
    func stack(_ name: String, _ status: StackStatus) -> StackSummary {
        StackSummary(name: name, status: status, isManagedByDockge: true, agent: "")
    }

    @Test func partialStacksCountOnlyAsPartial() {
        let web = stack("web", .running)
        let partial = StackHealth(running: 1, total: 2)
        #expect(OverviewFilter.running.matches(web, health: nil, isBusy: false))
        #expect(OverviewFilter.running.matches(web, health: StackHealth(running: 2, total: 2), isBusy: false))
        #expect(!OverviewFilter.running.matches(web, health: partial, isBusy: false))
        #expect(OverviewFilter.partial.matches(web, health: partial, isBusy: false))
    }

    @Test func groupsFollowTheListSections() {
        #expect(OverviewFilter.stopped.matches(stack("a", .exited), health: nil, isBusy: false))
        #expect(OverviewFilter.stopped.matches(stack("a", .createdStack), health: nil, isBusy: false))
        #expect(OverviewFilter.notDeployed.matches(stack("a", .createdFile), health: nil, isBusy: false))
        #expect(!OverviewFilter.notDeployed.matches(stack("a", .unknown), health: nil, isBusy: false))
        #expect(OverviewFilter.inProgress.matches(stack("a", .exited), health: nil, isBusy: true))
        #expect(!OverviewFilter.inProgress.matches(stack("a", .exited), health: nil, isBusy: false))
    }
}

@MainActor
@Suite struct DemoUpdatesTests {
    /// "Explore the Demo" in the real app must use the demo registry (which reports updates),
    /// not the live one.
    @Test func demoServerUsesTheDemoRegistry() async {
        let model = AppModel.preview()
        let demo = model.demoSession!
        #expect(model.updates(for: demo.id) !== model.updates(for: UUID()))
        let deadline = ContinuousClock.now + .seconds(5)
        while !(demo.isConnected && demo.hasReceivedStackList), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        await model.updates(for: demo.id).check(demo)
        #expect(model.updates(for: demo.id).stacksWithUpdates(server: demo.id).map(\.name) == ["immich", "jellyfin"])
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
