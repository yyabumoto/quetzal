#if DEBUG
import SwiftUI
import XCTest
@testable import Quetzal

@MainActor
final class UIFixtureTests: XCTestCase {
    private struct Models {
        let session: ChatSession
        let worktreeStart: WorktreeSessionStart
        let repositories: RepositoryList
        let sessions: SessionStore
        let terminals: TerminalStore

        @MainActor var repositoryID: RepositoryID? { repositories.entries.first?.id }
    }

    private func fixture(_ scenario: UIFixture.Scenario) -> UIFixture {
        UIFixture(arguments: ["/path/Quetzal", "--ui-fixture", scenario.rawValue])!
    }

    private func prepared(_ scenario: UIFixture.Scenario) async -> Models {
        await preparedWithClosing(scenario).models
    }

    private func preparedWithClosing(_ scenario: UIFixture.Scenario) async -> (models: Models, closing: SessionID?) {
        let fixture = fixture(scenario)
        let models = Models(session: fixture.makeSession(), worktreeStart: fixture.makeWorktreeStart(),
                            repositories: fixture.makeRepositories(), sessions: fixture.makeSessions(),
                            terminals: fixture.makeTerminals())
        let closing = await fixture.prepare(session: models.session, worktreeStart: models.worktreeStart,
                                            repositories: models.repositories, sessions: models.sessions,
                                            terminals: models.terminals)
        return (models, closing)
    }

    /// The listed session named name.
    private func listed(_ name: String, in models: Models) -> (id: SessionID, session: ChatSession)? {
        guard let record = models.sessions.records.first(where: { $0.name == name }),
              let session = models.sessions.session(record.id) else { return nil }
        return (record.id, session)
    }

    private func closeAll(_ models: Models) async {
        await models.sessions.closeAll()
    }

    private func entries(_ repositories: RepositoryList) -> [URL]? {
        guard repositories.entries.count == 1, case .loaded(let repository) = repositories.entries[0].contents else { return nil }
        return repository.entries.map(\.directory)
    }

    func testNoFixtureArgumentIsANormalLaunch() {
        XCTAssertNil(UIFixture(arguments: ["/path/Quetzal"]))
    }

    func testRunnerIsReadFromTheArguments() {
        XCTAssertNil(UIFixture.testRunner(in: ["/path/Quetzal", "--ui-fixture", "settings"]))
        XCTAssertEqual(UIFixture.testRunner(in: ["/path/Quetzal", "--ui-test-runner", "123"]), 123)
    }

