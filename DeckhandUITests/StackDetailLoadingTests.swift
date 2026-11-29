import XCTest

/// Tapping a stack shows its detail without pull to refresh, even when the server is slow
/// or a reply goes missing.
final class StackDetailLoadingTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testDetailLoadsOnSlowServer() throws {
        let app = launch(["-DeckhandMockSlow"])
        openImmich(in: app)
        // getStack takes 3 s on the slow demo server.
        XCTAssertTrue(app.buttons["Update"].waitForExistence(timeout: 15), "Stack detail never finished loading")
        XCTAssertTrue(app.staticTexts["immich-server"].exists)
    }

    @MainActor
    func testDetailLoadsWhenFirstReplyIsLost() throws {
        let app = launch(["-DeckhandMockDropStackReply"])
        openImmich(in: app)
        // The first getStack never answers; the screen asks again on its own.
        XCTAssertTrue(app.buttons["Update"].waitForExistence(timeout: 10), "Stack detail needed pull to refresh")
        XCTAssertTrue(app.staticTexts["immich-server"].exists)
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-DeckhandMock"] + arguments
        app.launch()
        return app
    }

    private func openImmich(in app: XCUIApplication) {
        let row = app.buttons.containing(.staticText, identifier: "immich").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
    }
}
