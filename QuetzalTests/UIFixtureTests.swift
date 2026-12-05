#if DEBUG
import XCTest
@testable import Quetzal

@MainActor
final class UIFixtureTests: XCTestCase {
    private struct Models {
        let session: ChatSession
        let worktreeStart: WorktreeSessionStart
        let repositories: RepositoryList
        let sessions: SessionStore

        @MainActor var repositoryID: RepositoryID? { repositories.entries.first?.id }
    }

    private func fixture(_ scenario: UIFixture.Scenario) -> UIFixture {
        UIFixture(arguments: ["/path/Quetzal", "--ui-fixture", scenario.rawValue])!
    }

    private func prepared(_ scenario: UIFixture.Scenario) async -> Models {
        let fixture = fixture(scenario)
        let models = Models(session: fixture.makeSession(), worktreeStart: fixture.makeWorktreeStart(),
                            repositories: fixture.makeRepositories(), sessions: fixture.makeSessions())
        await fixture.prepare(session: models.session, worktreeStart: models.worktreeStart, repositories: models.repositories,
                              sessions: models.sessions)
        return models
    }

    private func entries(_ repositories: RepositoryList) -> [URL]? {
        guard repositories.entries.count == 1, case .loaded(let repository) = repositories.entries[0].contents else { return nil }
        return repository.entries.map(\.directory)
    }

    func testNoFixtureArgumentIsANormalLaunch() {
        XCTAssertNil(UIFixture(arguments: ["/path/Quetzal"]))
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

    func testNewWorktreeUnavailable() async {
        let models = await prepared(.newWorktreeUnavailable)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertFalse(models.worktreeStart.canSend)
        XCTAssertEqual(models.worktreeStart.unavailableReason, NewWorktreeSupport.noOrigin.unavailableReason)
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
        let models = await prepared(.removalFailed)
        XCTAssertFalse(models.worktreeStart.isStarting)
        XCTAssertEqual(models.worktreeStart.error, UIFixture.launchFailure)
        XCTAssertEqual(models.worktreeStart.removal, .failed(UIFixture.removalFailure))
        XCTAssertEqual(models.worktreeStart.draft, UIFixture.message)
        XCTAssertTrue(models.worktreeStart.canSend)
        XCTAssertEqual(models.worktreeStart.selectedItem, models.repositoryID.map { .newWorktree($0) })
        XCTAssertEqual(models.session.phase, .setup)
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

    func testPendingApproval() async {
        let models = await prepared(.pendingApproval)
        let session = models.session
        XCTAssertEqual(session.phase, .running)
        XCTAssertEqual(session.messages.map(\.text), [UIFixture.firstPrompt, UIFixture.firstReply,
                                                      UIFixture.approvalPrompt, UIFixture.approvalReply])
        XCTAssertEqual(session.approvals.count, 1)
        XCTAssertEqual(session.approvals.first?.title, "Run command")
        XCTAssertEqual(session.approvals.first?.canAllow, true)
        XCTAssertTrue(session.canInterrupt)
        await session.close()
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

    func testFixtureListIsSavedInTheFixtureStore() async {
        let standard = UserDefaults.standard.data(forKey: RepositoryList.storageKey)
        let models = await prepared(.repositoryAdded)
        let data = UIFixture.defaults.data(forKey: RepositoryList.storageKey)
        let saved = data.flatMap { try? JSONDecoder().decode([SavedRepository].self, from: $0) }
        XCTAssertEqual(saved?.map(\.id), models.repositories.entries.map(\.id))
        XCTAssertEqual(UserDefaults.standard.data(forKey: RepositoryList.storageKey), standard)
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
}
#endif
