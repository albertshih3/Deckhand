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
        #expect(OverviewFilter.running.matches(web, health: nil))
        #expect(OverviewFilter.running.matches(web, health: StackHealth(running: 2, total: 2)))
        #expect(!OverviewFilter.running.matches(web, health: partial))
        #expect(OverviewFilter.partial.matches(web, health: partial))
    }

    @Test func groupsFollowTheListSections() {
        #expect(OverviewFilter.stopped.matches(stack("a", .exited), health: nil))
        #expect(OverviewFilter.stopped.matches(stack("a", .createdStack), health: nil))
        #expect(OverviewFilter.notDeployed.matches(stack("a", .createdFile), health: nil))
        #expect(!OverviewFilter.notDeployed.matches(stack("a", .unknown), health: nil))
    }

    @Test func onlyRunningAndStoppedAreAlwaysShown() {
        #expect(OverviewFilter.running.isAlwaysShown)
        #expect(OverviewFilter.stopped.isAlwaysShown)
        #expect(!OverviewFilter.partial.isAlwaysShown)
        #expect(!OverviewFilter.notDeployed.isAlwaysShown)
    }
}


@MainActor
private func makeTestPreferences() -> StackPreferences {
    let name = "DeckhandTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    return StackPreferences(defaults: defaults, key: "test")
}

@MainActor
@Suite struct DemoUpdatesTests {
    /// "Explore the Demo" in the real app must use the demo registry (which reports updates),
    /// not the live one.
    @Test func demoServerUsesTheDemoRegistry() async {
        let model = AppModel.preview(preferences: makeTestPreferences())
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

@MainActor
@Suite struct StackPreferencesTests {
    func makeDefaults() -> UserDefaults {
        let name = "StackPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func stack(_ name: String, _ status: StackStatus = .running, managed: Bool = true) -> StackSummary {
        StackSummary(name: name, status: status, isManagedByDockge: managed, agent: "")
    }

    func updates(_ digest: String) -> [ServiceUpdate] {
        [ServiceUpdate(service: "web", image: ImageReference("nginx:latest")!, digest: digest)]
    }

    @Test func persistsRoundTrip() {
        let defaults = makeDefaults()
        let key = StackPreferences.defaultKey
        let server = UUID()
        let preferences = StackPreferences(defaults: defaults, key: key)
        preferences.setHidden(true, for: .local("immich"), server: server)
        preferences.setHidesUnmanaged(true, server: server)
        preferences.setIgnoresUpdates(true, for: .local("jellyfin"), server: server)
        preferences.skipUpdate(.local("jellyfin"), digests: ["sha256:one"], server: server)
        preferences.setIgnoresStoppedUpdates(true, server: server)

        let reloaded = StackPreferences(defaults: defaults, key: key)
        #expect(reloaded.isExplicitlyHidden(.local("immich"), server: server))
        #expect(reloaded.hidesUnmanaged(server: server))
        #expect(reloaded.isIgnoringUpdates(.local("jellyfin"), server: server))
        #expect(reloaded.skippedDigests(for: .local("jellyfin"), server: server) == ["sha256:one"])
        #expect(reloaded.ignoresStoppedUpdates(server: server))
    }

    @Test func unreadableDataFallsBackToDefaults() {
        let defaults = makeDefaults()
        let key = StackPreferences.defaultKey
        defaults.set(Data("{ definitely not json".utf8), forKey: key)
        let preferences = StackPreferences(defaults: defaults, key: key)
        let server = UUID()
        #expect(!preferences.hidesUnmanaged(server: server))
        #expect(!preferences.ignoresStoppedUpdates(server: server))
        #expect(preferences.skippedDigests(for: .local("immich"), server: server).isEmpty)
        #expect(preferences.isHidden(stack("immich"), server: server) == false)
    }

    @Test func hidesAndUnhidesStacks() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        #expect(!preferences.isHidden(stack("immich"), server: server))
        preferences.setHidden(true, for: .local("immich"), server: server)
        #expect(preferences.isHidden(stack("immich"), server: server))
        #expect(!preferences.isHidden(stack("jellyfin"), server: server))
        #expect(!preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:new"), server: server))
        preferences.setHidden(false, for: .local("immich"), server: server)
        #expect(!preferences.isHidden(stack("immich"), server: server))
        #expect(preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:new"), server: server))
    }

    @Test func hidesUnmanagedStacks() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        let managed = stack("immich")
        let unmanaged = stack("ix-plex", managed: false)
        #expect(!preferences.isHidden(unmanaged, server: server))
        preferences.setHidesUnmanaged(true, server: server)
        #expect(preferences.isHidden(unmanaged, server: server))
        #expect(!preferences.isHidden(managed, server: server))
        preferences.setHidesUnmanaged(false, server: server)
        #expect(!preferences.isHidden(unmanaged, server: server))
    }

