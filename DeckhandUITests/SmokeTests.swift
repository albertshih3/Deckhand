import XCTest

/// End-to-end smoke flows against the in-memory demo Dockge (`-DeckhandMock`).
/// They run in the `ui-tests` CI job on promotion PRs.
final class SmokeTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: Flows

    @MainActor
    func testAddServer() throws {
        let app = launch()
        app.buttons["Demo Options"].tap()
        app.buttons["Connect Your Server"].tap()

        let name = app.textFields["Server Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Lab")
        let url = app.textFields["Server URL"]
        url.tap()
        url.typeText("http://lab.local:5001")
        app.buttons["Continue"].tap()

        // Connection test (against the demo server), then save.
        let save = app.buttons["Continue"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertTrue(wait(for: save, isEnabled: true, timeout: 10))
        save.tap()

        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        username.tap()
        username.typeText("demo")
        let password = app.secureTextFields["Password"]
        password.tap()
        password.typeText("demo")
        app.buttons["Sign In"].tap()

        let start = app.buttons["Start Using Deckhand"]
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()

        // The demo is replaced by the new server and its stacks.
        XCTAssertTrue(app.navigationBars["Lab"].waitForExistence(timeout: 10))
        XCTAssertTrue(stackRow("immich", in: app).waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Exploring the Demo"].exists)
    }

    @MainActor
    func testStackListAndSearch() throws {
        let app = launch()
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(stackRow("immich", in: app).waitForExistence(timeout: 10), "immich is missing")
        XCTAssertTrue(app.staticTexts["Running"].exists, "No Running section")
        // Rows below the fold (under the overview tiles and Updates Available) appear as the list scrolls.
        for name in ["jellyfin", "uptime-kuma", "paperless", "homepage"] {
            for _ in 0..<4 where !stackRow(name, in: app).waitForExistence(timeout: 2) { list.swipeUp() }
            XCTAssertTrue(stackRow(name, in: app).exists, "\(name) is missing")
        }
        XCTAssertTrue(app.staticTexts["Stopped"].exists, "No Stopped section")

        // The search field sits above the list until you pull down.
        let search = app.searchFields.firstMatch
        // Pull the list (not a row: the overview tiles can take the gesture) until it shows.
        for _ in 0..<6 where !search.waitForExistence(timeout: 2) { list.swipeDown() }
        XCTAssertTrue(search.waitForExistence(timeout: 5), "No search field")
        search.tap()
        search.typeText("jelly")
        XCTAssertTrue(stackRow("jellyfin", in: app).waitForExistence(timeout: 5), "jellyfin isn't a result")
        XCTAssertTrue(stackRow("immich", in: app).waitForNonExistence(timeout: 5), "immich wasn't filtered out")
    }

    @MainActor
    func testUpdateShowsProgressAndFinishes() throws {
        let app = launch()
        open("jellyfin", in: app)

        let update = app.buttons["Update"].firstMatch
        XCTAssertTrue(update.waitForExistence(timeout: 15))
        update.tap()

        // Progress shows in the stack, then the action finishes.
        XCTAssertTrue(app.staticTexts["In Progress"].waitForExistence(timeout: 5))
        let finished = NSPredicate(format: "exists == false")
        expectation(for: finished, evaluatedWith: app.staticTexts["In Progress"])
        waitForExpectations(timeout: 30)

        app.tabBars.buttons["Activity"].tap()
        XCTAssertTrue(app.staticTexts["Recent"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testEditAndSave() throws {
        let app = launch()
        open("uptime-kuma", in: app)

        let edit = app.buttons["Edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 15), "No Edit button")
        XCTAssertTrue(wait(for: edit, isEnabled: true, timeout: 10), "Edit stayed disabled")
        edit.tap()

        let editor = app.textViews["compose.yaml"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5), "No editor")
        // Below the text puts the caret at the end, on the empty last line.
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)).tap()
        editor.typeText("# smoke test\n")

        let save = app.buttons["Save"]
        XCTAssertTrue(wait(for: save, isEnabled: true, timeout: 5), "Save stayed disabled")
        save.tap()

        // Saving closes the editor and the change is on the server.
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10), "Editor didn't close")
        let file = app.buttons.containing(.staticText, identifier: "compose.yaml").firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 5), "No compose.yaml row")
        file.tap()
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "# smoke test", "# smoke test")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "The saved change isn't in compose.yaml")
    }

    // MARK: Helpers

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-DeckhandMock"] + arguments
        app.launch()
        return app
    }

    /// The demo reports image updates for immich and jellyfin; Update All opens a sheet,
    /// confirms both stacks and updates them one at a time.
    @MainActor
    func testUpdateAllClearsUpdates() throws {
        let app = launch()
        let header = app.staticTexts["Updates Available"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "No Updates Available section")
        app.buttons["Update All"].firstMatch.tap()

        let confirm = app.buttons["Update 2 Stacks"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "No Update All sheet")
        XCTAssertTrue(app.buttons["update-immich"].exists)
        XCTAssertTrue(app.buttons["update-jellyfin"].exists)
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), "The sheet stayed open")
        // Each update runs through the action center; when both finish the section goes away.
        XCTAssertTrue(header.waitForNonExistence(timeout: 60), "Updates Available didn't clear")
    }

    @MainActor
    func testIgnoringJellyfinLeavesOnlyImmichOffered() throws {
        let app = launch()
        let header = app.staticTexts["Updates Available"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "No Updates Available section")
        let jellyfin = app.buttons.containing(.staticText, identifier: "jellyfin").firstMatch
        XCTAssertTrue(jellyfin.waitForExistence(timeout: 10))
        jellyfin.swipeLeft()
        let ignore = app.buttons["Ignore Updates"]
        XCTAssertTrue(ignore.waitForExistence(timeout: 5), "No Ignore Updates swipe action")
        ignore.tap()

        XCTAssertTrue(header.waitForExistence(timeout: 5))
        app.buttons["Update All"].firstMatch.tap()
        let oneStack = app.buttons["Update 1 Stack"]
        XCTAssertTrue(oneStack.waitForExistence(timeout: 5), "Jellyfin was still offered")
        XCTAssertTrue(app.buttons["update-immich"].exists)
        XCTAssertFalse(app.buttons["update-jellyfin"].exists)

        // Turn jellyfin's updates back on from the Ignored Updates link (also leaves the demo clean).
        let ignored = app.buttons["Ignored Updates"].firstMatch
        XCTAssertTrue(ignored.waitForExistence(timeout: 5))
        ignored.tap()
        let turnOn = app.buttons["Turn On Updates"]
        XCTAssertTrue(turnOn.waitForExistence(timeout: 5))
        turnOn.tap()
        XCTAssertTrue(app.buttons["Update 2 Stacks"].waitForExistence(timeout: 5), "Didn't return to the sheet")
        app.buttons["Cancel"].tap()
    }


    @MainActor
    func testIgnoredUpdatesFromMenuWhenNothingIsLeftToUpdate() throws {
        let app = launch()
        let header = app.staticTexts["Updates Available"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "No Updates Available section")
        for name in ["immich", "jellyfin"] {
            let row = app.buttons.containing(.staticText, identifier: name).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(name) update row missing")
            row.swipeLeft()
            let ignore = app.buttons["Ignore Updates"]
            XCTAssertTrue(ignore.waitForExistence(timeout: 5), "No Ignore Updates action for \(name)")
            ignore.tap()
        }
        XCTAssertTrue(header.waitForNonExistence(timeout: 5), "Updates Available didn't disappear")

        app.buttons["More"].firstMatch.tap()
        let ignoredItem = app.buttons["Ignored Updates"]
        XCTAssertTrue(ignoredItem.waitForExistence(timeout: 5), "No Ignored Updates item in the More menu")
        ignoredItem.tap()
        XCTAssertTrue(app.navigationBars["Ignored Updates"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5), "No Done button")

        let turnOn = app.buttons.matching(NSPredicate(format: "label == %@", "Turn On Updates"))
        XCTAssertTrue(turnOn.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(turnOn.count, 2)
        turnOn.firstMatch.tap()
        let deadline = Date().addingTimeInterval(5)
        while turnOn.count > 1 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertEqual(turnOn.count, 1, "Turning one update back on didn't remove its row")
        turnOn.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["No Ignored or Skipped Updates"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5), "Updates Available didn't come back")
    }

    @MainActor
    func testHideAndUnhideStack() throws {
        let app = launch()
        let list = app.collectionViews.firstMatch
        let homepage = stackRow("homepage", in: app)
        for _ in 0..<6 where !homepage.waitForExistence(timeout: 2) { list.swipeUp() }
        XCTAssertTrue(homepage.exists, "homepage is missing")
        homepage.press(forDuration: 1.2)
        let hide = app.buttons["Hide Stack"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5), "No Hide Stack action")
        hide.tap()
        XCTAssertTrue(homepage.waitForNonExistence(timeout: 5), "homepage stayed in the list")

        let hiddenRow = app.buttons["Hidden Stacks"]
        for _ in 0..<4 where !hiddenRow.waitForExistence(timeout: 2) { list.swipeUp() }
        XCTAssertTrue(hiddenRow.waitForExistence(timeout: 5), "No Hidden Stacks row")
        hiddenRow.tap()
        let unhide = app.buttons["Unhide"]
        XCTAssertTrue(unhide.waitForExistence(timeout: 5), "No Unhide button")
        unhide.tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(stackRow("homepage", in: app).waitForExistence(timeout: 5), "homepage didn't come back")
    }

    private func stackRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.containing(.staticText, identifier: name).firstMatch
    }

    private func open(_ name: String, in app: XCUIApplication) {
        let row = stackRow(name, in: app)
        let list = app.collectionViews.firstMatch
        for _ in 0..<6 where !row.waitForExistence(timeout: 2) { list.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
    }

    private func wait(for element: XCUIElement, isEnabled: Bool, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "isEnabled == %@", NSNumber(value: isEnabled))
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: timeout) == .completed
    }
}
