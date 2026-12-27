import XCTest

/// Captures the combined change's real flows (Update All sheet, stack list while updating,
/// a real demo Update All on the Lock Screen, and only one finished card after two sequential
/// updates). Skipped unless `DECKHAND_CAPTURE_COMBINED=1` is set for the test runner.
final class CombinedCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DECKHAND_CAPTURE_COMBINED"] == "1",
                          "Set DECKHAND_CAPTURE_COMBINED=1 to capture the combined flow screenshots")
    }

    @MainActor
    func testA_CaptureUpdateAllSheetAndStackList() throws {
        let app = launch(["-DeckhandMockSlowActions"])
        let header = app.staticTexts["Updates Available"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "No Updates Available section")
        app.buttons["Update All"].firstMatch.tap()
        let confirm = app.buttons["Update 2 Stacks"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "No Update All sheet")
        sleep(1)
        attach(XCUIScreen.main.screenshot(), name: "combined-update-all-sheet")

        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), "The sheet stayed open")
        XCTAssertTrue(app.staticTexts["In Progress"].waitForExistence(timeout: 10), "No In Progress section")
        sleep(1)
        attach(XCUIScreen.main.screenshot(), name: "combined-stack-list-update-all")
        XCTAssertTrue(app.staticTexts["In Progress"].waitForNonExistence(timeout: 90), "Update All didn't finish")

        // The finished real two-stack Update All on the Lock Screen (batch counts, no images).
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        openNotificationCenter(springboard)
        allowLiveActivitiesIfPrompted(springboard)
        sleep(1)
        attach(XCUIScreen.main.screenshot(), name: "combined-lockscreen-real-finished")
    }

    @MainActor
    func testB_CaptureRealUpdateAllLockScreen() throws {
        let app = launch(["-DeckhandMockSlowActions"])
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let header = app.staticTexts["Updates Available"]
        XCTAssertTrue(header.waitForExistence(timeout: 15), "No Updates Available section")
        app.buttons["Update All"].firstMatch.tap()
        let confirm = app.buttons["Update 2 Stacks"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "No Update All sheet")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5), "The sheet stayed open")

        // Open Notification Center (Lock Screen layout) while the real two-stack update runs.
        openNotificationCenter(springboard)
        allowLiveActivitiesIfPrompted(springboard)
        usleep(500_000)
        attach(XCUIScreen.main.screenshot(), name: "combined-lockscreen-real-running")
        XCUIDevice.shared.press(.home)
        sleep(1)
        app.activate()
        XCTAssertTrue(app.staticTexts["In Progress"].waitForNonExistence(timeout: 90), "Update All didn't finish")
    }

    @MainActor
    func testC_CaptureOneFinishedCardAfterTwoSequentialUpdates() throws {
        let app = launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(app.staticTexts["Updates Available"].waitForExistence(timeout: 15), "No Updates Available section")

        let immichUpdate = updateButton(for: "immich", in: app)
        XCTAssertTrue(immichUpdate.waitForExistence(timeout: 10), "No Update button for immich")
        immichUpdate.tap()
        XCTAssertTrue(app.staticTexts["In Progress"].waitForExistence(timeout: 10), "Immich update didn't start")
        XCTAssertTrue(app.staticTexts["In Progress"].waitForNonExistence(timeout: 60), "Immich update didn't finish")
        sleep(1)

        let jellyfinUpdate = updateButton(for: "jellyfin", in: app)
        XCTAssertTrue(jellyfinUpdate.waitForExistence(timeout: 10), "No Update button for jellyfin")
        jellyfinUpdate.tap()
        XCTAssertTrue(app.staticTexts["In Progress"].waitForExistence(timeout: 10), "Jellyfin update didn't start")
        XCTAssertTrue(app.staticTexts["In Progress"].waitForNonExistence(timeout: 60), "Jellyfin update didn't finish")

        openNotificationCenter(springboard)
        allowLiveActivitiesIfPrompted(springboard)
        sleep(2)
        attach(XCUIScreen.main.screenshot(), name: "combined-lockscreen-one-finished-card")
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-DeckhandMock"] + arguments
        app.launch()
        return app
    }

    private func updateButton(for name: String, in app: XCUIApplication) -> XCUIElement {
        app.cells.containing(.staticText, identifier: name).firstMatch.buttons["Update"].firstMatch
    }

    private func openNotificationCenter(_ springboard: XCUIApplication) {
        let topEdge = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
        let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.62))
        topEdge.press(forDuration: 0.1, thenDragTo: middle)
        sleep(1)
    }

    private func allowLiveActivitiesIfPrompted(_ springboard: XCUIApplication) {
        let buttons = springboard.buttons.matching(NSPredicate(format: "label == 'Always Allow' OR label == 'Allow'"))
        for _ in 0..<3 {
            let button = buttons.firstMatch
            if button.exists {
                button.tap()
                sleep(1)
            } else {
                return
            }
        }
    }

    private func attach(_ screenshot: XCUIScreenshot, name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
