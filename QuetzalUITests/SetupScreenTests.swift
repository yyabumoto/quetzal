import XCTest

/// Choosing where a session starts, on the setup screen and with the sidebar's New Session.
@MainActor
final class SetupScreenTests: XCTestCase {
    private static let newWorktree =
        "Sending the first message creates a branch and worktree from origin/main, named from the message."

    override func setUp() async throws {
        continueAfterFailure = false
    }

    func testMenusChooseTheWorktreeAndFolder() {
        let app = launch("folder-menu")
        defer { app.terminate() }
        choose("quetzal-sidebar", from: "New Worktree", in: app)
        XCTAssertTrue(app.windows.firstMatch.menuButtons["quetzal-sidebar"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts[Self.newWorktree].exists)

        choose("research", from: "quetzal", in: app)
        XCTAssertTrue(app.windows.firstMatch.menuButtons["research"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.windows.firstMatch.menuButtons["quetzal-sidebar"].exists, "A folder outside Git has no worktrees.")

        choose("quetzal", from: "research", in: app)
        XCTAssertTrue(app.staticTexts[Self.newWorktree].waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.menuButtons["New Worktree"].exists)
    }

    func testNewSessionLeavesASessionForTheSetupScreen() {
        let app = launch("session-running")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Interrupt"].waitForExistence(timeout: 10))
        app.windows.firstMatch.buttons["New Session"].click()
        XCTAssertTrue(app.staticTexts[Self.newWorktree].waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.menuButtons["quetzal"].exists)
        XCTAssertFalse(app.buttons["Interrupt"].exists)
    }

    private func launch(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", scenario,
                               "--ui-test-runner", String(ProcessInfo.processInfo.processIdentifier),
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        return app
    }

    private func choose(_ item: String, from menu: String, in app: XCUIApplication) {
        let button = app.windows.firstMatch.menuButtons[menu]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "There is no \(menu) menu.")
        button.click()
        let choice = button.menuItems[item]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "The \(menu) menu has no \(item).")
        choice.click()
    }
}
