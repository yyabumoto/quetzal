import XCTest

// XCTest runs classes in name order. This one runs after ScreenshotTests, because the next window opens where the last
// one was, and a screenshot window that opens where Settings was can extend past the edge of a small screen.
@MainActor
final class SettingsFolderWarningTests: XCTestCase {
    func testReturnUsesTheFolder() {
        let app = launch()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(useFolder(app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["/Users/example/Developer/fix-login/worktrees"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Use Default"].isEnabled)
        app.terminate()
    }

    func testEscapeKeepsThePreviousLocation() {
        let app = launch()
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(useFolder(app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["~/.quetzal/worktrees"].exists)
        XCTAssertFalse(app.buttons["Use Default"].isEnabled)
        app.terminate()
    }

    /// Settings with the alert open.
    private func launch() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "settings-folder-in-worktree",
                               "--ui-test-runner", String(ProcessInfo.processInfo.processIdentifier),
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        XCTAssertTrue(useFolder(app).waitForExistence(timeout: 10))
        return app
    }

    private func useFolder(_ app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.buttons["Use Folder"]
    }
}
