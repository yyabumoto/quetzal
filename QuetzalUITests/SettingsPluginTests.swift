import XCTest

// The name puts this class after ScreenshotTests, for the reason given in SettingsFolderWarningTests.
@MainActor
final class SettingsPluginTests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    /// The fixture requests the second alert from the main queue while the first one is open, so it never appears if
    /// an open alert holds up that queue.
    func testAlertsAppearOneAfterAnotherWhileTheMainQueueGoesOn() {
        let app = launch("plugin-alert")
        defer { app.terminate() }
        let first = app.staticTexts["Couldn't load the plugin “review”"]
        let second = app.staticTexts["Couldn't load the plugin “notes”"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        // Time for the request.
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        XCTAssertFalse(second.exists)
        app.dialogs.buttons["OK"].click()
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertFalse(first.exists)
        app.dialogs.buttons["OK"].click()
        XCTAssertTrue(second.waitForNonExistence(timeout: 5))
    }

    private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", scenario,
                               "--ui-test-runner", String(ProcessInfo.processInfo.processIdentifier),
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        return app
    }
}
