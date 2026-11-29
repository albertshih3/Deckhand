//
//  DeckhandUITests.swift
//  DeckhandUITests
//
//  Created by Albert Shih on 11/28/26.
//

import XCTest

final class DeckhandUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testAppLaunches() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }
}
