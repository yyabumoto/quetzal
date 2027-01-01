import AppKit
import XCTest

@MainActor
final class ScreenshotTests: XCTestCase {
    @MainActor
    private struct Condition {
        let holds: () -> Bool
        static func exists(_ element: XCUIElement) -> Self { Self { element.exists } }
        static func enabled(_ element: XCUIElement) -> Self { Self { element.exists && element.isEnabled } }
        static func disabled(_ element: XCUIElement) -> Self { Self { element.exists && !element.isEnabled } }
        /// Enabled and in view, so that a click reaches it without scrolling.
        static func clickable(_ element: XCUIElement) -> Self { Self { element.exists && element.isEnabled && element.isHittable } }
        static func absent(_ element: XCUIElement) -> Self { Self { !element.exists } }
    }

    private static let progressReply =
        "The empty state uses ContentUnavailableView with an Open Repository button. I'll add a test for it next."

    func testNoRepositoryLight() { captureNoRepository("light") }
    func testNoRepositoryDark() { captureNoRepository("dark") }
    func testWorktreeSelectedLight() { captureWorktreeSelected("light") }
    func testWorktreeSelectedDark() { captureWorktreeSelected("dark") }
    func testNewWorktreeLight() { captureNewWorktree("light") }
    func testNewWorktreeDark() { captureNewWorktree("dark") }
    func testNewWorktreeUnavailableLight() { captureNewWorktreeUnavailable("light") }
    func testNewWorktreeUnavailableDark() { captureNewWorktreeUnavailable("dark") }
    func testWorktreeMenuLight() { captureWorktreeMenu("light") }
    func testWorktreeMenuDark() { captureWorktreeMenu("dark") }
    func testMainWorktreeUnknownLight() { captureMainWorktreeUnknown("light") }
    func testMainWorktreeUnknownDark() { captureMainWorktreeUnknown("dark") }
    func testFolderMenuLight() { captureFolderMenu("light") }
    func testFolderMenuDark() { captureFolderMenu("dark") }
    func testStartingLight() { captureStarting("light") }
    func testStartingDark() { captureStarting("dark") }
    func testStartupFailedLight() { captureStartupFailed("light") }
    func testStartupFailedDark() { captureStartupFailed("dark") }
    func testRemovingLight() { captureRemoving("light") }
    func testRemovingDark() { captureRemoving("dark") }
    func testRemovalFailedLight() { captureRemovalFailed("light") }
    func testRemovalFailedDark() { captureRemovalFailed("dark") }
    func testWorktreeKeptLight() { captureWorktreeKept("light") }
    func testWorktreeKeptDark() { captureWorktreeKept("dark") }
    func testSetupSmallWindowLight() { captureSetupSmallWindow("light") }
    func testSetupSmallWindowDark() { captureSetupSmallWindow("dark") }
    func testSessionInProgressLight() { captureSessionInProgress("light") }
    func testSessionInProgressDark() { captureSessionInProgress("dark") }
    func testPendingApprovalLight() { capturePendingApproval("light") }
    func testPendingApprovalDark() { capturePendingApproval("dark") }
    func testPendingApprovalInvisibleCharactersLight() { capturePendingApprovalInvisibleCharacters("light") }
    func testPendingApprovalInvisibleCharactersDark() { capturePendingApprovalInvisibleCharacters("dark") }
    func testPendingApprovalLineBreaksLight() { capturePendingApprovalLineBreaks("light") }
    func testPendingApprovalLineBreaksDark() { capturePendingApprovalLineBreaks("dark") }
    func testToolApprovalCommandLight() { captureToolApprovalCommand("light") }
    func testToolApprovalCommandDark() { captureToolApprovalCommand("dark") }
    func testToolApprovalFileLight() { captureToolApprovalFile("light") }
    func testToolApprovalFileDark() { captureToolApprovalFile("dark") }
    func testToolApprovalSmallWindowLight() { captureToolApprovalSmallWindow("light") }
    func testToolApprovalSmallWindowDark() { captureToolApprovalSmallWindow("dark") }
    func testToolApprovalsWaitingLight() { captureToolApprovalsWaiting("light") }
    func testToolApprovalsWaitingDark() { captureToolApprovalsWaiting("dark") }
    func testToolApprovalInvisibleCharactersLight() { captureToolApprovalInvisibleCharacters("light") }
    func testToolApprovalInvisibleCharactersDark() { captureToolApprovalInvisibleCharacters("dark") }
    func testToolApprovalLongWordLight() { captureToolApprovalLongWord("light") }
    func testToolApprovalLongWordDark() { captureToolApprovalLongWord("dark") }
    func testToolApprovalNamesLight() { captureToolApprovalNames("light") }
    func testToolApprovalNamesDark() { captureToolApprovalNames("dark") }
    func testErrorNoticeLight() { captureErrorNotice("light") }
    func testErrorNoticeDark() { captureErrorNotice("dark") }
    func testSettingsLight() { captureSettings("light") }
    func testSettingsDark() { captureSettings("dark") }
    func testSeveralRepositoriesLight() { captureSeveralRepositories("light") }
    func testSeveralRepositoriesDark() { captureSeveralRepositories("dark") }
    func testRepositoryAddedLight() { captureRepositoryAdded("light") }
    func testRepositoryAddedDark() { captureRepositoryAdded("dark") }
    func testRepositoryUnreadableLight() { captureRepositoryUnreadable("light") }
    func testRepositoryUnreadableDark() { captureRepositoryUnreadable("dark") }
    func testRepositoryLoadingLight() { captureRepositoryLoading("light") }
    func testRepositoryLoadingDark() { captureRepositoryLoading("dark") }
    func testRemoveRepositoryLight() { captureRemoveRepository("light") }
    func testRemoveRepositoryDark() { captureRemoveRepository("dark") }
    func testSessionRunningLight() { captureSessionRunning("light") }
    func testSessionRunningDark() { captureSessionRunning("dark") }
    func testNewSessionLight() { captureNewSession("light") }
    func testNewSessionDark() { captureNewSession("dark") }
    func testSessionDisconnectedLight() { captureSessionDisconnected("light") }
    func testSessionDisconnectedDark() { captureSessionDisconnected("dark") }
    func testSessionRestoredLight() { captureSessionRestored("light") }
    func testSessionRestoredDark() { captureSessionRestored("dark") }
    func testMarkdownReplyLight() { captureMarkdownReply("light", narrow: false) }
    func testMarkdownReplyDark() { captureMarkdownReply("dark", narrow: false) }
    func testMarkdownReplyNarrowLight() { captureMarkdownReply("light", narrow: true) }
    func testMarkdownReplyNarrowDark() { captureMarkdownReply("dark", narrow: true) }
    func testReusedWorktreePathLight() { captureReusedWorktreePath("light") }
    func testReusedWorktreePathDark() { captureReusedWorktreePath("dark") }
    func testHistoryUnavailableLight() { captureHistoryUnavailable("light") }
    func testHistoryUnavailableDark() { captureHistoryUnavailable("dark") }
    func testHistoryLoadingLight() { captureHistoryLoading("light") }
    func testHistoryLoadingDark() { captureHistoryLoading("dark") }
    func testSessionResumingLight() { captureSessionResuming("light") }
    func testSessionResumingDark() { captureSessionResuming("dark") }
    func testCloseSessionLight() { captureCloseSession("light") }
    func testCloseSessionDark() { captureCloseSession("dark") }
    func testTerminalOpenLight() { captureTerminalOpen("light") }
    func testTerminalOpenDark() { captureTerminalOpen("dark") }
    func testTerminalExitedLight() { captureTerminalExited("light") }
    func testTerminalExitedDark() { captureTerminalExited("dark") }
    func testTerminalFailedLight() { captureTerminalFailed("light") }
    func testTerminalFailedDark() { captureTerminalFailed("dark") }
    func testTerminalElsewhereLight() { captureTerminalElsewhere("light") }
    func testTerminalElsewhereDark() { captureTerminalElsewhere("dark") }
    func testCloseTerminalLight() { captureCloseTerminal("light") }
    func testCloseTerminalDark() { captureCloseTerminal("dark") }
    func testCommandNotRunLight() { captureCommandNotRun("light") }
    func testCommandNotRunDark() { captureCommandNotRun("dark") }
    func testCommandInvisibleCharactersLight() { captureCommandInvisibleCharacters("light") }
    func testCommandInvisibleCharactersDark() { captureCommandInvisibleCharacters("dark") }
    func testCommandRunningLight() { captureCommandRunning("light") }
    func testCommandRunningDark() { captureCommandRunning("dark") }
    func testCommandLongOutputLight() { captureCommandLongOutput("light") }
    func testCommandLongOutputDark() { captureCommandLongOutput("dark") }
    func testCommandInTerminalLight() { captureCommandInTerminal("light") }
    func testCommandInTerminalDark() { captureCommandInTerminal("dark") }
    func testCommandFinishedLight() { captureCommandFinished("light") }
    func testCommandFinishedDark() { captureCommandFinished("dark") }
    func testCommandWaitingLight() { captureCommandWaiting("light") }
    func testCommandWaitingDark() { captureCommandWaiting("dark") }
    func testCommandStoppedLight() { captureCommandStopped("light") }
    func testCommandStoppedDark() { captureCommandStopped("dark") }
    func testCommandCouldntStartLight() { captureCommandCouldntStart("light") }
    func testCommandCouldntStartDark() { captureCommandCouldntStart("dark") }
    func testSettingsFolderChosenLight() { captureSettingsFolderChosen("light") }
    func testSettingsFolderChosenDark() { captureSettingsFolderChosen("dark") }
    func testSettingsFolderInWorktreeLight() { captureSettingsFolderInWorktree("light") }
    func testSettingsFolderInWorktreeDark() { captureSettingsFolderInWorktree("dark") }
    func testSettingsFolderMainWorktreeLight() { captureSettingsFolderMainWorktree("light") }
    func testSettingsFolderMainWorktreeDark() { captureSettingsFolderMainWorktree("dark") }
    func testNewWorktreeFolderChosenLight() { captureNewWorktreeFolderChosen("light") }
    func testNewWorktreeFolderChosenDark() { captureNewWorktreeFolderChosen("dark") }
    func testNewWorktreeFolderMissingLight() { captureNewWorktreeFolderMissing("light") }
    func testNewWorktreeFolderMissingDark() { captureNewWorktreeFolderMissing("dark") }
    func testClaudeCodeSetupLight() { captureClaudeCodeSetup("light") }
    func testClaudeCodeSetupDark() { captureClaudeCodeSetup("dark") }
    func testClaudeCodeRunningLight() { captureClaudeCodeRunning("light") }
    func testClaudeCodeRunningDark() { captureClaudeCodeRunning("dark") }
    func testThinkingInProgressLight() { captureThinkingInProgress("light") }
    func testThinkingInProgressDark() { captureThinkingInProgress("dark") }
    func testToolCallsFinishedLight() { captureToolCallsFinished("light") }
    func testToolCallsFinishedDark() { captureToolCallsFinished("dark") }
    func testToolCallsInterruptedLight() { captureToolCallsInterrupted("light") }
    func testToolCallsInterruptedDark() { captureToolCallsInterrupted("dark") }
    func testFolderSelectedLight() { captureFolderSelected("light") }
    func testFolderSelectedDark() { captureFolderSelected("dark") }
    func testFolderSessionLight() { captureFolderSession("light") }
    func testFolderSessionDark() { captureFolderSession("dark") }
    func testRemoveFolderLight() { captureRemoveFolder("light") }
    func testRemoveFolderDark() { captureRemoveFolder("dark") }
    func testTextWidthNarrowLight() { captureTextWidth("narrow", "light") }
    func testTextWidthNarrowDark() { captureTextWidth("narrow", "dark") }
    func testTextWidthNormalLight() { captureTextWidth("normal", "light") }
    func testTextWidthNormalDark() { captureTextWidth("normal", "dark") }
    func testTextWidthWideLight() { captureTextWidth("wide", "light") }
    func testTextWidthWideDark() { captureTextWidth("wide", "dark") }
    func testTextWidthFullLight() { captureTextWidth("full", "light") }
    func testTextWidthFullDark() { captureTextWidth("full", "dark") }

