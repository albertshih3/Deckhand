import XCTest

/// "Explore the Demo" from the real app (no -DeckhandMock) shows the demo's image updates.
final class DemoUpdatesTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testExploreTheDemoShowsUpdates() throws {
        let app = XCUIApplication()
        // Past onboarding and What's New, straight to Settings.
        app.launchArguments = ["-onboarding.completed", "YES", "-onboarding.lastWhatsNewVersion", "1.0", "-DeckhandTab", "settings"]
        app.launch()

        let exit = app.buttons["Exit Demo"].firstMatch
        let explore = app.buttons["Explore the Demo"].firstMatch
        if exit.waitForExistence(timeout: 3) {
            exit.tap()
        }
        XCTAssertTrue(explore.waitForExistence(timeout: 10), "No Explore the Demo button")
        explore.tap()

        app.buttons["Stacks"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Updates Available"].waitForExistence(timeout: 20), "The demo shows no updates")
        app.terminate()
    }
}
