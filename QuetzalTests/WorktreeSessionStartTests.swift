import XCTest
@testable import Quetzal

/// A fake service step. respond decides the result of each call by its index, or nil to hold the call until resume.
final class HeldStep<Arguments: Sendable, Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let respond: @Sendable (Int) -> Result<Value, Error>?
    private var received: [Arguments] = []
    private var waiting: CheckedContinuation<Value, Error>?

    init(_ respond: @escaping @Sendable (Int) -> Result<Value, Error>?) {
        self.respond = respond
    }

    convenience init(returning value: Value) {
        self.init { _ in .success(value) }
    }

    static var held: HeldStep { HeldStep { _ in nil } }

    var calls: [Arguments] { lock.withLock { received } }

    func call(_ arguments: Arguments) async throws -> Value {
        let index = lock.withLock {
            received.append(arguments)
            return received.count - 1
        }
        if let result = respond(index) { return try result.get() }
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting = continuation }
        }
    }

    /// Returns the held call. Does nothing if none is waiting.
    func resume(_ result: Result<Value, Error>) {
        let continuation = lock.withLock {
            defer { waiting = nil }
            return waiting
        }
        continuation?.resume(with: result)
    }
}

@MainActor
final class WorktreeSessionStartTests: XCTestCase {
    private static let message = "Add a copy button"
    nonisolated private static let location = NewWorktreeLocation.chosen(URL(fileURLWithPath: "/temporary/worktrees", isDirectory: true))
    nonisolated private static let base = NewWorktreeBase(main: URL(fileURLWithPath: "/temporary/main", isDirectory: true),
                                                          defaultBranch: "main", location: location, repositoryPath: "local/main")
    private let launch = SessionLaunch(provider: .codex, settings: ModelSettings(model: nil, effort: nil), location: location)
    private let executable = URL(fileURLWithPath: "/usr/bin/false")
    private let mainFolder = URL(fileURLWithPath: "/temporary/main", isDirectory: true)
    private let createdFolder = URL(fileURLWithPath: "/temporary/main/.worktrees/x", isDirectory: true)
    private let repositoryID = RepositoryID()
    private var suites: [String] = []

    override func tearDown() async throws {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
    }

    /// The fakes of one test. Every step returns at once unless a test replaces it.
    // Steps are read when called, so a test can replace one after creating the state. Used on the main actor only.
    private final class Fakes: @unchecked Sendable {
        var base = HeldStep<NewWorktreeLocation, NewWorktreeBase>(returning: WorktreeSessionStartTests.base)
        var fetch = HeldStep<NewWorktreeBase, String?>(returning: nil)
        var takenNames = HeldStep<NewWorktreeBase, TakenNames>(returning: .none)
        var createBranch: HeldStep<WorkNames, NewBranch>
        var addWorktree: HeldStep<NewBranch, CreatedWorktree>
        var remove = HeldStep<RemoveCall, WorktreeRemoval>(returning: .removed)
        var list: HeldStep<RepositoryWorktrees, RepositoryWorktrees>
        var validate = HeldStep<WorktreeSelection, URL> { _ in .failure(CocoaError(.fileNoSuchFile)) }
        let client = ControlledAgentClient()
        /// The lists passed to onWorktreesChanged.
        var changed: [(id: RepositoryID, repository: RepositoryWorktrees)] = []
        /// Folders isInUseElsewhere returns true for.
        var usedElsewhere: Set<URL> = []
        /// Folders isInUseElsewhere was called with.
        var checkedUse: [URL] = []
        /// The repositories onStarted was called with.
        var started: [RepositoryID] = []

        init(branch: NewBranch, created worktree: CreatedWorktree) {
            createBranch = HeldStep(returning: branch)
            addWorktree = HeldStep(returning: worktree)
            list = HeldStep(returning: worktree.selection.repository)
        }

        var services: WorktreeStartServices {
            WorktreeStartServices(
                base: { [self] _, location in try await self.base.call(location) },
                fetch: { [self] in try await self.fetch.call($0) },
                takenNames: { [self] base, _ in try await self.takenNames.call(base) },
                createBranch: { [self] names, _, _ in try await self.createBranch.call(names) },
                addWorktree: { [self] branch, _ in try await self.addWorktree.call(branch) },
                remove: { [self] branch in
                    let closed = await self.client.isClosed
                    return (try? await self.remove.call(RemoveCall(branch: branch, clientClosed: closed))) ?? .removed
                },
                list: { [self] in try await self.list.call($0) },
                validate: { [self] in try await self.validate.call($0) }
            )
        }

        var onWorktreesChanged: (RepositoryID, RepositoryWorktrees) -> Void {
            { [self] in changed.append(($0, $1)) }
        }

        var isInUseElsewhere: (URL) -> Bool {
            { [self] in
                checkedUse.append($0)
                return usedElsewhere.contains($0)
            }
        }
    }

    /// A call of the remove service, and whether the CLI client had closed by then.
    private struct RemoveCall: Sendable {
        let branch: NewBranch
        let clientClosed: Bool
    }

    private struct Setup {
        let state: WorktreeSessionStart
        let session: ChatSession
        let fakes: Fakes
        let repository: RepositoryWorktrees
        let sessions: SessionStore

        /// Records the call and lets the store take the session, as the window does.
        @MainActor var onStarted: (ChatSession, WorkTarget) -> (target: WorkTarget?, session: SessionID?) {
            { @MainActor [fakes, sessions] session, target in
                fakes.started.append(target.repositoryID)
                return (target, sessions.adopt(session, in: target.repositoryID,
                                               repositoryIdentity: target.repository.identity))
            }
        }
    }

    private func sessionStore() -> SessionStore {
        SessionStore(index: nil) { ChatSession(restoring: $0, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly) }
    }

    nonisolated private static let proposal = NameProposal(type: "feat", slug: "x", title: "X")

    private func setup(namer: WorkNamer = WorkNamer(model: { _ in nil }, propose: { _ in WorktreeSessionStartTests.proposal }),
                       sessionNamer: WorkNamer = .fallbackOnly,
                       support: NewWorktreeSupport = .available(defaultBranch: "main", repositoryPath: "local/main"),
                       connect: ChatSession.Connect? = nil) -> Setup {
        let repository = repository(["/temporary/main", "/temporary/feature"], support: support)
        let reloaded = self.repository(["/temporary/main", "/temporary/feature", createdFolder.path], support: support)
        let worktree = reloaded.entries[2]
        let branch = NewBranch(main: mainFolder, name: "feat/x", startCommit: "1234567", destination: createdFolder)
        let fakes = Fakes(branch: branch,
                          created: CreatedWorktree(directory: createdFolder,
                                                   selection: WorktreeSelection(worktree: worktree, repository: reloaded)))
        let client = fakes.client
        let session = ChatSession(namer: sessionNamer, connect: connect ?? { _, _ in client })
        let state = WorktreeSessionStart(namer: namer, services: fakes.services)
        open(state, repository)
        state.draft = Self.message
        return Setup(state: state, session: session, fakes: fakes, repository: repository, sessions: sessionStore())
    }

    @discardableResult
    private func start(_ setup: Setup, executable choice: ExecutableChoice? = nil) -> Task<Void, Never>? {
        let found = ExecutableChoice.found(executable)
        return setup.state.start(launch, session: setup.session, executable: { choice ?? found },
                                 isInUseElsewhere: setup.fakes.isInUseElsewhere,
                                 onWorktreesChanged: setup.fakes.onWorktreesChanged, onStarted: setup.onStarted)
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for startup state.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func isNewWorktree(_ target: WorkTarget?) -> Bool {
        if case .newWorktree = target { return true }
        return false
    }

    /// Asserts the state after a cancel or failure: back on the setup screen with the message kept.
    private func assertReturnedToSetup(_ setup: Setup, error: String?, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(setup.state.isStarting, file: file, line: line)
        XCTAssertNil(setup.state.step, file: file, line: line)
        XCTAssertEqual(setup.session.phase, .setup, file: file, line: line)
        XCTAssertEqual(setup.state.error, error, file: file, line: line)
        XCTAssertEqual(setup.state.draft, Self.message, file: file, line: line)
    }

    // MARK: - Selection

    func testOpenedRepositorySelectsNewWorktreeAndRemovingItKeepsDraft() throws {
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        XCTAssertFalse(state.hasRepository)
        let repository = repository(["/temporary/main"])
        open(state, repository)
        XCTAssertTrue(state.hasRepository)
        XCTAssertTrue(isNewWorktree(state.target))
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))