    func testExitIsReportedWhenTheProcessEnds() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        defer { process.terminate() }
        let early = expectation(description: "reported while running")
        early.isInverted = true
        let ended = expectation(description: "reported after the end")
        let source = UIFixture.onExit(of: process.processIdentifier) {
            early.fulfill()
            ended.fulfill()
        }
        await fulfillment(of: [early], timeout: 0.3)
        process.terminate()
        await fulfillment(of: [ended], timeout: 5)
        source.cancel()
    }

    func testExitIsReportedForAProcessThatAlreadyEnded() async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        let ended = expectation(description: "reported")
        let source = UIFixture.onExit(of: process.processIdentifier) { ended.fulfill() }
        await fulfillment(of: [ended], timeout: 5)
        source.cancel()
    }

    func testScenarioDefaultsToLightAppearance() {
        let fixture = UIFixture(arguments: ["/path/Quetzal", "--ui-fixture", "pending-approval"])
        XCTAssertEqual(fixture?.scenario, .pendingApproval)
        XCTAssertEqual(fixture?.appearance, .light)
    }

    func testScenarioAndAppearance() {
        let fixture = UIFixture(arguments: ["/path/Quetzal", "--ui-fixture", "error-notice", "--ui-appearance", "dark"])
        XCTAssertEqual(fixture?.scenario, .errorNotice)
        XCTAssertEqual(fixture?.appearance, .dark)
    }

    func testArgumentsInAnyOrderAmongAppleArguments() {
        let fixture = UIFixture(arguments: ["/path/Quetzal", "-ApplePersistenceIgnoreState", "YES",
                                            "--ui-appearance", "dark", "--ui-fixture", "worktree-selected"])
        XCTAssertEqual(fixture, UIFixture(arguments: ["/path/Quetzal", "--ui-fixture", "worktree-selected",
                                                      "--ui-appearance", "dark"]))
        XCTAssertEqual(fixture?.scenario, .worktreeSelected)
        XCTAssertEqual(fixture?.appearance, .dark)
    }

    func testEveryScenarioParses() {
        for scenario in UIFixture.Scenario.allCases {
            XCTAssertEqual(UIFixture(arguments: ["/path/Quetzal", "--ui-fixture", scenario.rawValue])?.scenario, scenario)
        }
    }

    func testNoRepository() async {
        let models = await prepared(.noRepository)
        XCTAssertTrue(models.repositories.entries.isEmpty, "The sidebar must stay empty.")
        XCTAssertNil(models.worktreeStart.target)
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testSettingsLeavesModelsUntouched() async {
        let models = await prepared(.settings)
        XCTAssertTrue(models.repositories.entries.isEmpty, "The sidebar must stay empty.")
        XCTAssertNil(models.worktreeStart.target)
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testWorktreeSelected() async {
        let models = await prepared(.worktreeSelected)
        XCTAssertEqual(entries(models.repositories), [UIFixture.folder, UIFixture.sidebarWorktree])
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .worktree($0, UIFixture.folder) })
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testNewWorktree() async {
        let models = await prepared(.newWorktree)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testSettingsFolderChosenLeavesModelsUntouched() async {
        let models = await prepared(.settingsFolderChosen)
        XCTAssertTrue(fixture(.settingsFolderChosen).showsSettings)
        XCTAssertTrue(models.repositories.entries.isEmpty, "The sidebar must stay empty.")
        XCTAssertNil(models.worktreeStart.target)
        XCTAssertEqual(UIFixture.defaults.string(forKey: NewWorktreeLocation.key), "/Volumes/Work/worktrees")
    }

    func testSettingsAsksBeforeUsingAFolderInAWorktree() async {
        let inside = NewWorktreeFolderChoice(
            folder: URL(fileURLWithPath: "/Users/example/Developer/fix-login/worktrees", isDirectory: true),
            warning: .insideLinkedWorktree(worktree: "fix-login"))
        let main = NewWorktreeFolderChoice(folder: UIFixture.folder, warning: .mainWorktree(repository: "quetzal"))
        for (scenario, pending) in [(UIFixture.Scenario.settingsFolderInWorktree, inside), (.settingsFolderMainWorktree, main)] {
            let models = await prepared(scenario)
            XCTAssertTrue(fixture(scenario).showsSettings, "\(scenario)")
            XCTAssertEqual(fixture(scenario).pendingFolder, pending, "\(scenario)")
            XCTAssertTrue(models.repositories.entries.isEmpty, "The sidebar must stay empty.")
            XCTAssertNil(UIFixture.defaults.string(forKey: NewWorktreeLocation.key), "\(scenario)")
        }
    }

    func testPluginAlertLeavesModelsUntouched() async {
        let models = await prepared(.pluginAlert)
        XCTAssertTrue(models.repositories.entries.isEmpty)
        XCTAssertNil(models.worktreeStart.target)
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testPluginSettingsShowTheirList() async throws {
        let states: [UIFixture.Scenario: [String]] = [
            .settingsPluginsEmpty: [], .settingsPluginsLoaded: ["branches", "notes", "reload", "review", "tests", "timer"],
            .settingsPluginsFailed: ["notes", "review"], .settingsPluginsKeyLeftOut: ["alpha", "review"],
            .settingsPluginsLoading: ["index", "notes"], .settingsPluginsFolderUnreadable: []
        ]
        for (scenario, names) in states {
            let models = await prepared(scenario)
            XCTAssertTrue(models.repositories.entries.isEmpty, "\(scenario)")
            XCTAssertNil(models.worktreeStart.target, "\(scenario)")
            XCTAssertTrue(fixture(scenario).showsSettings, "\(scenario)")
            XCTAssertEqual(fixture(scenario).settingsTab, .plugins, "\(scenario)")
            let list = try XCTUnwrap(fixture(scenario).pluginList, "\(scenario)")
            XCTAssertEqual(list.plugins.map(\.name), names, "\(scenario)")
            XCTAssertEqual(list.folderError != nil, scenario == .settingsPluginsFolderUnreadable, "\(scenario)")
        }
        XCTAssertEqual(fixture(.settings).settingsTab, .general)
        XCTAssertNil(fixture(.settings).pluginList)
    }

    func testOnlyTheReloadScenarioLoadsAPluginFromATemporaryFolder() throws {
        for scenario in UIFixture.Scenario.allCases where scenario != .settingsPluginsReload {
            XCTAssertNil(fixture(scenario).makePluginsFolder(), "\(scenario)")
        }
        let reload = fixture(.settingsPluginsReload)
        XCTAssertTrue(reload.showsSettings)
        XCTAssertNil(reload.pluginList)
        let folder = try XCTUnwrap(reload.makePluginsFolder())
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertTrue(folder.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "reload/init.lua").path))
    }

    func testNewWorktreeFolderChosen() async {
        let models = await prepared(.newWorktreeFolderChosen)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertNil(models.worktreeStart.error)
        XCTAssertEqual(UIFixture.defaults.string(forKey: NewWorktreeLocation.key), "/Volumes/Work/worktrees")
    }

    func testNewWorktreeFolderMissing() async {
        let models = await prepared(.newWorktreeFolderMissing)
        XCTAssertFalse(models.worktreeStart.isStarting)
        XCTAssertEqual(models.worktreeStart.error, "Couldn't create the worktree: the folder /Volumes/Work/worktrees no longer "
                       + "exists. Choose another folder in Settings, then send again.")
        XCTAssertNil(models.worktreeStart.removal)
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testFolderForNewWorktreesIsSavedInTheFixtureStore() async {
        let standard = UserDefaults.standard.string(forKey: NewWorktreeLocation.key)
        let choosing: [UIFixture.Scenario] = [.settingsFolderChosen, .newWorktreeFolderChosen, .newWorktreeFolderMissing]
        for scenario in UIFixture.Scenario.allCases {
            // Leaves a chosen folder behind, which the scenario must replace or clear.
            _ = fixture(.settingsFolderChosen).makeRepositories()
            let models = await prepared(scenario)
            XCTAssertEqual(UIFixture.defaults.string(forKey: NewWorktreeLocation.key),
                           choosing.contains(scenario) ? UIFixture.chosenFolder.path : nil, "\(scenario)")
            XCTAssertEqual(UserDefaults.standard.string(forKey: NewWorktreeLocation.key), standard, "\(scenario)")
            models.worktreeStart.cancel()
            await models.session.close()
            await closeAll(models)
        }
    }

    private static let textWidths: [(scenario: UIFixture.Scenario, width: ChatTextWidth)] = [
        (.textWidthNarrow, .narrow), (.textWidthNormal, .normal), (.textWidthWide, .wide), (.textWidthFull, .full)
    ]

    func testTextWidthIsSavedInTheFixtureStore() {
        let standard = UserDefaults.standard.string(forKey: ChatTextWidth.key)
        let expected = Self.textWidths.map { ($0.scenario, $0.width.rawValue as String?) }
            + [(.settings, nil), (.sessionInProgress, nil)]
        for (scenario, saved) in expected {
            // Leaves another width behind, which the scenario must replace or clear.
            UIFixture.defaults.set(saved == "narrow" ? "wide" : "narrow", forKey: ChatTextWidth.key)
            _ = fixture(scenario).makeRepositories()
            XCTAssertEqual(UIFixture.defaults.string(forKey: ChatTextWidth.key), saved, "\(scenario)")
            XCTAssertEqual(UserDefaults.standard.string(forKey: ChatTextWidth.key), standard, "\(scenario)")
        }
    }

    func testTextWidthScenariosShowACommandAndAnApproval() async {
        for (scenario, _) in Self.textWidths {
            let models = await prepared(scenario)
            let session = models.session
            XCTAssertEqual(session.phase, .running, "\(scenario)")
            XCTAssertEqual(session.approvals.count, 1, "\(scenario)")
            XCTAssertEqual(session.messages.map(\.text), [UIFixture.textWidthPrompt, UIFixture.textWidthReply], "\(scenario)")
            if case .command? = session.messages.last?.content?.segments.last {} else { XCTFail("No command: \(scenario)") }
            await session.close()
        }
    }

    func testNewWorktreeUnavailable() async {
        let models = await prepared(.newWorktreeUnavailable)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertFalse(models.worktreeStart.canSend)
        XCTAssertEqual(models.worktreeStart.unavailableReason, NewWorktreeSupport.noOrigin.unavailableReason)
    }

    func testWorktreeMenu() async {
        let models = await prepared(.worktreeMenu)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.worktreeStart.target?.repository.entries.map(\.isPrunable), [false, false, true])
        XCTAssertEqual(models.worktreeStart.draft, "")
    }

    func testMainWorktreeUnknown() async {
        let models = await prepared(.mainWorktreeUnknown)
        XCTAssertEqual(models.worktreeStart.selectedItem,
                       models.repositoryID.map { .worktree($0, UIFixture.sidebarWorktree) })
        XCTAssertEqual(models.worktreeStart.target?.repository.mainLocation, .unavailable)
        XCTAssertTrue(models.worktreeStart.canSend)
    }

    func testFolderMenu() async {
        let models = await prepared(.folderMenu)
        let repositories = models.repositories
        XCTAssertEqual(titles(repositories), ["quetzal", "dotfiles", "old-project", "research"])
        XCTAssertEqual(repositories.entries.map { repositories.openingTarget(of: $0.id) != nil }, [true, false, false, true])
        XCTAssertEqual(models.worktreeStart.selectedItem, .newWorktree(UIFixture.quetzalID))
        repositories.remove(repositories.entries[1].id)
    }

    func testStarting() async {
        let models = await prepared(.starting)
        XCTAssertEqual(models.worktreeStart.step, .creating(branch: "feat/copy-agent-message"))
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        models.worktreeStart.cancel()
        XCTAssertFalse(models.worktreeStart.isStarting)
    }

    func testStartupFailed() async {
        let models = await prepared(.startupFailed)
        XCTAssertFalse(models.worktreeStart.isStarting)
        XCTAssertEqual(models.worktreeStart.error, "Couldn't create the worktree: fatal: invalid reference: origin/main")
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testRemoving() async {
        let models = await prepared(.removing)
        XCTAssertEqual(models.worktreeStart.step, .removing(branch: "feat/copy-agent-message"))
        XCTAssertEqual(models.worktreeStart.step?.canCancel, false)
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testRemovalFailed() async {
        for scenario in [UIFixture.Scenario.removalFailed, .setupSmallWindow] {
            let models = await prepared(scenario)
            XCTAssertFalse(models.worktreeStart.isStarting, "\(scenario)")
            XCTAssertEqual(models.worktreeStart.error, UIFixture.launchFailure, "\(scenario)")
            XCTAssertEqual(models.worktreeStart.removal, .failed(UIFixture.removalFailure), "\(scenario)")
            XCTAssertEqual(models.worktreeStart.draft, UIFixture.message, "\(scenario)")
            XCTAssertTrue(models.worktreeStart.canSend, "\(scenario)")
            XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) }, "\(scenario)")
            XCTAssertEqual(models.session.phase, .setup, "\(scenario)")
        }
    }

    func testWorktreeKept() async {
        let models = await prepared(.worktreeKept)
        XCTAssertFalse(models.worktreeStart.isStarting)
        XCTAssertEqual(models.worktreeStart.error, UIFixture.launchFailure)
        XCTAssertEqual(models.worktreeStart.removal, .kept(UIFixture.keptReason))
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertEqual(entries(models.repositories),
                       [UIFixture.folder, UIFixture.sidebarWorktree, UIFixture.newBranch.destination])
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
    }

    func testSessionInProgress() async {
        let models = await prepared(.sessionInProgress)
        let session = models.session
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.messages.map(\.author), [.user, .codex, .user, .codex])
        XCTAssertEqual(session.messages.map(\.text), [UIFixture.firstPrompt, UIFixture.firstReply,
                                                      UIFixture.progressPrompt, UIFixture.progressReply])
        XCTAssertTrue(session.approvals.isEmpty)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.settings, ModelSettings(model: "gpt-5.5", effort: "medium"))
        XCTAssertEqual(session.worktree, UIFixture.folder)
        await session.close()
    }

    func testClaudeCodeSetup() async {
        for scenario in UIFixture.Scenario.allCases {
            XCTAssertEqual(fixture(scenario).startProvider, scenario == .claudeCodeSetup ? .claudeCode : .codex, "\(scenario)")
        }
        let models = await prepared(.claudeCodeSetup)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .worktree($0, UIFixture.folder) })
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testClaudeCodeRunning() async {
        let models = await prepared(.claudeCodeRunning)
        let session = models.session
        XCTAssertEqual(session.phase, .running)
        XCTAssertEqual(session.provider, .claudeCode)
        XCTAssertEqual(session.messages.map(\.author), [.user, .claude])
        XCTAssertEqual(session.messages.map(\.text), [UIFixture.message, UIFixture.copyReply])
        XCTAssertEqual(session.settings, ModelSettings(model: "opus", effort: "high", permissionMode: "auto"))
        XCTAssertTrue(session.canEditSettings)
        XCTAssertNil(session.notice)
        await session.close()
    }

    func testThinkingAndToolCalls() async {
        typealias Row = (summary: String?, status: ToolCall.Status?, isExpanded: Bool)
        let cases: [(scenario: UIFixture.Scenario, phase: ChatSession.Phase, rows: [Row])] = [
            (.thinkingInProgress, .running, [
                ("Tests/SettingsTests.swift", .finished, false), ("swift test --filter SettingsTests", .running, false),
                (nil, nil, true)
            ]),
            (.toolCallsFinished, .ready, [
                (nil, nil, false), ("Tests/SettingsTests.swift", .finished, false),
                ("swift test --filter SettingsTests", .finished, true), ("swift test --parallel", .failed, false)
            ]),
            (.toolCallsInterrupted, .ready, [
                (nil, nil, true), ("defaults delete com.example.Settings", .declined, false),
                ("swift test --parallel", .stopped, false)
            ])
        ]
        for (scenario, phase, rows) in cases {
            let session = await prepared(scenario).session
            XCTAssertEqual(session.phase, phase, scenario.rawValue)
            XCTAssertEqual(session.provider, .claudeCode)
            let activity = session.messages.filter { $0.activity != nil }
            XCTAssertEqual(activity.count, rows.count, scenario.rawValue)
            for (message, row) in zip(activity, rows) {
                switch message.activity {
                case .tool(let call):
                    XCTAssertEqual(call.summary, row.summary)
                    XCTAssertEqual(call.status, row.status, "\(scenario.rawValue) \(call.summary)")
                default:
                    XCTAssertNil(row.summary)
                    XCTAssertEqual(message.text, UIFixture.activityThinking)
                }
                XCTAssertEqual(message.isExpanded, row.isExpanded, "\(scenario.rawValue) \(row.summary ?? "thinking")")
            }
            let last = switch scenario {
            case .toolCallsFinished: UIFixture.activityReply
            case .toolCallsInterrupted: "Turn interrupted."
            default: UIFixture.activityThinking
            }
            XCTAssertEqual(session.messages.last?.text, last)
            await session.close()
        }
    }

    func testPendingApproval() async {
        for (scenario, params) in [(.pendingApproval, UIFixture.approvalParams),
                                   (.pendingApprovalInvisibleCharacters, UIFixture.invisibleCharactersApprovalParams),
                                   (.pendingApprovalLineBreaks, UIFixture.lineBreaksApprovalParams)]
            as [(UIFixture.Scenario, JSON)] {
            let session = await prepared(scenario).session
            XCTAssertEqual(session.phase, .running, scenario.rawValue)
            XCTAssertEqual(session.messages.map(\.text), [UIFixture.firstPrompt, UIFixture.firstReply,
                                                          UIFixture.approvalPrompt, UIFixture.approvalReply], scenario.rawValue)
            XCTAssertEqual(session.approvals.map(\.params), [params], scenario.rawValue)
            XCTAssertEqual(session.approvals.first?.title, "Run command", scenario.rawValue)
            XCTAssertEqual(session.approvals.first?.canAllow, true, scenario.rawValue)
            XCTAssertTrue(session.canInterrupt, scenario.rawValue)
            await session.close()
        }
    }

    func testToolApprovals() async {
        let scenarios: [(UIFixture.Scenario, [JSON])] = [
            (.toolApprovalCommand, [UIFixture.toolCommand]), (.toolApprovalFile, [UIFixture.toolFile]),
            (.toolApprovalSmallWindow, [UIFixture.toolCommand]),
            (.toolApprovalsWaiting, [UIFixture.toolCommand, UIFixture.nextToolCommand]),
            (.toolApprovalInvisibleCharacters, [UIFixture.toolInvisibleCharacters]),
            (.toolApprovalLongWord, [UIFixture.toolLongWord]),
            (.toolApprovalNames, [UIFixture.toolNames])
        ]
        for (scenario, params) in scenarios {
            let session = await prepared(scenario).session
            XCTAssertEqual(session.phase, .running, scenario.rawValue)
            XCTAssertEqual(session.provider, .claudeCode, scenario.rawValue)
            XCTAssertEqual(session.approvals.map(\.params), params, scenario.rawValue)
            XCTAssertTrue(session.approvals.allSatisfy { $0.kind == .tool && $0.canAllow }, scenario.rawValue)
            await session.close()
        }
        XCTAssertEqual(fixture(.toolApprovalSmallWindow).windowSize, fixture(.setupSmallWindow).windowSize)
    }

    func testErrorNotice() async {
        let models = await prepared(.errorNotice)
        let session = models.session
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertEqual(session.messages.map(\.text), [UIFixture.firstPrompt, UIFixture.firstReply,
                                                      CodexFailure.disconnected.message])
        XCTAssertEqual(session.messages.last?.author, .status)
        XCTAssertNil(session.notice)
        XCTAssertTrue(session.approvals.isEmpty)
        await session.close()
    }

    private func titles(_ repositories: RepositoryList) -> [String] {
        repositories.entries.map(\.title)
    }

    private func isLoaded(_ entry: RepositoryEntry) -> Bool {
        if case .loaded = entry.contents { return true }
        return false
    }

    func testSeveralRepositories() async {
        let models = await prepared(.severalRepositories)
        let repositories = models.repositories
        XCTAssertEqual(titles(repositories), ["quetzal", "dotfiles", "site"])
        XCTAssertEqual(repositories.entries.map(\.isExpanded), [true, true, false])
        XCTAssertTrue(repositories.entries.allSatisfy(isLoaded))
        XCTAssertEqual(models.worktreeStart.selectedItem, .worktree(UIFixture.quetzalID, UIFixture.sidebarWorktree))
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testRepositoryAdded() async {
        let models = await prepared(.repositoryAdded)
        let repositories = models.repositories
        XCTAssertEqual(titles(repositories), ["quetzal", "dotfiles", "site", "notes"])
        XCTAssertEqual(repositories.entries.map(\.isExpanded), [true, true, false, true])
        XCTAssertEqual(models.worktreeStart.selectedItem, repositories.entries.last.map { .newWorktree($0.id) })
        XCTAssertTrue(models.worktreeStart.hasRepository)
    }

    func testRepositoryUnreadable() async {
        let models = await prepared(.repositoryUnreadable)
        let repositories = models.repositories
        XCTAssertEqual(titles(repositories), ["quetzal", "old-project", "site"])
        guard case .failed(let message) = repositories.entries[1].contents else {
            return XCTFail("old-project must show why it can't be read.")
        }
        XCTAssertEqual(message, "Couldn't open /Users/example/Developer/old-project: the folder no longer exists.")
        XCTAssertEqual(repositories.entries[2].isExpanded, false)
        XCTAssertEqual(models.worktreeStart.selectedItem, .worktree(UIFixture.quetzalID, UIFixture.folder))
    }

    func testRepositoryLoading() async {
        let models = await prepared(.repositoryLoading)
        let repositories = models.repositories
        XCTAssertEqual(titles(repositories), ["quetzal", "dotfiles"])
        XCTAssertTrue(isLoaded(repositories.entries[0]))
        guard case .loading = repositories.entries[1].contents else { return XCTFail("dotfiles must keep loading.") }
        XCTAssertEqual(models.worktreeStart.selectedItem, .worktree(UIFixture.quetzalID, UIFixture.folder))
        repositories.remove(repositories.entries[1].id)
    }

    func testRemoveRepository() async {
        let models = await prepared(.removeRepository)
        XCTAssertEqual(titles(models.repositories), ["quetzal", "dotfiles", "site"])
        XCTAssertEqual(models.session.phase, .ready)
        XCTAssertEqual(models.session.messages.count, 4)
        let id = try? XCTUnwrap(models.worktreeStart.selectedSession)
        XCTAssertEqual(models.worktreeStart.selectedItem, id.map { .session(UIFixture.quetzalID, UIFixture.folder, $0) })
        XCTAssertTrue(models.sessions.session(id ?? SessionID()) === models.session)
        XCTAssertTrue(models.sessions.hasLiveSession(in: UIFixture.quetzalID))
        await models.session.close()
    }

    func testFolderSelected() async throws {
        let models = await prepared(.folderSelected)
        XCTAssertEqual(titles(models.repositories), ["quetzal", "notes"])
        let id = try XCTUnwrap(models.repositories.entries.last?.id)
        XCTAssertEqual(models.worktreeStart.selectedItem, .worktree(id, UIFixture.homeNotes))
        XCTAssertEqual(models.worktreeStart.target?.repository.isRepository, false)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertEqual(UIFixture.homeNotes.abbreviatedPath, "~/Documents/notes")
        XCTAssertEqual(models.session.phase, .setup)
    }

    func testFolderSession() async throws {
        let models = await prepared(.folderSession)
        XCTAssertEqual(titles(models.repositories), ["quetzal", "research"])
        let target = try XCTUnwrap(models.repositories.openingTarget(of: UIFixture.researchID))
        guard case .existing(let selection, _) = target else { return XCTFail("The folder must have a row.") }
        XCTAssertFalse(selection.repository.isRepository)
        let records = models.sessions.records(in: selection.worktree, repositoryIdentity: selection.repository.identity)
        XCTAssertEqual(records.map(\.name), [UIFixture.researchName])
        let id = try XCTUnwrap(records.first?.id)
        XCTAssertEqual(models.worktreeStart.selectedItem, .session(UIFixture.researchID, UIFixture.research, id))
        XCTAssertEqual(models.sessions.session(id)?.messages.map(\.text), [UIFixture.researchPrompt, UIFixture.researchReply])
        XCTAssertEqual(UIFixture.research.abbreviatedPath, "/Volumes/Work/research")
        XCTAssertNil(fixture(.folderSession).removing)
        await closeAll(models)
    }

    func testRemoveFolderAsksAboutTheLoadedFolder() async throws {
        let models = await prepared(.removeFolder)
        guard case .loaded(let research) = models.repositories.entry(UIFixture.researchID)?.contents else {
            return XCTFail("The confirmation needs the folder loaded.")
        }
        XCTAssertFalse(research.isRepository)
        XCTAssertTrue(models.sessions.hasLiveSession(in: UIFixture.researchID))
        XCTAssertEqual(fixture(.removeFolder).removing, UIFixture.researchID)
        XCTAssertEqual(fixture(.removeRepository).removing, UIFixture.quetzalID)
        let id = try XCTUnwrap(models.worktreeStart.selectedSession)
        let selected = try XCTUnwrap(models.sessions.session(id))
        XCTAssertFalse(selected === models.session, "Making the window again closes the setup screen's session.")
        await closeAll(models)
    }

    func testFixtureListIsSavedInTheFixtureStore() async {
        let standard = UserDefaults.standard.data(forKey: RepositoryList.storageKey)
        let models = await prepared(.repositoryAdded)
        let data = UIFixture.defaults.data(forKey: RepositoryList.storageKey)
        let saved = data.flatMap { try? JSONDecoder().decode([SavedRepository].self, from: $0) }
        XCTAssertEqual(saved?.map(\.id), models.repositories.entries.map(\.id))
        XCTAssertEqual(UserDefaults.standard.data(forKey: RepositoryList.storageKey), standard)
    }

    func testFixtureSettingsStayInMemory() throws {
        let store = UIFixture.defaults, textKey = "UIFixtureTests.text", dataKey = "UIFixtureTests.data"
        defer { for key in [textKey, dataKey] { store.removeObject(forKey: key) } }
        store.set("text", forKey: textKey)
        store.set(Data([1]), forKey: dataKey)
        XCTAssertEqual(store.string(forKey: textKey), "text")
        XCTAssertEqual(store.data(forKey: dataKey), Data([1]))

        let saved = try XCTUnwrap(UserDefaults(suiteName: UIFixture.suite))
        XCTAssertNil(saved.string(forKey: textKey))
        XCTAssertNil(saved.data(forKey: dataKey))
    }

    private final class ShownSettings {
        var values: [String: String] = [:]
    }

    private struct SettingReader: View {
        let key: String
        let shown: ShownSettings
        @AppStorage private var value: String

        init(key: String, shown: ShownSettings) {
            self.key = key
            self.shown = shown
            _value = AppStorage(wrappedValue: "", key)
        }

        var body: some View {
            let _ = shown.values[key] = value
            Text(value)
        }
    }

    func testViewsFollowTheFixtureSettings() async throws {
        let store = UIFixture.defaults
        let keys = [NewWorktreeLocation.key, Provider.codex.key("model")]
        let original = keys.map { store.string(forKey: $0) }
        defer { for (key, value) in zip(keys, original) { store.set(value, forKey: key) } }
        for key in keys { store.set("before", forKey: key) }

        let shown = ShownSettings()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer {
            window.contentView = nil
            window.close()
        }
        // Each key has its own view, because an update for one key also refreshes the others in the same view.
        window.contentView = NSHostingView(rootView: VStack {
            ForEach(keys, id: \.self) { SettingReader(key: $0, shown: shown) }
        }.defaultAppStorage(store))

        for key in keys {
            try await waitFor { shown.values[key] == "before" }
            XCTAssertEqual(shown.values[key], "before", key)
            store.set("after", forKey: key)
            try await waitFor { shown.values[key] == "after" }
            XCTAssertEqual(shown.values[key], "after", key)
        }
    }

    /// Returns after 5 seconds even if condition isn't met, so the caller's assertion reports the value.
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testMessageBeyondTheScriptRestoresTheDraft() async {
        let models = await prepared(.sessionInProgress)
        let session = models.session
        await session.send("One more")
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.draft, "One more")
        XCTAssertEqual(session.notice, "The fixture has no reply for this message.")
        XCTAssertEqual(session.messages.count, 4)
        await session.close()
    }

    func testSessionListScenariosShareTheMockupList() async throws {
        let models = await prepared(.sessionRunning)
        let quetzal = models.sessions.listed(in: UIFixture.repositoryWithSessions)
        XCTAssertEqual(quetzal.map(\.record.name),
                       [UIFixture.runningName, UIFixture.approvalName, UIFixture.disconnectedName, UIFixture.closedName])
        XCTAssertEqual(quetzal.map(\.worktree.directory),
                       [UIFixture.copyWorktree, UIFixture.copyWorktree, UIFixture.copyWorktree, UIFixture.folder])
        XCTAssertEqual(models.sessions.listed(in: UIFixture.repository(at: UIFixture.dotfiles)).map(\.record.name),
                       [UIFixture.dotfilesName])
        let ids = models.sessions.records.map(\.id)
        XCTAssertEqual(ids.map(models.sessions.rowState).sorted { "\($0)" < "\($1)" },
                       [.disconnected, .none, .none, .running, .waitingForApproval].sorted { "\($0)" < "\($1)" })
        let running = try XCTUnwrap(listed(UIFixture.runningName, in: models))
        XCTAssertEqual(models.worktreeStart.selectedItem, .session(UIFixture.quetzalID, UIFixture.copyWorktree, running.id))
        XCTAssertEqual(running.session.messages.map(\.text), [UIFixture.message, UIFixture.copyReply])
        XCTAssertTrue(running.session.canInterrupt)
        XCTAssertEqual(listed(UIFixture.dotfilesName, in: models)?.session.phase, .closed)
        XCTAssertEqual(models.sessions.busyCount, 2)
        await closeAll(models)
    }

    func testReusedWorktreeFixtureSeedsBothRepositoryScopes() async {
        let models = await prepared(.reusedWorktreePath)
        let worktree = GitWorktree(directory: UIFixture.sidebarWorktree, isPrunable: false)
        let current = UIFixture.repository.identity
        let foreign = UIFixture.repository(at: UIFixture.dotfiles).identity

        XCTAssertEqual(models.sessions.records(in: worktree, repositoryIdentity: current).map(\.name),
                       [UIFixture.currentSessionName])
        XCTAssertEqual(models.sessions.records(in: worktree, repositoryIdentity: foreign).map(\.name),
                       [UIFixture.foreignSessionName])
        await closeAll(models)
    }

    func testNewSessionShowsTheWorktreeSetupScreen() async {
        let models = await prepared(.newSession)
        XCTAssertEqual(models.worktreeStart.selectedItem, .worktree(UIFixture.quetzalID, UIFixture.copyWorktree))
        XCTAssertNil(models.worktreeStart.selectedSession)
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.reviewPrompt)
        XCTAssertTrue(models.worktreeStart.canSend)
        await closeAll(models)
    }

    func testSessionDisconnected() async throws {
        let models = await prepared(.sessionDisconnected)
        let disconnected = try XCTUnwrap(listed(UIFixture.disconnectedName, in: models))
        XCTAssertEqual(models.worktreeStart.selectedSession, disconnected.id)
        XCTAssertEqual(disconnected.session.phase, .disconnected)
        XCTAssertEqual(disconnected.session.messages.last?.text, CodexFailure.disconnected.message)
        XCTAssertTrue(disconnected.session.canEditDraft)
        await closeAll(models)
    }

    func testClosedSessionScenarios() async throws {
        let expected: [(UIFixture.Scenario, ChatSession.History, ChatSession.Phase)] = [
            (.sessionRestored, .live, .closed),
            (.historyUnavailable, .unavailable(reason: UIFixture.historyFailure), .closed),
            (.historyLoading, .loading, .closed),
            (.sessionResuming, .live, .resuming)
        ]
        for (scenario, history, phase) in expected {
            let models = await prepared(scenario)
            let closed = try XCTUnwrap(listed(UIFixture.closedName, in: models))
            XCTAssertEqual(models.worktreeStart.selectedItem, .session(UIFixture.quetzalID, UIFixture.folder, closed.id))
            XCTAssertEqual(closed.session.history, history, "\(scenario)")
            XCTAssertEqual(closed.session.phase, phase, "\(scenario)")
            if scenario == .sessionRestored {
                XCTAssertEqual(closed.session.messages.map(\.text), [UIFixture.firstPrompt, UIFixture.firstReply])
                XCTAssertTrue(closed.session.canEditDraft)
            }
            if scenario == .historyLoading || scenario == .sessionResuming {
                XCTAssertFalse(closed.session.canEditDraft, "\(scenario)")
            }
            await closeAll(models)
        }
    }

    func testTerminalScenarios() async throws {
        let copy = GitWorktree(directory: UIFixture.copyWorktree, isPrunable: false)
        let expected: [(UIFixture.Scenario, TerminalState)] = [
            (.terminalOpen, .running),
            (.terminalExited, .exited(.status(0))),
            (.terminalFailed, .failed(.launchFailed(shell: "/bin/zsh"))),
            (.terminalElsewhere, .running),
            (.closeTerminal, .running)
        ]
        for (scenario, state) in expected {
            let models = await prepared(scenario)
            let running = try XCTUnwrap(listed(UIFixture.runningName, in: models))
            XCTAssertEqual(models.worktreeStart.selectedSession, running.id, "\(scenario)")
            let terminal = try XCTUnwrap(models.terminals.terminal(for: copy), "\(scenario)")
            XCTAssertTrue(models.terminals.isShown(copy), "\(scenario)")
            XCTAssertEqual(terminal.state, state, "\(scenario)")
            XCTAssertEqual(terminal.host != nil, scenario == .terminalElsewhere, "\(scenario)")
            XCTAssertNil(scenario == .terminalElsewhere ? nil : terminal.pendingFocus, "\(scenario)")
            XCTAssertEqual(models.terminals.needsConfirmationToClose(copy), scenario == .closeTerminal, "\(scenario)")
            XCTAssertEqual(fixture(scenario).closingTerminal?.id, scenario == .closeTerminal ? copy.id : nil, "\(scenario)")
            await closeAll(models)
        }
    }

    func testCommandScenarios() async throws {
        let worktree = GitWorktree(directory: UIFixture.folder, isPrunable: false)
        let expected: [(scenario: UIFixture.Scenario, state: CommandRun.State?, phase: ChatSession.Phase, status: String?)] = [
            (.commandNotRun, nil, .ready, nil),
            (.commandInvisibleCharacters, nil, .ready, nil),
            (.commandRunning, .running, .ready, nil),
            (.commandLongOutput, .running, .ready, nil),
            (.commandInTerminal, .running, .ready, nil),
            (.commandFinished, .finished(.status(1)), .running, "Exit code 1"),
            (.commandWaiting, .finished(.status(1)), .running, "Exit code 1. The result will be sent after the current request."),
            (.commandStopped, .stopped, .ready, "Stopped. The result wasn't sent."),
            (.commandCouldntStart, .failed(reason: "The folder /Users/example/Developer/quetzal no longer exists."), .ready, nil)
        ]
        for (scenario, state, phase, status) in expected {
            let models = await prepared(scenario)
            let session = models.session, name = scenario.rawValue
            let id = try XCTUnwrap(models.worktreeStart.selectedSession, name)
            XCTAssertTrue(models.sessions.session(id) === session, name)
            XCTAssertEqual(session.phase, phase, name)
            let run = session.commands.values.first
            XCTAssertEqual(run?.state, state, name)
            XCTAssertEqual(run?.statusText, status, name)
            XCTAssertEqual(models.sessions.rowState(id), state == .running || phase == .running ? .running : .none, name)
            XCTAssertEqual(models.terminals.isShown(worktree), scenario == .commandInTerminal, name)
            switch scenario {
            case .commandInvisibleCharacters:
                guard case .command(let block)? = session.messages.last?.content?.segments.last else { return XCTFail("No command") }
                XCTAssertEqual(block.script, UIFixture.invisibleCharactersCommand)
            case .commandRunning, .commandStopped:
                XCTAssertEqual(run?.output.text, "Building for debugging...\n[42/118] Compiling Quetzal LoginView.swift", name)
            case .commandLongOutput:
                XCTAssertEqual(run?.output.text.split(separator: "\n").count, 42)
                XCTAssertEqual(run?.output.text.hasSuffix("[42/118] Compiling Quetzal LoginView.swift"), true)
            case .commandInTerminal:
                let terminal = try XCTUnwrap(models.terminals.panelTerminal(for: worktree))
                XCTAssertTrue(terminal.view.visibleText.hasSuffix("package name: (site) docs"))
                XCTAssertNil(models.terminals.terminal(for: worktree))
            case .commandFinished:
                XCTAssertEqual(session.messages.last?.text, "Sent the result of “swift package resolve…” (exit code 1).")
                XCTAssertTrue(session.canInterrupt)
                XCTAssertTrue(session.canEditDraft)
            case .commandWaiting:
                XCTAssertEqual(session.messages.last?.text, UIFixture.logoutReply)
                XCTAssertFalse(session.canEditDraft)
            default: break
            }
            await closeAll(models)
        }
    }

    func testCloseSessionAsksAboutTheRunningSession() async throws {
        let (models, closing) = await preparedWithClosing(.closeSession)
        let running = try XCTUnwrap(listed(UIFixture.runningName, in: models))
        XCTAssertEqual(closing, running.id)
        XCTAssertTrue(models.sessions.needsConfirmationToClose(running.id))
        await closeAll(models)
    }
}
#endif