    func testModelMenuLight() { captureModelMenu("light") }
    func testModelMenuDark() { captureModelMenu("dark") }

    func testEffortMenuLight() { captureEffortMenu("light") }
    func testEffortMenuDark() { captureEffortMenu("dark") }

    func testModeMenuLight() { captureModeMenu("light") }
    func testModeMenuDark() { captureModeMenu("dark") }

    func testModeMenuNothingChosenLight() { captureModeMenuNothingChosen("light") }
    func testModeMenuNothingChosenDark() { captureModeMenuNothingChosen("dark") }

    func testPluginAlertLight() { capturePluginAlert("light") }
    func testPluginAlertDark() { capturePluginAlert("dark") }
    func testSettingsPluginsEmptyLight() { captureSettingsPluginsEmpty("light") }
    func testSettingsPluginsEmptyDark() { captureSettingsPluginsEmpty("dark") }
    func testSettingsPluginsLoadedLight() { captureSettingsPluginsLoaded("light") }
    func testSettingsPluginsLoadedDark() { captureSettingsPluginsLoaded("dark") }
    func testSettingsPluginsFailedLight() { captureSettingsPluginsFailed("light") }
    func testSettingsPluginsFailedDark() { captureSettingsPluginsFailed("dark") }
    func testSettingsPluginsKeyLeftOutLight() { captureSettingsPluginsKeyLeftOut("light") }
    func testSettingsPluginsKeyLeftOutDark() { captureSettingsPluginsKeyLeftOut("dark") }
    func testSettingsPluginsLoadingLight() { captureSettingsPluginsLoading("light") }
    func testSettingsPluginsLoadingDark() { captureSettingsPluginsLoading("dark") }
    func testSettingsPluginsFolderUnreadableLight() { captureSettingsPluginsFolderUnreadable("light") }
    func testSettingsPluginsFolderUnreadableDark() { captureSettingsPluginsFolderUnreadable("dark") }

