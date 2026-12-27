import XCTest

/// Choosing where a session starts, on the setup screen and in the sidebar, and ordering the sessions there.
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
        app.windows.firstMatch.staticTexts["New Session"].click()
        XCTAssertTrue(app.staticTexts[Self.newWorktree].waitForExistence(timeout: 5))
        XCTAssertTrue(app.windows.firstMatch.menuButtons["quetzal"].exists)
        XCTAssertFalse(app.buttons["Interrupt"].exists)
    }

    func testHeaderButtonStartsInItsRepository() {
        let app = launch("session-running")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Interrupt"].waitForExistence(timeout: 10))
        // The List folds a header and its button into one accessibility element, so the button is clicked by position.
        // The header of dotfiles comes after New Session, the header of quetzal, and its four sessions.
        let header = app.outlines["Sidebar"].outlineRows.element(boundBy: 6)
        let button = header.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: -37, dy: 0))
        button.hover()
        XCTAssertTrue(app.disclosureTriangles.firstMatch.waitForExistence(timeout: 5))
        button.click()
        XCTAssertTrue(app.windows.firstMatch.menuButtons["dotfiles"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Interrupt"].exists)
    }

    func testDraggingReordersSessionsAcrossWorktrees() {
        let app = launch("session-running")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["Interrupt"].waitForExistence(timeout: 10))
        let moved = app.staticTexts["Review PR #46"].firstMatch
        let target = app.staticTexts["Review the Copy button change"].firstMatch
        XCTAssertGreaterThan(moved.frame.minY, target.frame.minY)
        moved.click(forDuration: 0.5, thenDragTo: target)
        let reordered = expectation(for: NSPredicate { _, _ in moved.frame.minY < target.frame.minY }, evaluatedWith: nil)
        wait(for: [reordered], timeout: 5)
        XCTAssertTrue(app.buttons["Interrupt"].exists, "Moving a session doesn't select it.")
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