    @Test func ignoresUpdatesUntilTurnedBackOn() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        preferences.setIgnoresUpdates(true, for: .local("immich"), server: server)
        #expect(preferences.isIgnoringUpdates(.local("immich"), server: server))
        #expect(!preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:new"), server: server))
        #expect(preferences.showsUpdate(stack("jellyfin"), serviceUpdates: updates("sha256:new"), server: server))
        preferences.setIgnoresUpdates(false, for: .local("immich"), server: server)
        #expect(preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:new"), server: server))
    }

    @Test func skippingAnUpdateHidesItUntilANewerDigest() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        preferences.skipUpdate(.local("immich"), digests: ["sha256:old"], server: server)
        #expect(!preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:old"), server: server))
        #expect(preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:new"), server: server))
    }

    @Test func skippingOnlyOneOfTwoUpdatesStillOffersTheStack() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        let image = ImageReference("nginx:latest")!
        let two = [
            ServiceUpdate(service: "web", image: image, digest: "sha256:old"),
            ServiceUpdate(service: "worker", image: image, digest: "sha256:new"),
        ]
        preferences.skipUpdate(.local("immich"), digests: ["sha256:old"], server: server)
        #expect(!preferences.skipsCurrentUpdate(.local("immich"), serviceUpdates: two, server: server))
        #expect(preferences.showsUpdate(stack("immich"), serviceUpdates: two, server: server))

        preferences.skipUpdate(.local("immich"), digests: ["sha256:new"], server: server)
        #expect(preferences.skipsCurrentUpdate(.local("immich"), serviceUpdates: two, server: server))
        #expect(!preferences.showsUpdate(stack("immich"), serviceUpdates: two, server: server))
    }

    @Test func skippingCanBeClearedToOfferTheUpdateAgain() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        preferences.skipUpdate(.local("immich"), digests: ["sha256:old"], server: server)
        #expect(preferences.skipsCurrentUpdate(.local("immich"), serviceUpdates: updates("sha256:old"), server: server))
        #expect(!preferences.skipsCurrentUpdate(.local("immich"), serviceUpdates: updates("sha256:new"), server: server))
        #expect(!preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:old"), server: server))

        preferences.clearSkipped(.local("immich"), server: server)
        #expect(preferences.skippedDigests(for: .local("immich"), server: server).isEmpty)
        #expect(!preferences.skipsCurrentUpdate(.local("immich"), serviceUpdates: updates("sha256:old"), server: server))
        #expect(preferences.showsUpdate(stack("immich"), serviceUpdates: updates("sha256:old"), server: server))
    }

    @Test func ignoresStoppedStacksWhenChosen() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let server = UUID()
        let stopped = stack("paperless", .exited)
        let running = stack("immich", .running)
        #expect(preferences.showsUpdate(stopped, serviceUpdates: updates("sha256:new"), server: server))
        preferences.setIgnoresStoppedUpdates(true, server: server)
        #expect(!preferences.showsUpdate(stopped, serviceUpdates: updates("sha256:new"), server: server))
        #expect(preferences.showsUpdate(running, serviceUpdates: updates("sha256:new"), server: server))
        preferences.setIgnoresStoppedUpdates(false, server: server)
        #expect(preferences.showsUpdate(stopped, serviceUpdates: updates("sha256:new"), server: server))
    }

    @Test func serversAreIsolated() {
        let preferences = StackPreferences(defaults: makeDefaults(), key: "test")
        let first = UUID()
        let second = UUID()
        preferences.setHidden(true, for: .local("immich"), server: first)
        preferences.setHidesUnmanaged(true, server: first)
        preferences.setIgnoresUpdates(true, for: .local("immich"), server: first)
        preferences.skipUpdate(.local("immich"), digests: ["sha256:old"], server: first)
        preferences.setIgnoresStoppedUpdates(true, server: first)

        #expect(!preferences.isHidden(stack("immich"), server: second))
        #expect(!preferences.hidesUnmanaged(server: second))
        #expect(!preferences.isIgnoringUpdates(.local("immich"), server: second))
        #expect(preferences.skippedDigests(for: .local("immich"), server: second).isEmpty)
        #expect(!preferences.ignoresStoppedUpdates(server: second))
        #expect(preferences.showsUpdate(stack("immich", .exited), serviceUpdates: updates("sha256:old"), server: second))
    }

    @Test func removingAServerForgetsOnlyItsPreferences() {
        let defaults = makeDefaults()
        let key = StackPreferences.defaultKey
        let preferences = StackPreferences(defaults: defaults, key: key)
        let deleted = UUID()
        let kept = UUID()
        preferences.setHidden(true, for: .local("immich"), server: deleted)
        preferences.setHidden(true, for: .local("immich"), server: kept)

        preferences.removeAll(server: deleted)
        #expect(!preferences.isHidden(stack("immich"), server: deleted))
        #expect(preferences.isHidden(stack("immich"), server: kept))

        let reloaded = StackPreferences(defaults: defaults, key: key)
        #expect(!reloaded.isHidden(stack("immich"), server: deleted))
        #expect(reloaded.isHidden(stack("immich"), server: kept))
    }

    @Test func deletingAStackForgetsItsPreferences() {
        let defaults = makeDefaults()
        let key = StackPreferences.defaultKey
        let preferences = StackPreferences(defaults: defaults, key: key)
        let server = UUID()
        preferences.setHidden(true, for: .local("immich"), server: server)
        preferences.setIgnoresUpdates(true, for: .local("immich"), server: server)
        preferences.skipUpdate(.local("immich"), digests: ["sha256:old"], server: server)
        preferences.setHidden(true, for: .local("jellyfin"), server: server)
        preferences.setIgnoresUpdates(true, for: .local("jellyfin"), server: server)
        preferences.skipUpdate(.local("jellyfin"), digests: ["sha256:old"], server: server)

        preferences.removeStack(.local("immich"), server: server)
        #expect(!preferences.isHidden(stack("immich"), server: server))
        #expect(!preferences.isIgnoringUpdates(.local("immich"), server: server))
        #expect(preferences.skippedDigests(for: .local("immich"), server: server).isEmpty)
        #expect(preferences.isHidden(stack("jellyfin"), server: server))
        #expect(preferences.isIgnoringUpdates(.local("jellyfin"), server: server))
        #expect(preferences.skippedDigests(for: .local("jellyfin"), server: server) == ["sha256:old"])

        let reloaded = StackPreferences(defaults: defaults, key: key)
        #expect(!reloaded.isHidden(stack("immich"), server: server))
        #expect(!reloaded.isIgnoringUpdates(.local("immich"), server: server))
        #expect(reloaded.skippedDigests(for: .local("immich"), server: server).isEmpty)
        #expect(reloaded.isHidden(stack("jellyfin"), server: server))
    }

    @Test func imageShortNamesDropRegistryAndOwner() {
        #expect(ImageDisplayName.short("ghcr.io/immich-app/immich-server:release") == "immich-server:release")
        #expect(ImageDisplayName.short("jellyfin/jellyfin:latest") == "jellyfin:latest")
        #expect(ImageDisplayName.short("tensorchord/pgvecto-rs:pg16") == "pgvecto-rs:pg16")
        #expect(ImageDisplayName.short("redis:7") == "redis:7")
        #expect(ImageDisplayName.short("nginx") == "nginx")
        #expect(ImageDisplayName.short("localhost:5000/team/app:v1") == "app:v1")
    }

    @Test func publishedPortTextMatchesWhenPortsMatch() {
        #expect(PublishedPort("2283:2283")?.description == "Port 2283")
        #expect(PublishedPort("127.0.0.1:8096:8096")?.description == "Port 8096")
        #expect(PublishedPort("8080:80")?.description == "8080 → 80")
        #expect(PublishedPort("53:53/udp")?.description == "Port 53")
        #expect(PublishedPort("not-a-port") == nil)
    }
}