    private func captureNoRepository(_ appearance: String) {
        capture("no-repository", appearance) { app in
            [.exists(app.buttons["Open Folder…"]),
             .exists(app.staticTexts["Open a folder to start a session."]),
             .disabled(app.buttons["Send"])]
        }
    }

    private func captureWorktreeSelected(_ appearance: String) {
        capture("worktree-selected", appearance) { app in
            [.exists(app.staticTexts["/Users/example/Developer/quetzal"]), .enabled(app.buttons["Send"]), .absent(app.buttons["Start Session"]),
             .enabled(composerMenu("Model[, ]+gpt-5\\.5", in: app)), .enabled(composerMenu("Effort[, ]+medium", in: app)),
             .absent(modeMenu(in: app))]
        }
    }

    private func captureClaudeCodeSetup(_ appearance: String) {
        capture("claude-code-setup", appearance) { app in
            [.exists(app.staticTexts["/Users/example/Developer/quetzal"]), .enabled(app.buttons["Send"]),
             .enabled(composerMenu("Model", in: app)), .enabled(composerMenu("Effort", in: app)),
             .enabled(modeMenu(showing: "", in: app))]
        }
    }

    private func captureClaudeCodeRunning(_ appearance: String) {
        capture("claude-code-running", appearance) { app in
            [.exists(app.staticTexts[Self.copyReply]), .enabled(app.buttons["Interrupt"]),
             .enabled(composerMenu("Model[, ]+opus", in: app)), .enabled(composerMenu("Effort[, ]+high", in: app)),
             .enabled(modeMenu(showing: "[, ]+Auto", in: app)), requestRuns(in: app), .absent(app.staticTexts["Running…"])]
        }
    }

    func testChoosingInASessionUpdatesTheMenus() {
        continueAfterFailure = false
        for (scenario, reply, model, effort) in [
            ("claude-code-running", Self.copyReply, "sonnet", "low"),
            ("session-in-progress", Self.progressReply, "gpt-6-sol", "high")
        ] {
            let app = launch(scenario, "light")
            // The setup screen, shown until the fixture is ready, has the same menus.
            XCTAssertTrue(app.staticTexts[reply].waitForExistence(timeout: 10), "\(scenario) did not show its session.")
            for (title, item) in [("Model", model), ("Effort", effort)] {
                choose(item, from: title, in: app)
                XCTAssertTrue(composerMenu("\(title)[, ]+\(item)", in: app).waitForExistence(timeout: 5),
                              "The closed \(title) menu in \(scenario) doesn't show \(item).")
            }
            app.terminate()
        }
    }

    private func captureThinkingInProgress(_ appearance: String) {
        capture("thinking-in-progress", appearance) { app in
            [.exists(element(showing: Self.thinking, in: app)), .exists(element(showing: "swift test --filter SettingsTests", in: app)),
             .enabled(app.buttons["Interrupt"]), requestRuns(in: app), .absent(app.staticTexts["Running…"])]
        }
    }

    private func captureToolCallsFinished(_ appearance: String) {
        capture("tool-calls-finished", appearance) { app in
            [.exists(element(showing: "Executed 12 tests, with 0 failures", in: app)), .exists(element(showing: "Failed", in: app)),
             .exists(element(showing: "Giving each case its own suite fixes it.", in: app)), .exists(app.buttons["Send"]),
             .absent(element(showing: Self.thinking, in: app)), .absent(app.buttons["Run"]), noProgress(in: app)]
        }
    }

    private func captureToolCallsInterrupted(_ appearance: String) {
        capture("tool-calls-interrupted", appearance) { app in
            [.exists(element(showing: Self.thinking, in: app)), .exists(element(showing: "Declined", in: app)),
             .exists(element(showing: "Stopped", in: app)), .exists(app.staticTexts["Turn interrupted."]), noProgress(in: app)]
        }
    }

    /// Part of the thinking in the scenarios with thinking and tool calls.
    private static let thinking = "The test fails only when the suite runs in parallel"

