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

    func testListScrollsToTheLastPlugin() {
        let app = launch("settings-plugins-loaded")
        defer { app.terminate() }
        let first = app.staticTexts["Compare with Main"], last = app.staticTexts["Stop Timer"]
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        // A row outside the visible part of the list can count as hittable, so compare positions. The buttons are below
        // the list.
        let listEnd = app.buttons["Reload"].frame.minY
        XCTAssertFalse(last.exists && last.frame.maxY < listEnd)
        first.scroll(byDeltaX: 0, deltaY: -1000)
        let shown = expectation(for: NSPredicate { _, _ in last.exists && last.frame.maxY < listEnd }, evaluatedWith: nil)
        wait(for: [shown], timeout: 5)
        XCTAssertTrue(last.isHittable)
    }

    func testTabsSwitch() {
        let app = launch("settings-plugins-loaded")
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Compare with Main"].waitForExistence(timeout: 10))
        tab("General", in: app).click()
        XCTAssertTrue(app.staticTexts["Naming"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Compare with Main"].exists)
        tab("Plugins", in: app).click()
        XCTAssertTrue(app.staticTexts["Compare with Main"].waitForExistence(timeout: 5))
    }

    /// The fixture's plugin names its command after how often it was loaded.
    func testButtonAndMenuItemReloadThePlugins() {
        let app = launch("settings-plugins-reload")
        defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["Loaded 1"].waitForExistence(timeout: 10))
        app.buttons["Reload"].click()
        XCTAssertTrue(app.staticTexts["Loaded 2"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Loaded 1"].exists)
        app.menuBars.menuBarItems["Quetzal"].click()
        app.menuItems["Reload Plugins"].click()
        XCTAssertTrue(app.staticTexts["Loaded 3"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Loaded 2"].exists)
    }

    private func tab(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@", title, title)).firstMatch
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