        state.draft = "Keep me"
        state.request(try target("/temporary/main", in: repository))
        state.repositoriesChanged(repositoryList([]), sessions: sessionStore())
        XCTAssertFalse(state.hasRepository)
        XCTAssertNil(state.target)
        XCTAssertNil(state.selectedItem)
        XCTAssertEqual(state.draft, "Keep me")
    }

    func testUnavailableReasonAndCanSend() throws {
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        state.draft = "Message"
        XCTAssertEqual(state.unavailableReason, "Open a folder to start a session.")
        XCTAssertFalse(state.canSend)

        for support in [NewWorktreeSupport.bare, .mainUnknown, .noOrigin] {
            open(state, repository(["/temporary/main"], support: support), id: RepositoryID())
            XCTAssertEqual(state.unavailableReason, support.unavailableReason)
            XCTAssertNotNil(state.unavailableReason)
            XCTAssertFalse(state.canSend)
        }

        let repository = repository(["/temporary/main"], support: .available(defaultBranch: nil, repositoryPath: "local/main"))
        open(state, repository)
        XCTAssertNil(state.unavailableReason)
        XCTAssertTrue(state.canSend)
        state.draft = " \n"
        XCTAssertNil(state.unavailableReason)
        XCTAssertFalse(state.canSend)

        state.draft = "Message"
        state.request(try target("/temporary/main", in: repository))
        XCTAssertNil(state.unavailableReason)
        XCTAssertTrue(state.canSend)
    }

    func testStepLabels() {
        XCTAssertEqual(WorktreeSessionStart.Step.naming.label, "Naming the worktree…")
        XCTAssertEqual(WorktreeSessionStart.Step.creating(branch: "feat/x").label, "Creating feat/x…")
        XCTAssertEqual(WorktreeSessionStart.Step.starting(.claudeCode).label, "Starting Claude Code…")
        XCTAssertEqual(WorktreeSessionStart.Step.removing(branch: "feat/x").label, "Removing feat/x…")
        let steps: [WorktreeSessionStart.Step] = [.naming, .creating(branch: "feat/x"), .starting(.codex),
                                                  .removing(branch: "feat/x")]
        XCTAssertEqual(steps.map(\.canCancel), [true, true, true, false])
    }

    // MARK: - Starting

    func testNewWorktreeStartsSessionInCreatedWorktree() async throws {
        let setup = setup()
        setup.fakes.base = .held
        setup.fakes.fetch = .held
        let state = setup.state
        let task = try XCTUnwrap(state.start(launch, session: setup.session, executable: { .found(executable) },
                                             isInUseElsewhere: setup.fakes.isInUseElsewhere,
                                             onWorktreesChanged: setup.fakes.onWorktreesChanged,
                                             onStarted: setup.onStarted))
        XCTAssertEqual(state.step, .naming)
        XCTAssertTrue(state.isStarting)
        XCTAssertFalse(state.canSend)
        try await waitFor { setup.fakes.base.calls.count == 1 }
        XCTAssertEqual(setup.fakes.base.calls, [launch.location])
        setup.fakes.base.resume(.success(Self.base))

        try await waitFor { setup.fakes.fetch.calls.count == 1 }
        XCTAssertEqual(state.step, .creating(branch: "feat/x"))
        setup.fakes.fetch.resume(.success(nil))

        let worktree = await setup.fakes.client.waitForStart()
        XCTAssertEqual(worktree, createdFolder)
        XCTAssertEqual(state.step, .starting(.codex))
        XCTAssertTrue(setup.fakes.changed.isEmpty)
        XCTAssertTrue(isNewWorktree(state.target))
        XCTAssertEqual(setup.fakes.createBranch.calls.map(\.branch), ["feat/x"])
        await setup.fakes.client.resumeStart(.success("thread"))

        let text = await setup.fakes.client.waitForTurn()
        XCTAssertEqual(text, Self.message)
        XCTAssertTrue(state.isStarting)
        XCTAssertEqual(state.draft, Self.message)
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task.value

        XCTAssertFalse(state.isStarting)
        XCTAssertNil(state.error)
        XCTAssertEqual(state.draft, "")
        XCTAssertEqual(setup.session.phase, .running)
        XCTAssertEqual(setup.session.worktree, createdFolder)
        XCTAssertEqual(setup.session.title, "X")
        XCTAssertEqual(setup.session.messages.map(\.text), [Self.message])
        XCTAssertEqual(setup.fakes.changed.map(\.repository.entries.count), [3])
        XCTAssertEqual(state.selectedItem, state.selectedSession.map { .session(repositoryID, createdFolder, $0) })
        XCTAssertTrue(setup.fakes.remove.calls.isEmpty)
        XCTAssertTrue(setup.fakes.checkedUse.isEmpty)
        await setup.session.close()
    }

    func testFetchedBranchCollisionRenamesBranch() async throws {
        let setup = setup()
        setup.fakes.takenNames = HeldStep { index in
            .success(index == 0 ? .none : TakenNames(branches: ["feat/x"]))
        }
        setup.fakes.fetch = .held
        let state = setup.state
        state.start(launch, session: setup.session, executable: { .found(executable) },
                    isInUseElsewhere: setup.fakes.isInUseElsewhere,
                    onWorktreesChanged: setup.fakes.onWorktreesChanged, onStarted: setup.onStarted)
        try await waitFor { setup.fakes.fetch.calls.count == 1 }
        XCTAssertEqual(state.step, .creating(branch: "feat/x"))
        setup.fakes.fetch.resume(.success(nil))
        _ = await setup.fakes.client.waitForStart()
        XCTAssertEqual(setup.fakes.createBranch.calls.map(\.branch), ["feat/x-2"])
        state.cancel()
    }

    func testFailedFetchAddsNoticeToConversation() async throws {
        let setup = setup()
        setup.fakes.fetch = HeldStep(returning: "fatal: unable to access origin")
        let state = setup.state
        let task = state.start(launch, session: setup.session, executable: { .found(executable) },
                               isInUseElsewhere: setup.fakes.isInUseElsewhere,
                               onWorktreesChanged: setup.fakes.onWorktreesChanged, onStarted: setup.onStarted)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value
        XCTAssertEqual(setup.session.messages.map(\.text), [
            "Couldn't fetch origin/main, so this worktree was created from the last fetched origin/main. "
                + "fatal: unable to access origin",
            Self.message
        ])
        XCTAssertEqual(setup.session.messages.first?.author, .status)
        await setup.session.close()
    }

    func testExistingWorktreeStartsWithoutWaitingForNames() async throws {
        let probe = NamingProbe()
        let setup = setup(namer: probe.namer, sessionNamer: probe.namer)
        setup.fakes.validate = HeldStep(returning: mainFolder)
        let state = setup.state
        state.request(try target("/temporary/main", in: setup.repository))
        let task = state.start(launch, session: setup.session, executable: { .found(executable) },
                               isInUseElsewhere: setup.fakes.isInUseElsewhere,
                               onWorktreesChanged: setup.fakes.onWorktreesChanged, onStarted: setup.onStarted)
        XCTAssertEqual(state.step, .starting(.codex))

        let worktree = await setup.fakes.client.waitForStart()
        XCTAssertEqual(worktree, mainFolder)
        XCTAssertTrue(probe.messages.isEmpty)
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value

        XCTAssertFalse(state.isStarting)
        XCTAssertEqual(setup.session.phase, .running)
        XCTAssertTrue(setup.fakes.base.calls.isEmpty)
        XCTAssertTrue(setup.fakes.createBranch.calls.isEmpty)
        XCTAssertTrue(setup.fakes.changed.isEmpty)
        XCTAssertNil(setup.session.title)
        XCTAssertEqual(state.selectedItem, state.selectedSession.map { .session(repositoryID, mainFolder, $0) })
        try await waitFor { probe.messages == [Self.message] }
        await setup.session.close()
        probe.resolve(0, title: "Late")
    }

    func testCompletionBeforeTurnReplyStillStarts() async throws {
        let setup = setup()
        let task = start(setup)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        setup.fakes.client.emit(.message(ItemKey(thread: "thread", turn: "turn", item: "a"), text: "Done", final: true))
        setup.fakes.client.emit(.completed(thread: "thread", turn: "turn", status: "completed", error: nil))
        try await waitFor { setup.session.messages.count == 2 && setup.session.phase == .ready }
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value

        XCTAssertFalse(setup.state.isStarting)
        XCTAssertNil(setup.state.error)
        XCTAssertEqual(setup.session.phase, .ready)
        XCTAssertEqual(setup.session.messages.map(\.text), [Self.message, "Done"])
        await setup.session.close()
    }

    // MARK: - Cancel

    func testCancelBeforeCreatingReturnsAtOnce() async throws {
        for naming in [true, false] {
            let probe = NamingProbe()
            let setup = setup(namer: naming ? probe.namer : WorkNamer(model: { _ in nil }, propose: { _ in Self.proposal }))
            if !naming { setup.fakes.fetch = .held }
            let state = setup.state
            let task = try XCTUnwrap(start(setup))
            if naming {
                try await waitFor { probe.messages.count == 1 }
            } else {
                try await waitFor { setup.fakes.fetch.calls.count == 1 }
            }

            state.cancel()
            assertReturnedToSetup(setup, error: nil)
            XCTAssertTrue(isNewWorktree(state.target), "\(naming)")
            if naming {
                probe.resolve(0, title: "Late")
            } else {
                setup.fakes.fetch.resume(.success(nil))
            }
            await task.value
            try await Task.sleep(for: .milliseconds(50))
            assertReturnedToSetup(setup, error: nil)
            XCTAssertNil(state.removal, "\(naming)")
            XCTAssertTrue(setup.fakes.createBranch.calls.isEmpty, "\(naming)")
            XCTAssertTrue(setup.fakes.remove.calls.isEmpty, "\(naming)")
            XCTAssertTrue(setup.fakes.changed.isEmpty, "\(naming)")
            let closed = await setup.fakes.client.isClosed
            XCTAssertFalse(closed, "\(naming)")
        }
    }

    func testCancelWhileCreatingTheBranchRemovesItOnceCreated() async throws {
        for created in [true, false] {
            let setup = setup()
            setup.fakes.createBranch = .held
            let state = setup.state
            let task = try XCTUnwrap(start(setup))
            try await waitFor { setup.fakes.createBranch.calls.count == 1 }

            state.cancel()
            XCTAssertEqual(state.step, .removing(branch: "feat/x"))
            XCTAssertTrue(state.isStarting)
            if created {
                setup.fakes.createBranch.resume(.success(
                    NewBranch(main: mainFolder, name: "feat/x", startCommit: "1234567", destination: createdFolder)))
            } else {
                setup.fakes.createBranch.resume(.failure(CancellationError()))
            }
            await task.value
            assertReturnedToSetup(setup, error: nil)
            XCTAssertNil(state.removal, "\(created)")
            XCTAssertTrue(setup.fakes.addWorktree.calls.isEmpty, "\(created)")
            XCTAssertEqual(setup.fakes.remove.calls.map(\.branch.destination), created ? [createdFolder] : [], "\(created)")
            XCTAssertEqual(setup.fakes.changed.count, created ? 1 : 0, "\(created)")
            XCTAssertTrue(isNewWorktree(state.target), "\(created)")
        }
    }

    func testFolderMissingAfterCancelingShowsNoError() async throws {
        let setup = setup()
        setup.fakes.createBranch = .held
        let task = try XCTUnwrap(start(setup))
        try await waitFor { setup.fakes.createBranch.calls.count == 1 }
        setup.state.cancel()
        setup.fakes.createBranch.resume(.failure(NewWorktreeError.folderMissing(Self.location.folder)))
        await task.value
        assertReturnedToSetup(setup, error: nil)
        XCTAssertNil(setup.state.removal)
        XCTAssertTrue(setup.fakes.remove.calls.isEmpty)
    }

    func testCancelWhileAddingTheWorktreeRemovesIt() async throws {
        let setup = setup()
        setup.fakes.addWorktree = .held
        let state = setup.state
        let task = try XCTUnwrap(start(setup))
        try await waitFor { setup.fakes.addWorktree.calls.count == 1 }

        state.cancel()
        XCTAssertEqual(state.step, .removing(branch: "feat/x"))
        XCTAssertTrue(setup.fakes.remove.calls.isEmpty)
        setup.fakes.addWorktree.resume(.failure(CancellationError()))
        await task.value
        assertReturnedToSetup(setup, error: nil)
        XCTAssertEqual(setup.fakes.remove.calls.map(\.branch.name), ["feat/x"])
        let started = await setup.fakes.client.isClosed
        XCTAssertFalse(started)
    }

    func testCancelAfterLaunchingRemovesOnceTheClientCloses() async throws {
        for sendingFirstRequest in [false, true] {
            let setup = setup()
            let state = setup.state
            let task = try XCTUnwrap(start(setup))
            _ = await setup.fakes.client.waitForStart()
            if sendingFirstRequest {
                await setup.fakes.client.resumeStart(.success("thread"))
                _ = await setup.fakes.client.waitForTurn()
            }

            state.cancel()
            XCTAssertEqual(state.step, .removing(branch: "feat/x"))
            XCTAssertEqual(setup.session.phase, .setup)
            XCTAssertEqual(state.draft, Self.message)
            await task.value
            assertReturnedToSetup(setup, error: nil)
            XCTAssertNil(state.removal)
            XCTAssertTrue(setup.session.messages.isEmpty, "\(sendingFirstRequest)")
            XCTAssertEqual(setup.fakes.remove.calls.map(\.clientClosed), [true], "\(sendingFirstRequest)")
            XCTAssertEqual(setup.fakes.changed.map(\.repository.entries.count), [3], "\(sendingFirstRequest)")
            guard case .newWorktree(let repository, _) = state.target else { return XCTFail("New Worktree must stay selected.") }
            XCTAssertEqual(repository.entries.count, 3)
        }
    }

    func testRemovingCantBeCanceledAndBlocksTheNextStart() async throws {
        let setup = setup()
        setup.fakes.remove = .held
        let state = setup.state
        let task = try XCTUnwrap(start(setup))
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
        try await waitFor { setup.fakes.remove.calls.count == 1 }

        XCTAssertEqual(state.step, .removing(branch: "feat/x"))
        XCTAssertEqual(state.step?.canCancel, false)
        XCTAssertTrue(state.isStarting)
        XCTAssertFalse(state.canSend)
        XCTAssertNotNil(state.sessionPlace(), "Removing the repository asks first while removing.")
        state.cancel()
        XCTAssertEqual(state.step, .removing(branch: "feat/x"))
        state.request(try target("/temporary/feature", in: setup.repository))
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertNil(start(setup))

        setup.fakes.remove.resume(.success(.removed))
        await task.value
        assertReturnedToSetup(setup, error: "Codex exited")
        XCTAssertEqual(setup.fakes.remove.calls.count, 1)
        XCTAssertNil(state.sessionPlace())
    }

    // MARK: - Failures

    func testFailureBeforeCreatingKeepsMessageAndShowsReason() async throws {
        let cases: [(Fakes) -> Void] = [
            { $0.base = HeldStep { _ in .failure(NewWorktreeError.noDefaultBranch) } },
            { $0.base = HeldStep { _ in .failure(NewWorktreeError.folderMissing(Self.location.folder)) } },
            { $0.takenNames = HeldStep(returning: TakenNames(branches: ["feat", "feature"])) },
            { $0.createBranch = HeldStep { _ in .failure(NewWorktreeError.git("fatal: invalid reference: origin/main")) } },
            { $0.createBranch = HeldStep { _ in .failure(NewWorktreeError.folderMissing(Self.location.folder)) } },
        ]
        let folderMissing = "Couldn't create the worktree: the folder /temporary/worktrees no longer exists. "
            + "Choose another folder in Settings, then send again."
        let reasons = [
            NewWorktreeError.noDefaultBranch.localizedDescription,
            folderMissing,
            "Couldn't create the worktree: feat/x and its numbered variants are all taken.",
            "Couldn't create the worktree: fatal: invalid reference: origin/main",
            folderMissing,
        ]
        // Startup waits for names only once base has returned.
        let namingCounts = [0, 0, 1, 1, 1]
        for ((configure, reason), namingCount) in zip(zip(cases, reasons), namingCounts) {
            let named = HeldStep<NamingRequest, NameProposal>(returning: Self.proposal)
            let setup = setup(namer: WorkNamer(model: { _ in nil }, propose: { try await named.call($0) }))
            configure(setup.fakes)
            let task = start(setup)
            await task?.value
            assertReturnedToSetup(setup, error: reason)
            XCTAssertEqual(named.calls.count, namingCount, reason)
            XCTAssertNil(setup.state.removal)
            XCTAssertTrue(isNewWorktree(setup.state.target))
            XCTAssertTrue(setup.fakes.changed.isEmpty)
            XCTAssertTrue(setup.fakes.addWorktree.calls.isEmpty)
            XCTAssertTrue(setup.fakes.remove.calls.isEmpty)
            let started = await setup.fakes.client.isClosed
            XCTAssertFalse(started)
        }
    }

    func testFailureAfterCreatingRemovesTheWorktreeAndShowsCLIReason() async throws {
        for failsOnTurn in [false, true] {
            let setup = setup()
            let task = start(setup)
            _ = await setup.fakes.client.waitForStart()
            if failsOnTurn {
                await setup.fakes.client.resumeStart(.success("thread"))
                _ = await setup.fakes.client.waitForTurn()
                await setup.fakes.client.resumeTurn(.failure(CodexFailure("Busy")))
            } else {
                await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited: error: not signed in")))
            }
            await task?.value
            assertReturnedToSetup(setup, error: failsOnTurn ? "Busy" : "Codex exited: error: not signed in")
            XCTAssertNil(setup.state.removal)
            XCTAssertTrue(setup.session.messages.isEmpty)
            XCTAssertNil(setup.session.title)
            XCTAssertEqual(setup.fakes.remove.calls.map(\.branch),
                           [NewBranch(main: mainFolder, name: "feat/x", startCommit: "1234567", destination: createdFolder)])
            XCTAssertEqual(setup.fakes.remove.calls.map(\.clientClosed), [true])
            XCTAssertEqual(setup.fakes.checkedUse, [createdFolder])
            XCTAssertEqual(setup.fakes.changed.map(\.id), [repositoryID])
            XCTAssertEqual(setup.fakes.changed.map(\.repository.entries.count), [3])
            guard case .newWorktree(let repository, _) = setup.state.target else { return XCTFail("New Worktree must stay selected.") }
            XCTAssertEqual(repository.entries.count, 3)
        }
    }

    func testFailedWorktreeAddRemovesTheBranch() async throws {
        let setup = setup()
        setup.fakes.addWorktree = HeldStep { _ in .failure(NewWorktreeError.git("fatal: '/temporary/main/.worktrees/x' already exists")) }
        let task = start(setup)
        await task?.value
        assertReturnedToSetup(setup, error: "Couldn't create the worktree: fatal: '/temporary/main/.worktrees/x' already exists")
        XCTAssertEqual(setup.fakes.remove.calls.map(\.branch.name), ["feat/x"])
        let started = await setup.fakes.client.isClosed
        XCTAssertFalse(started)
    }

    func testRemovalResultIsShownWithTheError() async throws {
        let results: [WorktreeRemoval] = [.failed("Couldn't remove x: fatal: no"), .kept("Kept x because the worktree has changes.")]
        for result in results {
            let setup = setup()
            setup.fakes.remove = HeldStep(returning: result)
            let task = start(setup)
            _ = await setup.fakes.client.waitForStart()
            await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
            await task?.value
            assertReturnedToSetup(setup, error: "Codex exited")
            XCTAssertEqual(setup.state.removal, result)
            XCTAssertTrue(setup.state.canSend)
            XCTAssertEqual(setup.fakes.changed.map(\.repository.entries.count), [3])
        }
    }

    func testUnreadableListKeepsTheTarget() async throws {
        let setup = setup()
        setup.fakes.list = HeldStep { _ in .failure(CocoaError(.fileNoSuchFile)) }
        let task = start(setup)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
        await task?.value
        assertReturnedToSetup(setup, error: "Codex exited")
        XCTAssertEqual(setup.fakes.remove.calls.count, 1)
        XCTAssertTrue(setup.fakes.changed.isEmpty)
        guard case .newWorktree(let repository, _) = setup.state.target else { return XCTFail("New Worktree must stay selected.") }
        XCTAssertEqual(repository.entries.count, 2)
    }

    func testWorktreeUsedByAnotherWindowIsKept() async throws {
        for usedFolder in [createdFolder, mainFolder] {
            let setup = setup()
            setup.fakes.usedElsewhere = [usedFolder]
            let task = start(setup)
            _ = await setup.fakes.client.waitForStart()
            await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
            await task?.value
            assertReturnedToSetup(setup, error: "Codex exited")
            XCTAssertEqual(setup.fakes.checkedUse, [createdFolder])
            let closed = await setup.fakes.client.isClosed
            XCTAssertTrue(closed)
            if usedFolder == createdFolder {
                XCTAssertTrue(setup.fakes.remove.calls.isEmpty)
                XCTAssertEqual(setup.state.removal, .kept("Kept \(createdFolder.path) and branch feat/x because another "
                                                          + "Quetzal window is using the worktree."))
            } else {
                XCTAssertEqual(setup.fakes.remove.calls.count, 1)
                XCTAssertNil(setup.state.removal)
            }
            XCTAssertEqual(setup.fakes.changed.map(\.repository.entries.count), [3])
        }
    }

    func testRemovalIsClearedByTheNextStartAndBySelecting() async throws {
        for clearsBySelecting in [false, true] {
            let setup = setup()
            setup.fakes.remove = HeldStep(returning: .kept("Kept x."))
            let task = start(setup)
            _ = await setup.fakes.client.waitForStart()
            await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
            await task?.value
            XCTAssertNotNil(setup.state.removal)
            if clearsBySelecting {
                setup.state.request(try target("/temporary/feature", in: setup.repository))
            } else {
                setup.fakes.base = .held
                start(setup)
                setup.state.cancel()
            }
            XCTAssertNil(setup.state.removal, "\(clearsBySelecting)")
            XCTAssertNil(setup.state.error, "\(clearsBySelecting)")
        }
    }

    func testFailedStartInAnExistingWorktreeRemovesNothing() async throws {
        let setup = setup()
        setup.fakes.validate = HeldStep(returning: mainFolder)
        setup.state.request(try target("/temporary/main", in: setup.repository))
        let task = start(setup)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
        await task?.value
        assertReturnedToSetup(setup, error: "Codex exited")
        XCTAssertNil(setup.state.removal)
        XCTAssertTrue(setup.fakes.remove.calls.isEmpty)
        XCTAssertTrue(setup.fakes.checkedUse.isEmpty)
    }

    func testFailureWithoutNoticeUsesGenericReason() async throws {
        let first = ControlledAgentClient(), second = ControlledAgentClient()
        var clients = [first, second]
        let setup = setup(connect: { _, _ in clients.removeFirst() })
        setup.fakes.validate = HeldStep(returning: mainFolder)
        setup.state.request(try target("/temporary/main", in: setup.repository))
        let earlier = Task { await setup.session.start(worktree: mainFolder, settings: launch.settings, executable: executable) }
        _ = await first.waitForStart()

        let task = start(setup)
        await task?.value
        assertReturnedToSetup(setup, error: "Couldn't start Codex.")
        await earlier.value
    }

    func testExecutableChoice() async throws {
        let setup = setup()
        start(setup, executable: .notExecutable)
        XCTAssertEqual(setup.state.error, "Choose a file with execute permission.")
        XCTAssertFalse(setup.state.isStarting)

        let task = start(setup, executable: .canceled)
        XCTAssertNil(task)
        XCTAssertNil(setup.state.error)
        XCTAssertFalse(setup.state.isStarting)
        XCTAssertEqual(setup.state.draft, Self.message)
        XCTAssertTrue(setup.fakes.base.calls.isEmpty)
        XCTAssertTrue(setup.fakes.validate.calls.isEmpty)
    }

    func testFailedValidationClearsTarget() async throws {
        let setup = setup()
        setup.state.request(try target("/temporary/main", in: setup.repository))
        let task = start(setup)
        await task?.value
        XCTAssertNil(setup.state.target)
        XCTAssertNil(setup.state.selectedItem)
        XCTAssertEqual(setup.state.error, CocoaError(.fileNoSuchFile).localizedDescription)
        XCTAssertFalse(setup.state.isStarting)
        XCTAssertEqual(setup.state.draft, Self.message)
        XCTAssertEqual(setup.state.unavailableReason, "Choose a folder to start a session.")
    }

    func testCanceledValidationResultIsDiscardedByTheNextStart() async throws {
        for outcome in [Result<URL, Error>.success(mainFolder), .failure(CocoaError(.fileNoSuchFile))] {
            let setup = setup()
            let held = HeldStep<WorktreeSelection, URL>.held
            setup.fakes.validate = held
            let other = URL(fileURLWithPath: "/temporary/feature", isDirectory: true)
            setup.state.request(try target("/temporary/main", in: setup.repository))
            let first = try XCTUnwrap(start(setup))
            try await waitFor { held.calls.count == 1 }
            setup.state.cancel()

            setup.state.request(try target("/temporary/feature", in: setup.repository))
            setup.fakes.validate = HeldStep(returning: other)
            start(setup)
            let worktree = await setup.fakes.client.waitForStart()
            XCTAssertEqual(worktree, other)

            held.resume(outcome)
            await first.value
            XCTAssertTrue(setup.state.isStarting)
            XCTAssertNil(setup.state.error)
            XCTAssertEqual(setup.state.selectedItem, .worktree(repositoryID, other))
            setup.state.cancel()
        }
    }

    func testRequestIsIgnoredWhileStarting() async throws {
        let setup = setup()
        setup.fakes.base = .held
        let state = setup.state
        let task = start(setup)
        state.request(try target("/temporary/feature", in: setup.repository))
        state.selectSession(SessionID(), in: try target("/temporary/feature", in: setup.repository))
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertNil(state.selectedSession)
        XCTAssertNil(state.start(launch, session: setup.session, executable: { .found(executable) }, isInUseElsewhere: { _ in false },
                                 onWorktreesChanged: { _, _ in }, onStarted: { _, target in (target, nil) }))
        state.cancel()
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.failure(CancellationError()))
        await task?.value
    }

    // MARK: - Switching targets

    func testRequestInSetupSelectsTargetAndClearsError() async throws {
        let setup = setup()
        start(setup, executable: .notExecutable)
        XCTAssertNotNil(setup.state.error)

        setup.state.request(try target("/temporary/feature", in: setup.repository))
        let feature = URL(fileURLWithPath: "/temporary/feature", isDirectory: true)
        XCTAssertEqual(setup.state.target?.item, .worktree(repositoryID, feature))
        XCTAssertEqual(setup.state.selectedItem, setup.state.target?.item)
        XCTAssertNil(setup.state.error)
        XCTAssertTrue(setup.state.canSend)
    }

    func testNewSessionSelectsNewWorktreeOfTheSelectedRepository() async throws {
        let setup = setup()
        try await startSession(setup)
        let state = setup.state
        let list = repositoryList([repositoryID])
        let id = try XCTUnwrap(state.selectedSession)
        state.draft = "Keep me"

        state.requestNewSession(in: list)
        XCTAssertNil(state.selectedSession)
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertEqual(setup.session.phase, .running, "Leaving a session keeps it running.")
        XCTAssertNotNil(setup.sessions.session(id))

        state.request(try target("/temporary/feature", in: setup.repository))
        state.requestNewSession(in: list)
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertEqual(state.draft, "Keep me")
        await setup.session.close()
    }

    func testNewSessionSelectsTheFolderOutsideGitOfTheSelection() throws {
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let folder = RepositoryWorktrees(folderOutsideGit: URL(fileURLWithPath: "/temporary/notes", isDirectory: true))
        let list = repositoryList([repositoryID])
        state.repositoriesChanged(list, sessions: sessionStore())
        let target = try XCTUnwrap(folder.openingTarget(in: repositoryID))
        state.selectSession(SessionID(), in: target)
        state.requestNewSession(in: list)
        XCTAssertNil(state.selectedSession)
        XCTAssertEqual(state.selectedItem, target.item)
    }

    func testNewSessionWithoutASelectionUsesTheFirstLoadedRepository() async throws {
        let held = HeldLists()
        let ids = [RepositoryID(), RepositoryID(), RepositoryID()]
        let list = try await loadingList(held, ids)
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        state.requestNewSession(in: list)
        XCTAssertNil(state.target)

        try await finish(held, list, ids[2], .success(repository(["/temporary/third"])))
        try await finish(held, list, ids[1], .success(repository(["/temporary/second"])))
        state.requestNewSession(in: list)
        XCTAssertEqual(state.selectedItem, .newWorktree(ids[1]))
        try await finish(held, list, ids[0], .failure(CocoaError(.fileNoSuchFile)))
    }

    func testSwitchingBetweenSessionsAndWorktreesNeverAsks() async throws {
        let setup = setup()
        try await startSession(setup)
        let state = setup.state
        let id = try XCTUnwrap(state.selectedSession)
        let main = try target("/temporary/main", in: setup.repository)
        let feature = try target("/temporary/feature", in: setup.repository)

        state.request(feature)
        XCTAssertEqual(state.selectedItem, feature.item)
        XCTAssertNil(state.selectedSession)
        XCTAssertEqual(setup.session.phase, .running, "Leaving a session keeps it running.")

        state.selectSession(id, in: main)
        XCTAssertEqual(state.selectedItem, .session(repositoryID, mainFolder, id))
        XCTAssertEqual(state.selectionToSave, SavedSelection(repository: repositoryID, worktree: mainFolder.path, session: id))
        XCTAssertEqual(state.lastChoice?.selection.session, id)

        state.request(main)
        XCTAssertEqual(state.selectedItem, main.item, "Selecting the session's worktree shows its setup screen.")
        state.request(.newWorktree(setup.repository, repositoryID))
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertEqual(setup.session.phase, .running)
        await setup.session.close()
    }

    func testRemovedRepositoryClearsOnlyItsTargetAndError() throws {
        let setup = setup()
        let state = setup.state
        state.request(try target("/temporary/main", in: setup.repository))
        start(setup, executable: .notExecutable)
        XCTAssertNotNil(state.error)
        let other = RepositoryID()

        state.repositoriesChanged(repositoryList([repositoryID]), sessions: setup.sessions)
        XCTAssertEqual(state.target?.repositoryID, repositoryID)
        XCTAssertNotNil(state.error)
        XCTAssertTrue(state.hasRepository)

        state.repositoriesChanged(repositoryList([other]), sessions: setup.sessions)
        XCTAssertNil(state.target)
        XCTAssertNil(state.selectedItem)
        XCTAssertNil(state.error)
        XCTAssertTrue(state.hasRepository)
        XCTAssertEqual(state.unavailableReason, "Choose a folder to start a session.")

        state.repositoriesChanged(repositoryList([]), sessions: setup.sessions)
        XCTAssertFalse(state.hasRepository)
        XCTAssertFalse(state.canSend)
    }

    func testFinishOpeningSelectsTheOpenedRepository() async throws {
        let other = RepositoryID()
        let opened = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        let setup = setup()
        try await startSession(setup)
        let state = setup.state
        XCTAssertNotNil(state.selectedSession)
        state.finishOpening(state.beginOpening(), target: opened)
        XCTAssertEqual(state.target?.item, .newWorktree(other))
        XCTAssertNil(state.selectedSession)
        XCTAssertEqual(setup.session.phase, .running)
        await setup.session.close()
    }

    func testChoiceAfterOpeningCancelsItsSelection() throws {
        let setup = setup()
        let state = setup.state
        let other = RepositoryID()
        let opened = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        let token = state.beginOpening()
        let chosen = try target("/temporary/feature", in: setup.repository)
        state.request(chosen)
        state.finishOpening(token, target: opened)
        XCTAssertEqual(state.target?.item, chosen.item)
    }

    func testLaterOpeningCancelsTheEarlierSelection() throws {
        let setup = setup()
        let state = setup.state
        let first = RepositoryID(), second = RepositoryID()
        let earlier = state.beginOpening()
        let later = state.beginOpening()
        state.finishOpening(earlier, target: .newWorktree(repository(["/temporary/first"]), first))
        XCTAssertEqual(state.target?.item, .newWorktree(repositoryID))
        state.finishOpening(later, target: .newWorktree(repository(["/temporary/second"]), second))
        XCTAssertEqual(state.target?.item, .newWorktree(second))
    }

    func testFinishOpeningWhileStartingKeepsTheTarget() async throws {
        let setup = setup()
        setup.fakes.base = .held
        let state = setup.state
        let other = RepositoryID()
        let token = state.beginOpening()
        let task = start(setup)
        XCTAssertTrue(state.isStarting)
        state.finishOpening(token, target: .newWorktree(repository(["/temporary/other"]), other))
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))

        state.cancel()
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.failure(CancellationError()))
        await task?.value
        state.finishOpening(token, target: .newWorktree(repository(["/temporary/other"]), other))
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
    }

    // MARK: - Removed repositories

    /// Starts a session in the main worktree and waits until the first request is accepted.
    private func startSession(_ setup: Setup) async throws {
        setup.fakes.validate = HeldStep(returning: mainFolder)
        setup.state.request(try target("/temporary/main", in: setup.repository))
        let task = start(setup)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value
    }

    func testRemovingTheStartupRepositoryCancelsStartup() async throws {
        for launching in [false, true] {
            let setup = setup()
            if !launching { setup.fakes.base = .held }
            let state = setup.state
            let task = try XCTUnwrap(start(setup))
            if launching {
                _ = await setup.fakes.client.waitForStart()
            } else {
                try await waitFor { setup.fakes.base.calls.count == 1 }
                XCTAssertEqual(state.step, .naming)
            }
            XCTAssertEqual(state.sessionPlace()?.repository, repositoryID)

            state.repositoriesChanged(repositoryList([RepositoryID()]), sessions: setup.sessions)
            XCTAssertNil(state.error, "\(launching)")
            XCTAssertNil(state.target, "\(launching)")
            XCTAssertEqual(setup.session.phase, .setup, "\(launching)")
            if launching {
                // The new worktree's branch was created, so startup goes on to remove it.
                XCTAssertEqual(state.step, .removing(branch: "feat/x"))
                XCTAssertEqual(state.sessionPlace()?.repository, repositoryID)
            } else {
                XCTAssertNil(state.step)
                XCTAssertNil(state.sessionPlace())
                setup.fakes.base.resume(.failure(CancellationError()))
            }
            await task.value
            XCTAssertNil(state.step, "\(launching)")
            XCTAssertNil(state.error, "\(launching)")
            XCTAssertNil(state.removal, "\(launching)")
            XCTAssertNil(state.target, "\(launching)")
            XCTAssertNil(state.sessionPlace(), "\(launching)")
            XCTAssertEqual(setup.fakes.remove.calls.map(\.branch.name), launching ? ["feat/x"] : [], "\(launching)")
            XCTAssertEqual(setup.fakes.remove.calls.map(\.clientClosed), launching ? [true] : [], "\(launching)")
        }
    }

    func testRemovingARepositoryLeavesStartedSessionsToTheStore() async throws {
        let setup = setup()
        try await startSession(setup)
        XCTAssertEqual(setup.session.phase, .running)
        XCTAssertEqual(setup.fakes.started, [repositoryID])
        let other = RepositoryID()

        setup.state.repositoriesChanged(repositoryList([repositoryID]), sessions: setup.sessions)
        XCTAssertNotNil(setup.state.selectedSession)
        setup.state.repositoriesChanged(repositoryList([other]), sessions: setup.sessions)
        XCTAssertEqual(setup.session.phase, .running, "The window no longer closes started sessions.")
        XCTAssertNil(setup.state.target)
        XCTAssertNil(setup.state.selectedSession)
        XCTAssertNil(setup.state.selectedItem)
        await setup.session.close()
    }

    func testSelectedSessionIsClearedWhenItsWorktreeLeavesTheList() async throws {
        let setup = setup()
        try await startSession(setup)
        let state = setup.state
        XCTAssertNotNil(state.selectedSession)
        let reloaded = repository(["/temporary/feature"])
        let loading = repositoryList([repositoryID])
        state.repositoriesChanged(loading, sessions: setup.sessions)
        XCTAssertNotNil(state.selectedSession, "A repository that is loading keeps the selection.")
        let sameID = repositoryList([repositoryID], list: { _ in reloaded })
        sameID.loadSaved()
        try await waitFor { sameID.target(for: .newWorktree(self.repositoryID)) != nil }
        state.repositoriesChanged(sameID, sessions: setup.sessions)
        XCTAssertNil(state.selectedSession)
        XCTAssertNil(state.target)
        XCTAssertEqual(state.unavailableReason, "Choose a folder to start a session.")
        XCTAssertEqual(setup.session.phase, .running)
        await setup.session.close()
    }

    func testSessionPlaceFollowsOnlyStartup() async throws {
        XCTAssertNil(WorktreeSessionStart(namer: .fallbackOnly).sessionPlace())
        let setup = setup()
        let state = setup.state
        let session = setup.session
        XCTAssertNil(state.sessionPlace(), "Selecting alone doesn't register a session.")

        setup.fakes.base = .held
        let token = state.beginOpening()
        let canceled = start(setup)
        state.finishOpening(token, target: .newWorktree(repository(["/temporary/other"]), RepositoryID()))
        XCTAssertEqual(state.sessionPlace(), SessionPlace(repository: repositoryID, worktree: nil))
        state.cancel()
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.failure(CancellationError()))
        await canceled?.value
        XCTAssertNil(state.sessionPlace())

        setup.fakes.base = HeldStep(returning: Self.base)
        let held = HeldStep<NewBranch, CreatedWorktree>.held
        setup.fakes.addWorktree = held
        let task = start(setup)
        try await waitFor { held.calls.count == 1 }
        XCTAssertEqual(state.sessionPlace(), SessionPlace(repository: repositoryID, worktree: nil))
        held.resume(.success(CreatedWorktree(
            directory: createdFolder,
            selection: WorktreeSelection(worktree: GitWorktree(directory: createdFolder, isPrunable: false),
                                         repository: setup.repository))))
        _ = await setup.fakes.client.waitForStart()
        XCTAssertEqual(state.sessionPlace(), SessionPlace(repository: repositoryID, worktree: createdFolder))
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value
        XCTAssertNil(state.sessionPlace(), "A started session belongs to the store.")
        await session.close()

        let client = ControlledAgentClient()
        let existing = self.setup(connect: { _, _ in client })
        existing.fakes.validate = .held
        existing.state.request(try target("/temporary/main", in: existing.repository))
        let started = start(existing)
        XCTAssertEqual(existing.state.sessionPlace(), SessionPlace(repository: repositoryID, worktree: mainFolder))
        try await waitFor { existing.fakes.validate.calls.count == 1 }
        existing.fakes.validate.resume(.success(mainFolder))
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        await started?.value
        XCTAssertNil(existing.state.sessionPlace())
        XCTAssertTrue(existing.sessions.isUsing(mainFolder))
        await existing.session.close()

        let removing = self.setup()
        removing.fakes.remove = .held
        let failed = start(removing)
        _ = await removing.fakes.client.waitForStart()
        await removing.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
        try await waitFor { removing.fakes.remove.calls.count == 1 }
        XCTAssertEqual(removing.state.step, .removing(branch: "feat/x"))
        XCTAssertEqual(removing.state.sessionPlace(),
                       SessionPlace(repository: repositoryID, worktree: createdFolder))
        removing.fakes.remove.resume(.success(.removed))
        await failed?.value
        XCTAssertNil(removing.state.sessionPlace())
    }

    // MARK: - Restoring the selection

    private var feature: URL { URL(fileURLWithPath: "/temporary/feature", isDirectory: true) }
    private var restoredRepository: RepositoryWorktrees {
        repository(["/temporary/main", "/temporary/feature", "/temporary/gone"], prunable: ["/temporary/gone"])
    }

    func testRestoringSelectsAtOnceWhenTheRepositoryIsLoaded() async throws {
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(restoredRepository))
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let sessions = sessionStore()
        state.repositoriesChanged(list, sessions: sessions)
        let saved = SavedSelection(repository: repositoryID, worktree: feature.path)
        state.beginRestoring(saved, in: list, sessions: sessionStore())
        XCTAssertEqual(state.target?.item, .worktree(repositoryID, feature))
                XCTAssertEqual(state.selectionToSave, saved)
        XCTAssertEqual(state.lastChoice?.selection, saved)
    }

    func testRestoringWaitsForTheRepositoryToLoad() async throws {
        for worktree in [feature.path, nil] {
            let held = HeldLists()
            let list = try await loadingList(held, [repositoryID])
            let state = WorktreeSessionStart(namer: .fallbackOnly)
            let sessions = sessionStore()
            let saved = SavedSelection(repository: repositoryID, worktree: worktree)
            state.beginRestoring(saved, in: list, sessions: sessionStore())
            state.repositoriesChanged(list, sessions: sessions)
            XCTAssertNil(state.target)
            XCTAssertNil(state.selectionToSave)

            try await finish(held, list, repositoryID, .success(restoredRepository))
            state.repositoriesChanged(list, sessions: sessions)
            XCTAssertEqual(state.target?.item, worktree == nil ? .newWorktree(repositoryID) : .worktree(repositoryID, feature))
                        XCTAssertEqual(state.selectionToSave, saved)
        }
    }

    func testRestoringSelectsNothingWhenTheSelectionIsGone() async throws {
        enum Outcome: CaseIterable { case failed, removed, missingWorktree, prunableWorktree }
        for outcome in Outcome.allCases {
            let held = HeldLists()
            let list = try await loadingList(held, [repositoryID, RepositoryID()])
            let state = WorktreeSessionStart(namer: .fallbackOnly)
            let sessions = sessionStore()
            let path = switch outcome {
            case .missingWorktree: "/temporary/missing"
            case .prunableWorktree: "/temporary/gone"
            case .failed, .removed: feature.path
            }
            state.beginRestoring(SavedSelection(repository: repositoryID, worktree: path), in: list, sessions: sessionStore())
            switch outcome {
            case .failed: try await finish(held, list, repositoryID, .failure(CocoaError(.fileNoSuchFile)))
            case .removed: list.remove(repositoryID)
            case .missingWorktree, .prunableWorktree: try await finish(held, list, repositoryID, .success(restoredRepository))
            }
            state.repositoriesChanged(list, sessions: sessions)
            XCTAssertNil(state.target, "\(outcome)")
            XCTAssertEqual(state.selectionToSave, .nothing, "\(outcome)")
            XCTAssertNil(state.lastChoice, "\(outcome)")
            held.finish(URL(fileURLWithPath: "/temporary/\(repositoryID.rawValue.uuidString)", isDirectory: true),
                        .failure(CancellationError()))
        }
    }

    func testChoosingWhileRestoringWaitsCancelsTheRestoration() async throws {
        enum Choice: CaseIterable { case request, selectSession, beginOpening, finishOpening }
        let other = RepositoryID()
        let otherTarget = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        for choice in Choice.allCases {
            let held = HeldLists()
            let list = try await loadingList(held, [repositoryID])
            let state = WorktreeSessionStart(namer: .fallbackOnly)
            let sessions = sessionStore()
            // An opening that began before the restoration also ends it once its repository loads.
            let token = choice == .finishOpening ? state.beginOpening() : nil
            state.beginRestoring(SavedSelection(repository: repositoryID, worktree: feature.path), in: list, sessions: sessionStore())
            if token == nil { XCTAssertNil(state.selectionToSave, "\(choice)") }
            switch choice {
            case .request: state.request(otherTarget)
            case .selectSession: state.selectSession(SessionID(), in: otherTarget)
            case .beginOpening: _ = state.beginOpening()
            case .finishOpening: state.finishOpening(try XCTUnwrap(token), target: otherTarget)
            }
            try await finish(held, list, repositoryID, .success(restoredRepository))
            state.repositoriesChanged(list, sessions: sessions)
            XCTAssertNotEqual(state.target?.item, .worktree(repositoryID, feature), "\(choice)")
            XCTAssertNotNil(state.selectionToSave, "\(choice)")
        }
    }

    func testRestoringNothingEndsAtOnce() {
        for saved in [nil, SavedSelection.nothing] {
            let state = WorktreeSessionStart(namer: .fallbackOnly)
            XCTAssertNil(state.selectionToSave)
            state.beginRestoring(saved, in: repositoryList([repositoryID]), sessions: sessionStore())
            XCTAssertNil(state.target)
            XCTAssertEqual(state.selectionToSave, .nothing)
            XCTAssertNil(state.lastChoice)
        }
    }

    func testSelectionToSaveFollowsTheTargetAndSession() throws {
        let repository = repository(["/temporary/main", "/temporary/feature"])
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        state.beginRestoring(nil, in: repositoryList([repositoryID]), sessions: sessionStore())
        let main = try target("/temporary/main", in: repository)
        state.request(main)
        let saved = SavedSelection(repository: repositoryID, worktree: "/temporary/main")
        XCTAssertEqual(state.selectionToSave, saved)
        let id = SessionID()
        state.selectSession(id, in: main)
        XCTAssertEqual(state.selectionToSave, SavedSelection(repository: repositoryID, worktree: "/temporary/main", session: id))
        state.request(.newWorktree(repository, repositoryID))
        XCTAssertEqual(state.selectionToSave, SavedSelection(repository: repositoryID, worktree: nil))
    }

    func testLastChoiceChangesOnlyWhenATargetIsChosen() async throws {
        let setup = setup()
        let state = setup.state
        // setup selects New Worktree through finishOpening.
        let opened = try XCTUnwrap(state.lastChoice)
        XCTAssertEqual(opened.selection, SavedSelection(repository: repositoryID, worktree: nil))

        let main = try target("/temporary/main", in: setup.repository)
        state.request(main)
        let requested = try XCTUnwrap(state.lastChoice)
        XCTAssertEqual(requested.selection, SavedSelection(repository: repositoryID, worktree: "/temporary/main"))

        state.request(main)
        XCTAssertNotEqual(state.lastChoice?.id, requested.id, "Choosing the same target again is a new choice.")
        XCTAssertEqual(state.lastChoice?.selection, requested.selection)
        let again = state.lastChoice

        let feature = try target("/temporary/feature", in: setup.repository)
        state.request(feature)
        XCTAssertEqual(state.lastChoice?.selection, SavedSelection(repository: repositoryID, worktree: "/temporary/feature"))

        let beforeValidation = state.lastChoice
        let task = start(setup)
        await task?.value
        XCTAssertNil(state.target, "Validation fails with the default fakes.")
        XCTAssertEqual(state.lastChoice, beforeValidation)

        state.request(main)
        let beforeRemoval = state.lastChoice
        state.repositoriesChanged(repositoryList([]), sessions: setup.sessions)
        XCTAssertNil(state.target)
        XCTAssertEqual(state.lastChoice, beforeRemoval)
    }

    func testStartedSessionIsTheLastChoice() async throws {
        let setup = setup()
        let task = start(setup)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value
        let id = try XCTUnwrap(setup.state.selectedSession)
        XCTAssertEqual(setup.state.lastChoice?.selection,
                       SavedSelection(repository: repositoryID, worktree: createdFolder.path, session: id))
        await setup.session.close()
    }

    func testAcceptedFirstRequestHandsTheSessionToTheStoreAndSelectsIt() async throws {
        let setup = setup()
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(setup.repository))
        let task = try XCTUnwrap(setup.state.start(
            launch, session: setup.session,
            executable: { .found(executable) }, isInUseElsewhere: setup.fakes.isInUseElsewhere,
            onWorktreesChanged: { id, repository in
                setup.fakes.onWorktreesChanged(id, repository)
                list.show(repository, in: id)
            },
            onStarted: { session, target in
                setup.fakes.started.append(target.repositoryID)
                return setup.sessions.adoptStarted(session, at: target, in: list)
            }
        ))
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        XCTAssertTrue(setup.fakes.started.isEmpty)
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task.value
        XCTAssertEqual(setup.fakes.started, [repositoryID])
        let id = try XCTUnwrap(setup.state.selectedSession)
        XCTAssertTrue(setup.sessions.session(id) === setup.session)
        XCTAssertEqual(setup.state.selectedItem, .session(repositoryID, createdFolder, id))
        XCTAssertEqual(setup.state.lastChoice?.selection,
                       SavedSelection(repository: repositoryID, worktree: createdFolder.path, session: id))
        XCTAssertEqual(setup.fakes.changed.count, 1, "The new worktree is listed before the session is selected.")
        let worktree = GitWorktree(directory: createdFolder, isPrunable: false)
        XCTAssertEqual(setup.sessions.records(in: worktree, repositoryIdentity: setup.repository.identity).map(\.id), [id])
        await setup.session.close()
    }

    func testAcceptedFirstRequestSelectsAndSavesTheExistingWorktreeSession() async throws {
        let setup = setup()
        setup.state.request(try target(mainFolder.path, in: setup.repository))
        setup.fakes.validate = HeldStep(returning: mainFolder)
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(setup.repository))
        let task = try XCTUnwrap(setup.state.start(
            launch, session: setup.session,
            executable: { .found(executable) }, isInUseElsewhere: { _ in false }, onWorktreesChanged: { _, _ in },
            onStarted: { setup.sessions.adoptStarted($0, at: $1, in: list) }
        ))
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task.value

        let id = try XCTUnwrap(setup.state.selectedSession)
        XCTAssertEqual(setup.state.selectedItem, .session(repositoryID, mainFolder, id))
        XCTAssertEqual(setup.state.lastChoice?.selection,
                       SavedSelection(repository: repositoryID, worktree: mainFolder.path, session: id))
        await setup.session.close()
    }

    func testCatalogReplacementDuringFirstSendDoesNotSelectOriginalSession() async throws {
        let setup = setup()
        let path = "/temporary/main"
        let existing = try target(path, in: setup.repository)
        guard case .existing(let original, _) = existing else { return XCTFail("Expected an existing worktree.") }
        setup.state.request(existing)
        setup.fakes.validate = HeldStep(returning: original.worktree.resolvedDirectory)
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(setup.repository))
        let task = setup.state.start(
            launch, session: setup.session,
            executable: { .found(executable) }, isInUseElsewhere: { _ in false }, onWorktreesChanged: { _, _ in },
            onStarted: { setup.sessions.adoptStarted($0, at: $1, in: list) }
        )
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()

        let replacement = repository(["/temporary/replacement", path])
        let folder = try XCTUnwrap(list.entry(repositoryID)?.folder)
        let reload = list.open(folder)
        try await waitFor { held.waiting[folder] != nil }
        held.finish(folder, .success(replacement))
        _ = await reload.value
        setup.state.repositoriesChanged(list, sessions: setup.sessions)

        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value
        XCTAssertEqual(setup.sessions.records.first?.repositoryIdentity.map(OpenedFolderIdentity.repository),
                       setup.repository.identity)
        XCTAssertEqual(setup.sessions.records.count, 1)
        XCTAssertEqual(setup.state.target?.repository.identity, replacement.identity)
        XCTAssertNil(setup.state.selectedSession)
        XCTAssertNil(setup.state.lastChoice?.selection.session)
        await setup.session.close()
    }

    func testFailedOrCanceledStartHandsNothingToTheStore() async throws {
        let failed = setup()
        failed.sessions.onEvent = { event, _, _ in XCTFail("The store reported \(event).") }
        let failing = start(failed)
        _ = await failed.fakes.client.waitForStart()
        await failed.fakes.client.resumeStart(.failure(CodexFailure("Codex exited")))
        await failing?.value
        XCTAssertTrue(failed.fakes.started.isEmpty)
        XCTAssertNil(failed.state.selectedSession)

        let canceled = setup()
        canceled.sessions.onEvent = { event, _, _ in XCTFail("The store reported \(event).") }
        let canceling = start(canceled)
        _ = await canceled.fakes.client.waitForStart()
        canceled.state.cancel()
        await canceling?.value
        XCTAssertTrue(canceled.fakes.started.isEmpty)
        XCTAssertTrue(canceled.sessions.records.isEmpty)
    }

    func testRestoringSelectsTheSavedSessionWhileItIsListed() async throws {
        let setup = setup()
        try await startSession(setup)
        let id = try XCTUnwrap(setup.state.selectedSession)
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(restoredRepository))
        for (session, expected) in [(id, WorktreeListItem.session(repositoryID, mainFolder, id)),
                                    (SessionID(), .worktree(repositoryID, mainFolder))] {
            let state = WorktreeSessionStart(namer: .fallbackOnly)
            state.beginRestoring(SavedSelection(repository: repositoryID, worktree: mainFolder.path, session: session),
                                 in: list, sessions: setup.sessions)
            XCTAssertEqual(state.selectedItem, expected)
        }
        let old = try JSONDecoder().decode(SavedSelection.self, from: Data(#"{"repository":{"rawValue":"\#(repositoryID.rawValue.uuidString)"},"worktree":"/temporary/main"}"#.utf8))
        XCTAssertEqual(old, SavedSelection(repository: repositoryID, worktree: "/temporary/main"))
        XCTAssertNil(old.session)
        await setup.session.close()
    }

    func testRestoringUsesSetupWhenTheSavedSessionBelongsToAnotherRepository() async throws {
        let setup = setup()
        try await startSession(setup)
        let id = try XCTUnwrap(setup.state.selectedSession)
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(repository(["/temporary/replacement", mainFolder.path])))

        let state = WorktreeSessionStart(namer: .fallbackOnly)
        state.beginRestoring(SavedSelection(repository: repositoryID, worktree: mainFolder.path, session: id),
                             in: list, sessions: setup.sessions)
        XCTAssertEqual(state.selectedItem, .worktree(repositoryID, mainFolder))
        XCTAssertNil(state.selectedSession)
        await setup.session.close()
    }

    func testWindowThatChoosesNothingKeepsTheOtherWindowsLastSelection() async throws {
        let store = makeStore()
        let list = repositoryList([repositoryID], store: store)
        let sessions = sessionStore()
        func save(_ state: WorktreeSessionStart) {
            if let choice = state.lastChoice { list.saveLastSelection(choice.selection) }
        }
        let first = WorktreeSessionStart(namer: .fallbackOnly)
        first.beginRestoring(nil, in: list, sessions: sessionStore())
        first.repositoriesChanged(list, sessions: sessions)
        first.request(try target("/temporary/main", in: repository(["/temporary/main"])))
        save(first)

        let second = WorktreeSessionStart(namer: .fallbackOnly)
        second.beginRestoring(nil, in: list, sessions: sessionStore())
        second.repositoriesChanged(list, sessions: sessions)
        save(second)
        XCTAssertNil(second.lastChoice)

        let relaunched = repositoryList([repositoryID], store: store)
        XCTAssertEqual(relaunched.takeLastSelection(), SavedSelection(repository: repositoryID, worktree: "/temporary/main"))
    }

    func testReadingTheRepositoryAgainUpdatesTheSelectedTarget() async throws {
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(repository(["/temporary/main"], support: .noOrigin)))
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let sessions = sessionStore()
        state.repositoriesChanged(list, sessions: sessions)
        state.request(try XCTUnwrap(list.target(for: .newWorktree(repositoryID))))
        state.draft = "Message"
        XCTAssertEqual(state.unavailableReason, NewWorktreeSupport.noOrigin.unavailableReason)

        let folder = try XCTUnwrap(list.entry(repositoryID)?.folder)
        let reopened = list.open(folder)
        try await waitFor { held.waiting[folder] != nil }
        held.finish(folder, .success(repository(["/temporary/main"])))
        _ = await reopened.value
        state.repositoriesChanged(list, sessions: sessions)
        XCTAssertNil(state.unavailableReason)
        XCTAssertTrue(state.canSend)
        XCTAssertEqual(state.target?.repository.newWorktree, .available(defaultBranch: "main", repositoryPath: "local/main"))
    }

    func testReadingTheRepositoryAgainKeepsTheTargetWhileStarting() async throws {
        let setup = setup()
        setup.fakes.base = .held
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(repository(["/temporary/main"], support: .noOrigin)))
        let task = start(setup)
        XCTAssertTrue(setup.state.isStarting)
        setup.state.repositoriesChanged(list, sessions: setup.sessions)
        XCTAssertEqual(setup.state.target?.repository.newWorktree, .available(defaultBranch: "main", repositoryPath: "local/main"))

        setup.state.cancel()
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.failure(CancellationError()))
        await task?.value
    }

    func testTargetForListItem() throws {
        let repository = repository(["/temporary/main", "/temporary/gone"], prunable: ["/temporary/gone"])
        let main = URL(fileURLWithPath: "/temporary/main", isDirectory: true)
        guard case .existing(let selected, let id) = repository.target(for: .worktree(repositoryID, main), in: repositoryID) else {
            return XCTFail("An available worktree must become a target.")
        }
        XCTAssertEqual(selected.worktree.id, main)
        XCTAssertEqual(selected.repository.identity, repository.identity)
        XCTAssertEqual(id, repositoryID)

        let gone = URL(fileURLWithPath: "/temporary/gone", isDirectory: true)
        XCTAssertNil(repository.target(for: .worktree(repositoryID, gone), in: repositoryID))
        let other = URL(fileURLWithPath: "/temporary/other", isDirectory: true)
        XCTAssertNil(repository.target(for: .worktree(repositoryID, other), in: repositoryID))
        XCTAssertNil(repository.target(for: .worktree(RepositoryID(), main), in: repositoryID))
    }

    func testTargetForNewWorktree() throws {
        let repository = repository(["/temporary/main"])
        let target = try XCTUnwrap(repository.target(for: .newWorktree(repositoryID), in: repositoryID))
        guard case .newWorktree(let owner, let id) = target else {
            return XCTFail("The new worktree item must become a new worktree target.")
        }
        XCTAssertEqual(owner.identity, repository.identity)
        XCTAssertEqual(id, repositoryID)
        XCTAssertEqual(target.repository.identity, repository.identity)
        XCTAssertEqual(target.repositoryID, repositoryID)
        XCTAssertEqual(target.item, .newWorktree(repositoryID))
        XCTAssertNil(repository.target(for: .newWorktree(RepositoryID()), in: repositoryID))
    }

    func testSameWorktreePathInAnotherRepositoryIsAnotherTarget() throws {
        let repository = repository(["/temporary/main"])
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let current = try target("/temporary/main", in: repository)
        state.request(current)

        let other = try target("/temporary/main", in: repository, id: RepositoryID())
        XCTAssertNotEqual(other.item, current.item)
        state.request(other)
        XCTAssertEqual(selectionID(state.target), selectionID(other))
        XCTAssertEqual(state.selectedItem, other.item)
    }

    func testCreatedWorktreeIsReportedWithItsRepository() async throws {
        let setup = setup()
        let task = start(setup)
        _ = await setup.fakes.client.waitForStart()
        await setup.fakes.client.resumeStart(.success("thread"))
        _ = await setup.fakes.client.waitForTurn()
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task?.value
        XCTAssertEqual(setup.fakes.changed.map(\.id), [repositoryID])
        XCTAssertEqual(setup.state.target?.repositoryID, repositoryID)
        await setup.session.close()
    }

    // MARK: - Folders outside Git

    private var notes: URL { URL(fileURLWithPath: "/temporary/notes", isDirectory: true) }

    /// Reads id again from its folder, with repository as the result.
    private func readAgain(_ held: HeldLists, _ list: RepositoryList, _ repository: RepositoryWorktrees) async throws {
        let folder = try XCTUnwrap(list.entry(repositoryID)?.folder)
        let reopened = list.open(folder)
        try await waitFor { held.waiting[folder] != nil }
        held.finish(folder, .success(repository))
        _ = await reopened.value
    }

    func testFolderOutsideGitStartsWithoutABranchOrWorktree() async throws {
        let setup = setup()
        let resolved = URL(fileURLWithPath: "/temporary/resolved-notes", isDirectory: true)
        setup.fakes.validate = HeldStep(returning: resolved)
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(RepositoryWorktrees(folderOutsideGit: notes)))
        let state = setup.state
        state.request(try XCTUnwrap(list.openingTarget(of: repositoryID)))
        XCTAssertNil(state.unavailableReason)
        let task = try XCTUnwrap(start(setup))
        XCTAssertEqual(state.step, .starting(.codex))
        let folder = await setup.fakes.client.waitForStart()
        XCTAssertEqual(folder, resolved)
        XCTAssertEqual(state.step, .starting(.codex))
        await setup.fakes.client.resumeStart(.success("thread"))
        let text = await setup.fakes.client.waitForTurn()
        XCTAssertEqual(text, Self.message)
        await setup.fakes.client.resumeTurn(.success("turn"))
        await task.value

        XCTAssertEqual(setup.fakes.validate.calls.map(\.worktree.directory), [notes])
        XCTAssertTrue(setup.fakes.base.calls.isEmpty)
        XCTAssertTrue(setup.fakes.createBranch.calls.isEmpty)
        XCTAssertTrue(setup.fakes.addWorktree.calls.isEmpty)
        XCTAssertTrue(setup.fakes.changed.isEmpty)
        let id = try XCTUnwrap(state.selectedSession)
        XCTAssertEqual(state.selectedItem, .session(repositoryID, notes, id))
        XCTAssertEqual(state.draft, "")
        await setup.session.close()
    }

    func testFailedValidationOfAFolderOutsideGitClearsTarget() async throws {
        let setup = setup()
        setup.fakes.validate = HeldStep { _ in .failure(CodexFailure("The folder is gone.")) }
        let state = setup.state
        state.request(try XCTUnwrap(RepositoryWorktrees(folderOutsideGit: notes).openingTarget(in: repositoryID)))
        await start(setup)?.value
        assertReturnedToSetup(setup, error: "The folder is gone.")
        XCTAssertNil(state.target)
        XCTAssertEqual(state.unavailableReason, "Choose a folder to start a session.")
    }

    func testNewWorktreeIsClearedWhenTheFolderLeavesGit() async throws {
        for starting in [false, true] {
            let setup = setup()
            setup.fakes.base = .held
            let state = setup.state
            let held = HeldLists()
            let list = try await loadingList(held, [repositoryID])
            try await finish(held, list, repositoryID, .success(setup.repository))
            state.repositoriesChanged(list, sessions: setup.sessions)
            let task = starting ? start(setup) : nil
            try await readAgain(held, list, RepositoryWorktrees(folderOutsideGit: notes))
            state.repositoriesChanged(list, sessions: setup.sessions)
            if starting {
                XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
                XCTAssertEqual(state.step, .naming)
                state.cancel()
                try await waitFor { setup.fakes.base.calls.count == 1 }
                setup.fakes.base.resume(.failure(CancellationError()))
                await task?.value
            } else {
                XCTAssertNil(state.target)
                XCTAssertNil(state.selectedItem)
                XCTAssertFalse(state.canSend)
                XCTAssertEqual(state.draft, Self.message)
            }
        }
    }

    func testSelectedFolderBecomesTheRepositorysWorktree() async throws {
        let setup = setup()
        let state = setup.state
        let held = HeldLists()
        let list = try await loadingList(held, [repositoryID])
        try await finish(held, list, repositoryID, .success(RepositoryWorktrees(folderOutsideGit: notes)))
        state.request(try XCTUnwrap(list.openingTarget(of: repositoryID)))
        try await readAgain(held, list, repository([notes.path]))
        state.repositoriesChanged(list, sessions: setup.sessions)
        XCTAssertEqual(state.selectedItem, .worktree(repositoryID, notes))
        XCTAssertEqual(state.target?.repository.isRepository, true)
        XCTAssertTrue(state.canSend)
    }

    /// A repository list that holds the given IDs, as the sidebar lists them.
    private func makeStore() -> UserDefaults {
        let suite = "WorktreeSessionStartTests-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    /// A repository list that holds the given IDs, as the sidebar lists them.
    private func repositoryList(_ ids: [RepositoryID], store: UserDefaults? = nil,
                                list: @escaping @Sendable (URL) async throws -> RepositoryWorktrees = { _ in throw CancellationError() })
        -> RepositoryList {
        let store = store ?? makeStore()
        let saved = ids.map { SavedRepository(id: $0, path: "/temporary/\($0.rawValue.uuidString)", isExpanded: true) }
        store.set(try? JSONEncoder().encode(saved), forKey: RepositoryList.storageKey)
        return RepositoryList(store: store, list: list)
    }

    /// Repository loads that wait until the test finishes them.
    @MainActor
    private final class HeldLists {
        private(set) var waiting: [URL: CheckedContinuation<RepositoryWorktrees, Error>] = [:]

        var list: @Sendable (URL) async throws -> RepositoryWorktrees {
            { @MainActor [self] folder in try await withCheckedThrowingContinuation { waiting[folder] = $0 } }
        }

        func finish(_ folder: URL, _ result: Result<RepositoryWorktrees, Error>) {
            waiting.removeValue(forKey: folder)?.resume(with: result)
        }
    }

    /// A list of the given repositories whose loads have started and wait for finish.
    private func loadingList(_ held: HeldLists, _ ids: [RepositoryID], store: UserDefaults? = nil) async throws -> RepositoryList {
        let list = repositoryList(ids, store: store, list: held.list)
        list.loadSaved()
        try await waitFor { held.waiting.count == ids.count }
        return list
    }

    /// Finishes the load of id and waits until the list shows its result.
    private func finish(_ held: HeldLists, _ list: RepositoryList, _ id: RepositoryID,
                        _ result: Result<RepositoryWorktrees, Error>) async throws {
        let folder = try XCTUnwrap(list.entry(id)?.folder)
        held.finish(folder, result)
        try await waitFor {
            if case .loading = list.entry(id)?.contents { return false }
            return true
        }
    }

    /// Lists repository under id and selects its New Worktree, as opening it in the window does.
    private func open(_ state: WorktreeSessionStart, _ repository: RepositoryWorktrees, id: RepositoryID? = nil) {
        let id = id ?? repositoryID
        state.repositoriesChanged(repositoryList([id]), sessions: sessionStore())
        state.finishOpening(state.beginOpening(), target: .newWorktree(repository, id))
    }

    private func repository(_ paths: [String], prunable: Set<String> = [],
                            support: NewWorktreeSupport = .available(defaultBranch: "main", repositoryPath: "local/main")) -> RepositoryWorktrees {
        let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let identity = GitRepositoryIdentity(commonDirectory: folders[0].appendingPathComponent(".git", isDirectory: true),
                                             device: 1, inode: 1)
        let entries = zip(paths, folders).map { GitWorktree(directory: $1, isPrunable: prunable.contains($0)) }
        return RepositoryWorktrees(openedFolder: folders[0], identity: .repository(identity), entries: entries,
                                   mainLocation: .confirmed, newWorktree: support)
    }

    private func target(_ path: String, in repository: RepositoryWorktrees, id: RepositoryID? = nil) throws -> WorkTarget {
        let id = id ?? repositoryID
        return try XCTUnwrap(repository.target(for: .worktree(id, URL(fileURLWithPath: path, isDirectory: true)), in: id))
    }

    private func selectionID(_ target: WorkTarget?) -> UUID? {
        guard case .existing(let selection, _) = target else { return nil }
        return selection.id
    }
}