    /// Any element whose text contains text. A disclosure group can merge the texts of its title into one element.
    private func element(showing text: String, in app: XCUIApplication) -> XCUIElement {
        // CONTAINS raises an exception for a number, which other elements can have as their value. On macOS 26 the query
        // then times out.
        app.windows.firstMatch.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR title CONTAINS %@ OR (elementType == %lu AND value CONTAINS %@)",
            text, text, XCUIElement.ElementType.staticText.rawValue, text)).firstMatch
    }

    /// The progress indicator above the composer. It can appear as either kind of indicator.
    private func requestRuns(in app: XCUIApplication) -> Condition {
        Condition { app.progressIndicators["RequestRunning"].exists || app.activityIndicators["RequestRunning"].exists }
    }

    private func noProgress(in app: XCUIApplication) -> Condition {
        Condition { app.progressIndicators.count == 0 && app.activityIndicators.count == 0 }
    }

    /// The Mode menu whose label is "Mode" followed by a match of the regular expression mode. By default any mode
    /// matches, but not the Model menu.
    private func modeMenu(showing mode: String = "([, ].*)?", in app: XCUIApplication) -> XCUIElement {
        composerMenu("Mode" + mode, in: app)
    }

    /// The menu below the composer whose label matches the regular expression label.
    private func composerMenu(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label MATCHES %@ OR title MATCHES %@", label, label)).firstMatch
    }

    private func captureModelMenu(_ appearance: String) {
        captureComposerMenu("Model", choosing: "sonnet", among: ["opus", "sonnet", "haiku"], appearance)
    }

    private func captureEffortMenu(_ appearance: String) {
        captureComposerMenu("Effort", choosing: "medium", among: ["low", "medium", "high"], appearance)
    }

    private func captureModeMenu(_ appearance: String) {
        captureComposerMenu("Mode", choosing: "Auto", among: Self.modes, appearance)
    }

    private func captureModeMenuNothingChosen(_ appearance: String) {
        capture("claude-code-setup", appearance, named: "mode-menu-nothing-chosen",
                opening: { self.modeMenu(showing: "", in: $0) }) { app in
            Self.modes.map { .enabled(app.menuItems[$0]) }
        }
    }

    private static let modes = ["Default", "Auto", "Accept Edits", "Plan"]

    /// Chooses item in a menu below the composer and opens the menu again. The setup screen is used because its menus
    /// open inside the window. The checkmark is only in the screenshot: XCUIElement doesn't tell whether an item has one.
    private func captureComposerMenu(_ title: String, choosing item: String, among items: [String], _ appearance: String) {
        capture("claude-code-setup", appearance, named: title.lowercased() + "-menu", opening: { app in
            self.choose(item, from: title, in: app)
            return self.composerMenu("\(title)[, ]+\(item)", in: app)
        }) { app in
            items.map { .enabled(app.menuItems[$0]) }
        }
    }

    /// Chooses item in the menu below the composer named title, whatever its current choice is.
    private func choose(_ item: String, from title: String, in app: XCUIApplication) {
        let menu = composerMenu("\(title)([, ].*)?", in: app)
        XCTAssertTrue(menu.waitForExistence(timeout: 10), "There is no \(title) menu.")
        menu.click()
        let choice = app.menuItems[item]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "The \(title) menu has no \(item).")
        choice.click()
    }

    private func captureNewWorktree(_ appearance: String) {
        capture("new-worktree", appearance) { app in
            [.exists(app.staticTexts[
                "Sending the first message creates a branch and worktree from origin/main, named from the message."]),
             .exists(app.staticTexts["~/.quetzal/worktrees/github.com/yyabumoto/quetzal"]),
             .enabled(app.buttons["Send"])]
        }
    }

    private static let chosenFolder = "/Volumes/Work/worktrees"

    private func captureNewWorktreeFolderChosen(_ appearance: String) {
        capture("new-worktree-folder-chosen", appearance) { app in
            [.exists(app.staticTexts[Self.chosenFolder]), .enabled(app.buttons["Send"])]
        }
    }

    private func captureNewWorktreeFolderMissing(_ appearance: String) {
        capture("new-worktree-folder-missing", appearance) { app in
            [.exists(staticText("Couldn't create the worktree: the folder \(Self.chosenFolder) no longer exists. "
                                + "Choose another folder in Settings, then send again.", in: app)),
             .enabled(app.buttons["Send"])]
        }
    }

    private func captureNewWorktreeUnavailable(_ appearance: String) {
        capture("new-worktree-unavailable", appearance) { app in
            [.exists(app.staticTexts[
                "This repository has no origin remote, so Quetzal can't create a worktree. Select an existing worktree."]),
             .disabled(app.buttons["Send"])]
        }
    }

    private func captureWorktreeMenu(_ appearance: String) {
        capture("worktree-menu", appearance, opening: { $0.windows.firstMatch.menuButtons["New Worktree"] }) { app in
            [.enabled(app.menuItems["quetzal-sidebar"]), .disabled(app.menuItems["quetzal-old-experiment"])]
        }
    }

    private func captureMainWorktreeUnknown(_ appearance: String) {
        capture("main-worktree-unknown", appearance) { app in
            [.exists(app.staticTexts["Git could not locate the main worktree. To select it, open its folder directly."]),
             .enabled(app.buttons["Send"])]
        }
    }

    private func captureFolderMenu(_ appearance: String) {
        capture("folder-menu", appearance, opening: { $0.windows.firstMatch.menuButtons["quetzal"] }) { app in
            [.enabled(app.menuItems["research"]), .disabled(app.menuItems["dotfiles"]),
             .disabled(app.menuItems["old-project"]), .enabled(app.menuItems["Open Folder…"])]
        }
    }

    /// The setup screen with its longest text in a window at its minimum size.
    private func captureSetupSmallWindow(_ appearance: String) {
        capture("setup-small-window", appearance) { app in
            [.exists(app.staticTexts[Self.launchFailure]), .enabled(app.buttons["Send"]),
             Condition { app.windows.firstMatch.frame.contains(app.buttons["Send"].frame) }]
        }
    }

    private func captureStarting(_ appearance: String) {
        capture("starting", appearance) { app in
            [.exists(app.staticTexts["Creating feat/copy-agent-message…"]), .enabled(app.buttons["Cancel"])]
        }
    }

    private func captureStartupFailed(_ appearance: String) {
        capture("startup-failed", appearance) { app in
            [.exists(app.staticTexts["Couldn't create the worktree: fatal: invalid reference: origin/main"]),
             .enabled(app.buttons["Send"])]
        }
    }

    private static let newWorktree = 
        "/Users/example/.quetzal/worktrees/github.com/yyabumoto/quetzal/copy-agent-message"
    private static let launchFailure = "Codex exited: error: not signed in"

    private func captureRemoving(_ appearance: String) {
        capture("removing", appearance) { app in
            [.exists(app.staticTexts["Removing feat/copy-agent-message…"]), .absent(app.buttons["Cancel"]),
             .disabled(app.buttons["Send"])]
        }
    }

    private func captureRemovalFailed(_ appearance: String) {
        capture("removal-failed", appearance) { app in
            [.exists(app.staticTexts[Self.launchFailure]),
             .exists(staticText("Couldn't remove \(Self.newWorktree) and branch feat/copy-agent-message: "
                                + "error: failed to delete '\(Self.newWorktree)': Permission denied", in: app)),
             .enabled(app.buttons["Send"])]
        }
    }

    private func captureWorktreeKept(_ appearance: String) {
        capture("worktree-kept", appearance) { app in
            [.exists(app.staticTexts[Self.launchFailure]),
             .exists(staticText("Kept \(Self.newWorktree) and branch feat/copy-agent-message because the worktree "
                                + "has changes.", in: app)),
             .enabled(app.buttons["Send"])]
        }
    }

    /// The static text showing text. Subscripting staticTexts rejects identifiers longer than 128 characters.
    private func staticText(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
    }

    private func captureSessionInProgress(_ appearance: String) {
        capture("session-in-progress", appearance) { app in
            [.exists(app.staticTexts[Self.progressReply]), .exists(app.buttons["Send"]), .absent(app.buttons["Interrupt"]),
             .enabled(composerMenu("Model[, ]+gpt-5\\.5", in: app)), .enabled(composerMenu("Effort[, ]+medium", in: app)),
             .absent(modeMenu(in: app))]
        }
    }

    private func capturePendingApproval(_ appearance: String) {
        capture("pending-approval", appearance) { app in
            [.enabled(app.buttons["Allow"]), .enabled(app.buttons["Interrupt"])]
        }
    }

    private func capturePendingApprovalInvisibleCharacters(_ appearance: String) {
        capture("pending-approval-invisible-characters", appearance) { app in
            [.enabled(app.buttons["Allow"]), .exists(output(#"rm a\u{202E}txt.b"#, in: app))]
        }
    }

    private func capturePendingApprovalLineBreaks(_ appearance: String) {
        capture("pending-approval-line-breaks", appearance) { app in
            [.enabled(app.buttons["Allow"]), .exists(output("ls\nWorking directory: /x", in: app))]
        }
    }

    private func captureToolApprovalCommand(_ appearance: String) {
        capture("tool-approval-command", appearance) { app in
            [.clickable(app.buttons["Allow"]), .clickable(app.buttons["Decline"]),
             .exists(request(showing: "dangerouslyDisableSandbox: true", in: app)),
             .exists(request(showing: "run_in_background: true", in: app)), .absent(app.staticTexts[Self.scrollHint])]
        }
    }

    private func captureToolApprovalFile(_ appearance: String) {
        capture("tool-approval-file", appearance) { app in
            [.clickable(app.buttons["Allow"]), .exists(request(showing: "final class SettingsTests: XCTestCase {", in: app)),
             .exists(app.staticTexts[Self.scrollHint])]
        }
    }

    private func captureToolApprovalSmallWindow(_ appearance: String) {
        capture("tool-approval-small-window", appearance) { app in
            [.clickable(app.buttons["Allow"]), .exists(request(showing: "dangerouslyDisableSandbox: true", in: app)),
             Condition {
                 let title = app.staticTexts["Run command"]
                 return title.exists && title.isHittable
             }]
        }
    }

    private func captureToolApprovalsWaiting(_ appearance: String) {
        capture("tool-approvals-waiting", appearance) { app in
            [.clickable(app.buttons["Allow"]), .exists(request(showing: "xcodebuild test -scheme Quetzal", in: app)),
             .exists(app.staticTexts["1 more request is waiting."])]
        }
    }

    private func captureToolApprovalInvisibleCharacters(_ appearance: String) {
        capture("tool-approval-invisible-characters", appearance) { app in
            [.clickable(app.buttons["Allow"]), .exists(output(#"Use mcp__files__write\u{200B}"#, in: app)),
             .exists(request(showing: #"/a\u{202E}txt.b"#, in: app))]
        }
    }

    private func captureToolApprovalLongWord(_ appearance: String) {
        let word = String(repeating: "internationalizationconfiguration", count: 4)
        capture("tool-approval-long-word", appearance) { app in
            [.clickable(app.buttons["Allow"]), .exists(output("Use mcp__files__" + word, in: app)),
             .exists(request(showing: "/" + word, in: app))]
        }
    }

    private func captureToolApprovalNames(_ appearance: String) {
        capture("tool-approval-names", appearance) { app in
            [.clickable(app.buttons["Allow"]), .exists(request(showing: "Skill: deploy\nArguments: --prod", in: app)),
             .exists(request(showing: "Blocked path: /x\nBlocked path: /Users/example/.ssh", in: app))]
        }
    }

    private static let scrollHint = "Scroll to see all of it."

    /// The content of a tool approval's card containing text, also where it isn't scrolled into view.
    private func request(showing text: String, in app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.textViews.matching(NSPredicate(format: "value CONTAINS %@", text)).firstMatch
    }

    private func captureErrorNotice(_ appearance: String) {
        capture("error-notice", appearance) { app in
            [.exists(app.staticTexts["The Codex connection closed."]), .exists(app.buttons["Send"])]
        }
    }

    private func captureSettings(_ appearance: String) {
        capture("settings", appearance) { app in
            [.exists(app.staticTexts["Naming"]),
             .exists(app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "haiku")).firstMatch),
             .exists(app.staticTexts["~/.quetzal/worktrees"]), .disabled(app.buttons["Use Default"]),
             .exists(app.staticTexts["Appearance"]),
             .exists(app.staticTexts["Updates"]), .exists(app.staticTexts["Automatically check for updates"]),
             .enabled(onlyToggle(in: app)), .exists(pluginsTab(in: app))]
        }
    }

    /// The only toggle in Settings. Its name is a separate text, so it can't be found by name. It can appear as a
    /// switch or as a checkbox.
    private func onlyToggle(in app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.descendants(matching: .any).matching(NSPredicate(
            format: "elementType == %lu OR elementType == %lu",
            XCUIElement.ElementType.switch.rawValue, XCUIElement.ElementType.checkBox.rawValue)).firstMatch
    }

    private func captureSettingsFolderChosen(_ appearance: String) {
        capture("settings-folder-chosen", appearance) { app in
            [.exists(app.staticTexts[Self.chosenFolder]), .enabled(app.buttons["Use Default"]),
             .exists(pluginsTab(in: app))]
        }
    }

    private func captureSettingsFolderInWorktree(_ appearance: String) {
        captureFolderWarning("settings-folder-in-worktree", appearance,
                             title: "Use a folder inside the worktree “fix-login”?",
                             message: "Removing “fix-login” can also delete the worktrees created in this folder, "
                                 + "including uncommitted changes.")
    }

    private func captureSettingsFolderMainWorktree(_ appearance: String) {
        captureFolderWarning("settings-folder-main-worktree", appearance,
                             title: "Use the main worktree of “quetzal”?",
                             message: "New worktrees will be created next to the repository's files and appear as "
                                 + "untracked folders in Git.")
    }

    /// The previous location stays visible below the alert.
    private func captureFolderWarning(_ scenario: String, _ appearance: String, title: String, message: String) {
        capture(scenario, appearance) { app in
            [.exists(staticText(title, in: app)), .exists(staticText(message, in: app)),
             .enabled(app.windows.firstMatch.buttons["Use Folder"]), .enabled(app.windows.firstMatch.buttons["Cancel"]),
             .exists(app.staticTexts["~/.quetzal/worktrees"]), .disabled(app.buttons["Use Default"]),
             .exists(pluginsTab(in: app))]
        }
    }

    private func capturePluginAlert(_ appearance: String) {
        capture("plugin-alert", appearance, of: { $0.dialogs.firstMatch }) { app in
            [.exists(staticText("Couldn't load the plugin “review”", in: app)),
             .exists(staticText("~/.quetzal/plugins/review/init.lua, line 3\n<name> expected near '='", in: app)),
             .enabled(app.dialogs.firstMatch.buttons["OK"]), .absent(app.staticTexts["Couldn't load the plugin “notes”"]),
             .absent(app.staticTexts["Closing this window"])]
        }
    }

    private func captureSettingsPluginsEmpty(_ appearance: String) {
        capture("settings-plugins-empty", appearance) { app in
            [.exists(app.staticTexts["No Plugins"])] + pluginButtons(in: app)
        }
    }

    private func captureSettingsPluginsLoaded(_ appearance: String) {
        capture("settings-plugins-loaded", appearance) { app in
            [.exists(app.staticTexts["Compare with Main"]), .exists(app.staticTexts["branches.compare"]),
             .exists(app.staticTexts["cmd-shift-b"]), .exists(app.staticTexts["cmd-shift-n, n (sidebar, transcript)"])]
                + pluginButtons(in: app)
        }
    }

    private func captureSettingsPluginsFailed(_ appearance: String) {
        capture("settings-plugins-failed", appearance) { app in
            [.exists(staticText("Couldn't load this plugin.\n~/.quetzal/plugins/review/init.lua, line 3\n"
                                + "<name> expected near '='", in: app)),
             .exists(app.staticTexts["Add Note"])] + pluginButtons(in: app)
        }
    }

    private func captureSettingsPluginsKeyLeftOut(_ appearance: String) {
        capture("settings-plugins-key-left-out", appearance) { app in
            [.exists(staticText("~/.quetzal/plugins/review/init.lua, line 8\n“cmd-shift-r” doesn't run “review.open”, "
                                + "because the plugin “alpha” already uses this key.", in: app)),
             .exists(app.staticTexts["Open Review"]), .exists(app.staticTexts["cmd-shift-r"])] + pluginButtons(in: app)
        }
    }

    private func captureSettingsPluginsLoading(_ appearance: String) {
        capture("settings-plugins-loading", appearance) { app in
            [.exists(element(named: "Loading plugin…", in: app)),.exists(app.staticTexts["Add Note"]),
             Condition { app.progressIndicators.count + app.activityIndicators.count > 0 }] + pluginButtons(in: app)
        }
    }

    private func captureSettingsPluginsFolderUnreadable(_ appearance: String) {
        capture("settings-plugins-folder-unreadable", appearance) { app in
            [.exists(output("Couldn't read the plugins folder: ", in: app)), .exists(app.staticTexts["No Plugins"])]
                + pluginButtons(in: app)
        }
    }

    private func pluginButtons(in app: XCUIApplication) -> [Condition] {
        [.enabled(app.buttons["Open Plugins Folder"]), .enabled(app.buttons["Reload"])]
    }

    /// The Plugins tab of Settings, while General is shown.
    private func pluginsTab(in app: XCUIApplication) -> XCUIElement { element(named: "Plugins", in: app) }

    /// The element of any type, such as a tab or a spinner, whose label or title is name.
    private func element(named name: String, in app: XCUIApplication) -> XCUIElement {
        app.windows.firstMatch.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@ OR title == %@", name, name)).firstMatch
    }

    private func captureSeveralRepositories(_ appearance: String) {
        capture("several-repositories", appearance) { app in
            [.exists(app.staticTexts["dotfiles"]), .exists(app.staticTexts["site"]),
             .exists(app.staticTexts["/Users/example/Developer/quetzal-sidebar"])]
        }
    }

    private func captureRepositoryAdded(_ appearance: String) {
        capture("repository-added", appearance) { app in
            [.exists(app.staticTexts["notes"]),
             .exists(app.staticTexts[
                "Sending the first message creates a branch and worktree from origin/main, named from the message."])]
        }
    }

    private func captureRepositoryUnreadable(_ appearance: String) {
        capture("repository-unreadable", appearance) { app in
            [.exists(app.staticTexts[
                "Couldn't open /Users/example/Developer/old-project: the folder no longer exists."])]
        }
    }

    private func captureRepositoryLoading(_ appearance: String) {
        capture("repository-loading", appearance) { app in
            [.exists(app.staticTexts["dotfiles"]),
             Condition { app.progressIndicators.count + app.activityIndicators.count > 0 }]
        }
    }

    private func captureRemoveRepository(_ appearance: String) {
        capture("remove-repository", appearance) { app in
            [.enabled(app.windows.firstMatch.buttons["Remove"])]
        }
    }

    private func captureFolderSelected(_ appearance: String) {
        capture("folder-selected", appearance) { app in
            [.exists(app.staticTexts["~/Documents/notes"]), .enabled(app.buttons["Send"])]
        }
    }

    private func captureFolderSession(_ appearance: String) {
        capture("folder-session", appearance) { app in
            [.exists(app.staticTexts["/Volumes/Work/research"]),
             .exists(app.staticTexts["The folder has notes from three interviews. All three people ask for a faster search."])]
        }
    }

    private func captureRemoveFolder(_ appearance: String) {
        capture("remove-folder", appearance) { app in
            [.exists(staticText("A session is running or starting in this folder. Removing it stops those sessions. "
                                + "They return with their history when you open the folder again before quitting "
                                + "Quetzal. The folder isn't changed.", in: app)),
             .enabled(app.windows.firstMatch.buttons["Remove"])]
        }
    }

    private static let copyReply =
        "I'll add a Copy button to the agent message row in ChatView.swift and copy the text with NSPasteboard."
    private static let firstReply =
        "There are three open issues: the sidebar empty state, the status line layout, and screenshot capture."

    private func composer(_ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "placeholderValue == %@", "Message Codex")).firstMatch
    }

    private func captureSessionRunning(_ appearance: String) {
        capture("session-running", appearance) { app in
            [.exists(app.staticTexts[Self.copyReply]), .enabled(app.buttons["Interrupt"]),
             .exists(app.images["Waiting for Approval"]), .exists(app.images["Disconnected"]),
             .exists(app.staticTexts["Review PR #46"]), .exists(app.staticTexts["Update the shell prompt"])]
        }
    }

    private func captureNewSession(_ appearance: String) {
        capture("new-session", appearance) { app in
            [.exists(app.staticTexts[Self.newWorktree]), .enabled(app.buttons["Send"])]
        }
    }

    private func captureSessionDisconnected(_ appearance: String) {
        capture("session-disconnected", appearance) { app in
            // The only New Session buttons are the sidebar's, left of the composer.
            [.exists(app.staticTexts["The CLI disconnected. Sending a message resumes this session."]),
             .enabled(composer(app)), .exists(app.buttons["Send"]),
             
             Condition {
                 let buttons = app.windows.firstMatch.buttons.matching(identifier: "New Session").allElementsBoundByIndex
                 return buttons.allSatisfy { $0.frame.maxX < self.composer(app).frame.minX }
             }]
        }
    }

    private func captureSessionRestored(_ appearance: String) {
        capture("session-restored", appearance) { app in
            [.exists(app.staticTexts[Self.firstReply]), .enabled(composer(app)), .exists(app.buttons["Send"])]
        }
    }

    private func captureMarkdownReply(_ appearance: String, narrow: Bool) {
        capture(narrow ? "markdown-reply-narrow" : "markdown-reply", appearance) { app in
            var conditions: [Condition] = [
                .exists(app.staticTexts["Export a report"]),
                .enabled(app.buttons["Copy"]),
                .exists(output("let options = ExportOptions(", in: app)),
                .exists(app.staticTexts["Format"]),
                .exists(app.staticTexts[narrow ? "Claude" : "Codex"].firstMatch)
            ]
            if narrow {
                conditions.append(.exists(app.buttons["Send"]))
                conditions.append(Condition {
                    let frame = app.windows.firstMatch.frame
                    return abs(frame.width - 780) < 1 && frame.contains(app.buttons["Copy"].frame)
                        && frame.contains(app.buttons["Send"].frame)
                })
            }
            return conditions
        }
    }

    private func captureReusedWorktreePath(_ appearance: String) {
        capture("reused-worktree-path", appearance) { app in
            [.exists(app.staticTexts["Review the current worktree"]), .absent(app.staticTexts["Update the old project"])]
        }
    }

    private func captureHistoryUnavailable(_ appearance: String) {
        capture("history-unavailable", appearance) { app in
            [.exists(app.staticTexts["History Unavailable"]), .enabled(composer(app)), .exists(app.buttons["Send"])]
        }
    }

    private func captureHistoryLoading(_ appearance: String) {
        capture("history-loading", appearance) { app in
            [Condition { app.progressIndicators.count + app.activityIndicators.count > 0 },
             .disabled(composer(app)), .disabled(app.buttons["Send"])]
        }
    }

    private func captureSessionResuming(_ appearance: String) {
        capture("session-resuming", appearance) { app in
            [.exists(app.staticTexts["Resuming…"]), .disabled(composer(app)), .disabled(app.buttons["Send"])]
        }
    }

    private func captureCloseSession(_ appearance: String) {
        capture("close-session", appearance) { app in
            [.enabled(app.windows.firstMatch.buttons["Close Session"])]
        }
    }

    private func captureTerminalOpen(_ appearance: String) {
        capture("terminal-open", appearance) { app in
            [Condition { Self.terminalText(app).contains("nothing to commit, working tree clean") },
             .enabled(app.buttons["Hide Terminal"]), .enabled(app.buttons["Close Terminal"]),
             .absent(app.buttons["Restart Shell"])]
        }
    }

    private func captureTerminalExited(_ appearance: String) {
        capture("terminal-exited", appearance) { app in
            [.exists(app.staticTexts["The shell exited."]), .enabled(app.buttons["Restart Shell"]),
             Condition { Self.terminalText(app).contains("nothing to commit, working tree clean") }]
        }
    }

    private func captureTerminalFailed(_ appearance: String) {
        capture("terminal-failed", appearance) { app in
            [.exists(app.staticTexts[
                "Couldn't start the shell: Quetzal couldn't open a pseudo-terminal for /bin/zsh."]),
             .enabled(app.buttons["Restart Shell"]), .absent(app.textViews["Terminal"])]
        }
    }

    private func captureTerminalElsewhere(_ appearance: String) {
        capture("terminal-elsewhere", appearance) { app in
            [.exists(app.staticTexts["Terminal in Another Window"]), .enabled(app.buttons["Show Here"]),
             .absent(app.textViews["Terminal"])]
        }
    }

    private func captureCloseTerminal(_ appearance: String) {
        // The panel has a Close Terminal button too, so the confirmation is recognized by its message.
        capture("close-terminal", appearance) { app in
            [.exists(app.staticTexts[
                "A command is running in this terminal. Closing it ends the shell and the command."])]
        }
    }

    private func captureCommandNotRun(_ appearance: String) {
        capture("command-not-run", appearance) { app in
            [.enabled(app.buttons["Run"]), .disabled(app.buttons["Open in Terminal"]), .absent(app.buttons["Stop"])]
        }
    }

    private func captureCommandInvisibleCharacters(_ appearance: String) {
        capture("command-invisible-characters", appearance) { app in
            [.enabled(app.buttons["Run"]), .exists(output(#"rm a\u{202E}txt.b"#, in: app)),
             .exists(output(#"ls build\u{200B}"#, in: app))]
        }
    }

    private func captureCommandRunning(_ appearance: String) {
        capture("command-running", appearance) { app in
            [.enabled(app.buttons["Stop"]), .enabled(app.buttons["Open in Terminal"]), .exists(app.staticTexts["Running…"]),
             .exists(output("Building for debugging...", in: app)), .absent(app.buttons["Run"])]
        }
    }

    private func captureCommandLongOutput(_ appearance: String) {
        capture("command-long-output", appearance) { app in
            [.enabled(app.buttons["Stop"]), .exists(output("[42/118] Compiling Quetzal LoginView.swift", in: app))]
        }
    }

    private func captureCommandInTerminal(_ appearance: String) {
        capture("command-in-terminal", appearance) { app in
            [Condition { Self.terminalText(app).contains("package name: (site) docs") },
             .enabled(app.buttons["Show Shell"]), .absent(app.buttons["Close Terminal"])]
        }
    }

    private func captureCommandFinished(_ appearance: String) {
        capture("command-finished", appearance) { app in
            [.exists(app.staticTexts["Exit code 1"]),
             .exists(app.staticTexts["Sent the result of “swift package resolve…” (exit code 1)."]),
             .enabled(app.buttons["Interrupt"]), .enabled(composer(app)), .enabled(app.buttons["Run"])]
        }
    }

    private func captureCommandWaiting(_ appearance: String) {
        capture("command-waiting", appearance) { app in
            [.exists(app.staticTexts["Exit code 1. The result will be sent after the current request."]),
             .exists(app.staticTexts["I'll look at LogoutTests.swift first."]), .enabled(app.buttons["Interrupt"])]
        }
    }

    private func captureCommandStopped(_ appearance: String) {
        capture("command-stopped", appearance) { app in
            [.exists(app.staticTexts["Stopped. The result wasn't sent."]), .enabled(app.buttons["Run"])]
        }
    }

    private func captureCommandCouldntStart(_ appearance: String) {
        capture("command-couldnt-start", appearance) { app in
            [.exists(app.staticTexts[
                "Couldn't run the command: The folder /Users/example/Developer/quetzal no longer exists."]),
             .enabled(app.buttons["Run"])]
        }
    }

    private func captureTextWidth(_ width: String, _ appearance: String) {
        capture("text-width-\(width)", appearance) { app in
            [.enabled(app.buttons["Allow"]), .enabled(app.buttons["Interrupt"]), .enabled(app.buttons["Run"]),
             .exists(output("xcodebuild build -scheme Quetzal", in: app))]
        }
    }

    /// The static text containing text, for a command's output.
    private func output(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    private static func terminalText(_ app: XCUIApplication) -> String {
        let terminal = app.textViews["Terminal"]
        return terminal.exists ? terminal.value as? String ?? "" : ""
    }

    /// Keeps the caret drawn for longer than any test runs. It otherwise blinks once a second, so screenshots
    /// taken about half a second apart would all differ from the one before.
    private static let steadyCaret = ["-NSTextInsertionPointBlinkPeriodOn", "1000000",
                                      "-NSTextInsertionPointBlinkPeriodOff", "0"]

    private func launch(_ scenario: String, _ appearance: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-fixture", scenario, "--ui-appearance", appearance,
                               "--ui-test-runner", String(ProcessInfo.processInfo.processIdentifier),
                               "-ApplePersistenceIgnoreState", "YES"] + Self.steadyCaret
        app.launch()
        return app
    }

    /// name is the screenshot's name, by default the scenario. window finds the window to capture, by default the first
    /// one. menu finds a menu to open before waiting for the conditions.
    private func capture(_ scenario: String, _ appearance: String, named name: String? = nil,
                         of window: ((XCUIApplication) -> XCUIElement)? = nil,
                         opening menu: ((XCUIApplication) -> XCUIElement)? = nil,
                         until conditions: (XCUIApplication) -> [Condition]) {
        continueAfterFailure = false
        let name = name ?? scenario
        let app = launch(scenario, appearance)
        if let menu {
            let button = menu(app)
            XCTAssertTrue(button.waitForExistence(timeout: 10), "\(name)-\(appearance) has no menu to open")
            button.click()
        }
        XCTAssertTrue(waitUntilAll(conditions(app), timeout: 10),
                      "\(name)-\(appearance) did not reach its final state")
        let (png, settled, excluded) = settledScreenshot(of: window?(app) ?? app.windows.firstMatch, in: app, timeout: 5)
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = "\(name)-\(appearance)"
        attachment.lifetime = .keepAlways
        add(attachment)
        app.terminate()
        XCTAssertTrue(settled, "\(name)-\(appearance) kept changing for 5 seconds with \(excluded) progress frames "
                      + "excluded; the attached screenshot may be mid-animation")
    }

    // Conditions can hold while an animation is still drawing, such as the focus ring
    // shrinking onto the composer. Take screenshots until two in a row match, so the
    // capture shows the settled window. Spinning progress indicators never settle, so
    // their frames are left out of the comparison. An indeterminate spinner can appear as an
    // activity indicator rather than a progress indicator, so both are left out.
    private func settledScreenshot(
        of window: XCUIElement, in app: XCUIApplication, timeout: TimeInterval
    ) -> (png: Data, settled: Bool, excluded: Int) {
        // Query the spinners once: the conditions have already been met, and querying them
        // on every pass would slow each pass.
        let excluded = progressFrames(in: app)
        // Liquid Glass can reflect a spinner into neighboring surfaces. The reflected pixels changed
        // by at most three 8-bit channel levels in the starting-dark fixture.
        let tolerance = excluded.isEmpty ? 0 : 3
        let deadline = Date().addingTimeInterval(timeout)
        var previous: Data?
        while true {
            let screenshot = window.screenshot()
            let pixels = comparablePixels(of: screenshot, window: window.frame, excluding: excluded)
            if let pixels, let previous, pixelsMatch(pixels, previous, tolerance: tolerance) {
                return (screenshot.pngRepresentation, true, excluded.count)
            }
            guard Date() < deadline else { return (screenshot.pngRepresentation, false, excluded.count) }
            previous = pixels
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    /// The frames of the progress indicators, read from one snapshot. Asking each element for its frame fails the test
    /// when the indicator disappears in between.
    private func progressFrames(in app: XCUIApplication) -> [CGRect] {
        func frames(in element: any XCUIElementSnapshot) -> [CGRect] {
            let isProgress = [.progressIndicator, .activityIndicator].contains(element.elementType)
            return (isProgress ? [element.frame] : []) + element.children.flatMap(frames)
        }
        do {
            return frames(in: try app.snapshot())
        } catch {
            XCTFail("Couldn't read the progress indicators: \(error)")
            return []
        }
    }

    private func pixelsMatch(_ current: Data, _ previous: Data, tolerance: Int) -> Bool {
        if current == previous { return true }
        guard tolerance > 0, current.count == previous.count else { return false }
        return current.withUnsafeBytes { (currentBytes: UnsafeRawBufferPointer) in
            previous.withUnsafeBytes { (previousBytes: UnsafeRawBufferPointer) in
                for index in currentBytes.indices {
                    if abs(Int(currentBytes[index]) - Int(previousBytes[index])) > tolerance { return false }
                }
                return true
            }
        }
    }

    /// The screenshot's RGBA pixels with each excluded frame (in screen points) painted over. nil if the image can't be read.
    private func comparablePixels(of screenshot: XCUIScreenshot, window: CGRect, excluding frames: [CGRect]) -> Data? {
        guard let image = screenshot.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let scale = screenScale(at: window),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        for frame in frames {
            // Element frames are top-left based; the bitmap context is bottom-left based.
            let rect = frame.offsetBy(dx: -window.minX, dy: -window.minY).insetBy(dx: -2, dy: -2)
            context.fill(CGRect(x: rect.minX * scale, y: CGFloat(image.height) - rect.maxY * scale,
                                width: rect.width * scale, height: rect.height * scale))
        }
        guard let data = context.data else { return nil }
        return Data(bytes: data, count: image.height * image.width * 4)
    }

    /// The pixels per point of the screen showing most of window, or nil when none shows it. Dividing the
    /// screenshot's width by the window's doesn't give it: the part of a window beyond the screen's edge is missing
    /// from the screenshot.
    private func screenScale(at window: CGRect) -> CGFloat? {
        guard let primary = NSScreen.screens.first else { return nil }
        // Element frames are measured down from the top of the primary screen, and screen frames up from its bottom.
        let flipped = CGRect(x: window.minX, y: primary.frame.maxY - window.maxY, width: window.width, height: window.height)
        let shown = NSScreen.screens.map { screen -> (area: CGFloat, scale: CGFloat) in
            let part = screen.frame.intersection(flipped)
            return (part.width * part.height, screen.backingScaleFactor)
        }
        guard let best = shown.max(by: { $0.area < $1.area }), best.area > 0 else { return nil }
        return best.scale
    }

    // XCTNSPredicateExpectation stops evaluating a predicate once it holds, so separate
    // expectations could each be met at a different moment. Capture only after one pass
    // finds every condition true.
    private func waitUntilAll(_ conditions: [Condition], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if conditions.allSatisfy({ $0.holds() }) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return conditions.allSatisfy { $0.holds() }
    }
}
