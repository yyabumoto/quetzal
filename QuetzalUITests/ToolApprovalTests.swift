import XCTest

@MainActor
final class ToolApprovalTests: XCTestCase {
    /// Double-clicking Allow answers only the request that was shown, not the one that takes its place.
    func testDoubleClickLeavesTheRequestThatWaits() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", "tool-approvals-waiting",
                               "--ui-test-runner", String(ProcessInfo.processInfo.processIdentifier),
                               "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        defer { app.terminate() }
        let allow = app.buttons["Allow"], hint = app.staticTexts["1 more request is waiting."]
        XCTAssertTrue(request(showing: "xcodebuild test -scheme Quetzal", in: app).waitForExistence(timeout: 10))
        XCTAssertTrue(hint.exists)
        XCTAssertTrue(waitUntilEnabled(allow))
        allow.doubleClick()

        let second = request(showing: "git diff --stat", in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 5), "The second request must wait for its own answer.")
        XCTAssertFalse(hint.exists)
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