@MainActor
@Suite struct PreferencesUpdateAllTests {
    func waitUntil(_ condition: @escaping () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func updateAllOnlyUpdatesStacksToUpdate() async {
        let model = AppModel.preview(preferences: makeTestPreferences())
        let demo = model.demoSession!
        await waitUntil { demo.isConnected && demo.hasReceivedStackList }
        let server = demo.id
        await model.updates(for: server).check(demo)
        #expect(Set(model.stacksToUpdate(in: demo).map(\.name)) == ["immich", "jellyfin"])

        model.preferences.setIgnoresUpdates(true, for: .local("jellyfin"), server: server)
        #expect(model.stacksToUpdate(in: demo).map(\.name) == ["immich"])

        await model.updateAll(in: demo)
        let updated = model.actions.activities.filter { $0.action == .update }.map(\.key.ref.name)
        #expect(updated == ["immich"])

        model.preferences.setHidden(true, for: .local("immich"), server: server)
        #expect(model.stacksToUpdate(in: demo).isEmpty)
        #expect(!model.visibleStacks(in: demo).contains { $0.name == "immich" })

        model.preferences.setHidesUnmanaged(true, server: server)
        #expect(!model.visibleStacks(in: demo).contains { $0.name == "ix-plex" })
    }

    @Test func aStackWithARunningActionIsNotInUpdateAll() async {
        let model = AppModel.preview(preferences: makeTestPreferences())
        let demo = model.demoSession!
        await waitUntil { demo.isConnected && demo.hasReceivedStackList }
        let server = demo.id
        await model.updates(for: server).check(demo)
        let jellyfin = StackRef.local("jellyfin")

        let updating = Task { await model.actions.perform(.update, on: jellyfin, in: demo) }
        await waitUntil { model.actions.runningAction(for: jellyfin, server: server) != nil }
        #expect(model.stacksWithUpdates(in: demo).map(\.name) == ["immich", "jellyfin"])
        #expect(model.stacksToUpdate(in: demo).map(\.name) == ["immich"])
        await updating.value
    }

    @Test func deletingAServerRemovesItsPreferences() async {
        let model = AppModel.preview(preferences: makeTestPreferences())
        let demo = model.demoSession!
        let server = demo.id
        model.preferences.setHidden(true, for: .local("immich"), server: server)
        #expect(model.preferences.isHidden(StackSummary(name: "immich", status: .running), server: server))
        await model.deleteServer(id: server)
        #expect(!model.preferences.isHidden(StackSummary(name: "immich", status: .running), server: server))
    }

    @Test func previewDoesNotChangeStandardDefaults() {
        let standard = UserDefaults.standard
        let preferencesBefore = standard.data(forKey: StackPreferences.defaultKey)
        let selectedBefore = standard.string(forKey: "deckhand.selectedServer")
        let model = AppModel.preview()
        let demo = model.demoSession!
        model.preferences.setHidden(true, for: .local("immich"), server: demo.id)
        model.preferences.setIgnoresUpdates(true, for: .local("jellyfin"), server: demo.id)
        #expect(standard.data(forKey: StackPreferences.defaultKey) == preferencesBefore)
        #expect(standard.string(forKey: "deckhand.selectedServer") == selectedBefore)
    }
}
