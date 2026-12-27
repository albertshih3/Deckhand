import XCTest

/// Captures the Live Activity Lock Screen and Dynamic Island screenshots. Skipped unless
/// `DECKHAND_CAPTURE_LIVE_ACTIVITY=1` is set for the test runner, so it doesn't slow normal runs.
final class LiveActivityCaptureTests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DECKHAND_CAPTURE_LIVE_ACTIVITY"] == "1",
                          "Set DECKHAND_CAPTURE_LIVE_ACTIVITY=1 to capture Live Activity screenshots")
    }

    func testCaptureLiveActivityStates() throws {
        let environment = ProcessInfo.processInfo.environment
        let states = (environment["DECKHAND_CAPTURE_STATES"] ?? "running,batch,finished")
            .split(separator: ",").map(String.init)
        let label = environment["DECKHAND_CAPTURE_LABEL"] ?? "light"
        let app = XCUIApplication()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

        for state in states {
            app.terminate()
            app.launchArguments = ["-DeckhandMock", "-DeckhandScreenshotActivity", state]
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
            // Let AppModel start the Live Activity and the system render it.
            sleep(3)

            XCUIDevice.shared.press(.home)
            sleep(2)
            attach(XCUIScreen.main.screenshot(), name: "\(label)-\(state)-compact")

            // Long-press the Dynamic Island to expand it.
            let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.031))
            island.press(forDuration: 1.2)
            sleep(2)
            attach(XCUIScreen.main.screenshot(), name: "\(label)-\(state)-expanded")

            // Dismiss the expanded island, then open Notification Center (the Lock Screen layout).
            XCUIDevice.shared.press(.home)
            sleep(1)
            let topEdge = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.005))
            let middle = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.62))
            topEdge.press(forDuration: 0.1, thenDragTo: middle)
            sleep(2)
            allowLiveActivitiesIfPrompted(springboard)
            attach(XCUIScreen.main.screenshot(), name: "\(label)-\(state)-lockscreen")

            XCUIDevice.shared.press(.home)
            sleep(1)
        }
    }

    private func allowLiveActivitiesIfPrompted(_ springboard: XCUIApplication) {
        for title in ["Always Allow", "Allow"] {
            let button = springboard.buttons[title]
            if button.waitForExistence(timeout: 1.5) {
                button.tap()
                sleep(2)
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
