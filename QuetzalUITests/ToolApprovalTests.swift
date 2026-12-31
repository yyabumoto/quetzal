import XCTest

/// Double-clicking Allow answers only the request that was shown, not the one that takes its place.
@MainActor
final class ToolApprovalTests: XCTestCase {
    func testDoubleClickLeavesARequestThatWaits() {
        checkDoubleClick("tool-approvals-waiting", hint: "1 more request is waiting.")
    }

    func testDoubleClickLeavesARequestThatArrivesAfterTheAnswer() {
        checkDoubleClick("tool-approvals-in-turn", hint: nil)
    }

    /// hint is what the card says about the second request while the first is shown.
    private func checkDoubleClick(_ scenario: String, hint: String?) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", scenario,
                               "--ui-test-runner", String(ProcessInfo.processInfo.processIdentifier),
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let allow = app.buttons["Allow"]
        XCTAssertTrue(request(showing: "xcodebuild test -scheme Quetzal", in: app).waitForExistence(timeout: 10))
        if let hint { XCTAssertTrue(app.staticTexts[hint].exists) }
        XCTAssertTrue(waitUntilEnabled(allow))
        allow.doubleClick()

        let second = request(showing: "git diff --stat", in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 5), "The second request must wait for its own answer.")
        if let hint { XCTAssertFalse(app.staticTexts[hint].exists) }
        XCTAssertTrue(waitUntilEnabled(allow))
        XCTAssertTrue(second.exists)
    }

    private func waitUntilEnabled(_ button: XCUIElement) -> Bool {
        let enabled = expectation(for: NSPredicate { _, _ in button.exists && button.isEnabled }, evaluatedWith: nil)
        return XCTWaiter.wait(for: [enabled], timeout: 10) == .completed
    }

    private func request(showing text: String, in app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
    }
}
