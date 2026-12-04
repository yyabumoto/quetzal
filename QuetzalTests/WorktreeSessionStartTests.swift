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
    private let launch = SessionLaunch(provider: .codex, settings: ModelSettings(model: nil, effort: nil))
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
        var base = HeldStep<RepositoryWorktrees, NewWorktreeBase>(returning: NewWorktreeBase(
            main: URL(fileURLWithPath: "/temporary/main", isDirectory: true), defaultBranch: "main"))
        var fetch = HeldStep<NewWorktreeBase, String?>(returning: nil)
        var takenNames = HeldStep<NewWorktreeBase, TakenNames>(returning: .none)
        var create: HeldStep<WorkNames, CreatedWorktree>
        var validate = HeldStep<WorktreeSelection, URL> { _ in .failure(CocoaError(.fileNoSuchFile)) }
        let client = ControlledAgentClient()
        var created: [(id: RepositoryID, repository: RepositoryWorktrees)] = []

        init(created worktree: CreatedWorktree) {
            create = HeldStep(returning: worktree)
        }

        var services: WorktreeStartServices {
            WorktreeStartServices(
                base: { [self] in try await self.base.call($0) },
                fetch: { [self] in try await self.fetch.call($0) },
                takenNames: { [self] base, _ in try await self.takenNames.call(base) },
                create: { [self] names, _, _, _ in try await self.create.call(names) },
                validate: { [self] in try await self.validate.call($0) }
            )
        }

        var onWorktreeCreated: (RepositoryID, RepositoryWorktrees) -> Void {
            { [self] in created.append(($0, $1)) }
        }
    }

    private struct Setup {
        let state: WorktreeSessionStart
        let session: ChatSession
        let fakes: Fakes
        let repository: RepositoryWorktrees
    }

    nonisolated private static let proposal = NameProposal(type: "feat", slug: "x", title: "X")

    private func setup(namer: WorkNamer = WorkNamer(model: { _ in nil }, propose: { _ in WorktreeSessionStartTests.proposal }),
                       sessionNamer: WorkNamer = .fallbackOnly,
                       support: NewWorktreeSupport = .available(defaultBranch: "main"),
                       connect: ChatSession.Connect? = nil) -> Setup {
        let repository = repository(["/temporary/main", "/temporary/feature"], support: support)
        let reloaded = self.repository(["/temporary/main", "/temporary/feature", createdFolder.path], support: support)
        let worktree = reloaded.entries[2]
        let fakes = Fakes(created: CreatedWorktree(directory: createdFolder,
                                                   selection: WorktreeSelection(worktree: worktree, repository: reloaded)))
        let client = fakes.client
        let session = ChatSession(namer: sessionNamer, connect: connect ?? { _, _ in client })
        let state = WorktreeSessionStart(namer: namer, services: fakes.services)
        open(state, repository)
        state.draft = Self.message
        return Setup(state: state, session: session, fakes: fakes, repository: repository)
    }

    @discardableResult
    private func start(_ setup: Setup, executable choice: ExecutableChoice? = nil) -> Task<Void, Never>? {
        let found = ExecutableChoice.found(executable)
        return setup.state.start(launch, session: setup.session, executable: { choice ?? found },
                                 onWorktreeCreated: setup.fakes.onWorktreeCreated)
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
        state.request(try target("/temporary/main", in: repository), sessionActive: false)
        state.repositoriesChanged(repositoryList([]), session: ChatSession(namer: .fallbackOnly))
        XCTAssertFalse(state.hasRepository)
        XCTAssertNil(state.target)
        XCTAssertNil(state.selectedItem)
        XCTAssertEqual(state.draft, "Keep me")
    }

    func testUnavailableReasonAndCanSend() throws {
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        state.draft = "Message"
        XCTAssertEqual(state.unavailableReason, "Open a repository in the sidebar to start a session.")
        XCTAssertFalse(state.canSend)

        for support in [NewWorktreeSupport.bare, .mainUnknown, .noOrigin] {
            open(state, repository(["/temporary/main"], support: support), id: RepositoryID())
            XCTAssertEqual(state.unavailableReason, support.unavailableReason)
            XCTAssertNotNil(state.unavailableReason)
            XCTAssertFalse(state.canSend)
        }

        let repository = repository(["/temporary/main"], support: .available(defaultBranch: nil))
        open(state, repository)
        XCTAssertNil(state.unavailableReason)
        XCTAssertTrue(state.canSend)
        state.draft = " \n"
        XCTAssertNil(state.unavailableReason)
        XCTAssertFalse(state.canSend)

        state.draft = "Message"
        state.request(try target("/temporary/main", in: repository), sessionActive: false)
        XCTAssertNil(state.unavailableReason)
        XCTAssertTrue(state.canSend)
    }

    func testStepLabels() {
        XCTAssertEqual(WorktreeSessionStart.Step.naming.label, "Naming the worktree…")
        XCTAssertEqual(WorktreeSessionStart.Step.creating(branch: "feat/x").label, "Creating feat/x…")
        XCTAssertEqual(WorktreeSessionStart.Step.starting(.claudeCode).label, "Starting Claude Code…")
    }

    // MARK: - Starting

    func testNewWorktreeStartsSessionInCreatedWorktree() async throws {
        let setup = setup()
        setup.fakes.base = .held
        setup.fakes.fetch = .held
        let state = setup.state
        let task = try XCTUnwrap(state.start(launch, session: setup.session, executable: { .found(executable) },
                                             onWorktreeCreated: setup.fakes.onWorktreeCreated))
        XCTAssertEqual(state.step, .naming)
        XCTAssertTrue(state.isStarting)
        XCTAssertFalse(state.canSend)
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.success(NewWorktreeBase(main: mainFolder, defaultBranch: "main")))

        try await waitFor { setup.fakes.fetch.calls.count == 1 }
        XCTAssertEqual(state.step, .creating(branch: "feat/x"))
        setup.fakes.fetch.resume(.success(nil))

        let worktree = await setup.fakes.client.waitForStart()
        XCTAssertEqual(worktree, createdFolder)
        XCTAssertEqual(state.step, .starting(.codex))
        XCTAssertTrue(setup.fakes.created.isEmpty)
        XCTAssertTrue(isNewWorktree(state.target))
        XCTAssertEqual(setup.fakes.create.calls.map(\.branch), ["feat/x"])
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
        XCTAssertEqual(setup.fakes.created.map(\.repository.entries.count), [3])
        XCTAssertEqual(state.selectedItem, .worktree(repositoryID, createdFolder))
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
                    onWorktreeCreated: setup.fakes.onWorktreeCreated)
        try await waitFor { setup.fakes.fetch.calls.count == 1 }
        XCTAssertEqual(state.step, .creating(branch: "feat/x"))
        setup.fakes.fetch.resume(.success(nil))
        _ = await setup.fakes.client.waitForStart()
        XCTAssertEqual(setup.fakes.create.calls.map(\.branch), ["feat/x-2"])
        state.cancel()
    }

    func testFailedFetchAddsNoticeToConversation() async throws {
        let setup = setup()
        setup.fakes.fetch = HeldStep(returning: "fatal: unable to access origin")
        let state = setup.state
        let task = state.start(launch, session: setup.session, executable: { .found(executable) },
                               onWorktreeCreated: setup.fakes.onWorktreeCreated)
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
        state.request(try target("/temporary/main", in: setup.repository), sessionActive: false)
        let task = state.start(launch, session: setup.session, executable: { .found(executable) },
                               onWorktreeCreated: setup.fakes.onWorktreeCreated)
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
        XCTAssertTrue(setup.fakes.create.calls.isEmpty)
        XCTAssertTrue(setup.fakes.created.isEmpty)
        XCTAssertNil(setup.session.title)
        XCTAssertEqual(state.selectedItem, .worktree(repositoryID, mainFolder))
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

    private enum Stage: CaseIterable {
        case naming, fetching, creating, launching, sendingFirstRequest
    }

    func testCancelAtEachStepKeepsMessageWithoutError() async throws {
        for stage in Stage.allCases {
            let probe = NamingProbe()
            let setup = setup(namer: stage == .naming ? probe.namer
                                  : WorkNamer(model: { _ in nil }, propose: { _ in Self.proposal }))
            if stage == .fetching { setup.fakes.fetch = .held }
            if stage == .creating { setup.fakes.create = .held }
            let state = setup.state
            let task = try XCTUnwrap(start(setup))
            switch stage {
            case .naming: try await waitFor { probe.messages.count == 1 }
            case .fetching: try await waitFor { setup.fakes.fetch.calls.count == 1 }
            case .creating: try await waitFor { setup.fakes.create.calls.count == 1 }
            case .launching: _ = await setup.fakes.client.waitForStart()
            case .sendingFirstRequest:
                _ = await setup.fakes.client.waitForStart()
                await setup.fakes.client.resumeStart(.success("thread"))
                _ = await setup.fakes.client.waitForTurn()
            }

            state.cancel()
            assertReturnedToSetup(setup, error: nil)
            XCTAssertTrue(isNewWorktree(state.target), "\(stage)")

            switch stage {
            case .naming: probe.resolve(0, title: "Late")
            case .fetching: setup.fakes.fetch.resume(.success(nil))
            case .creating: setup.fakes.create.resume(.success(CreatedWorktree(
                directory: createdFolder,
                selection: WorktreeSelection(worktree: GitWorktree(directory: createdFolder, isPrunable: false),
                                             repository: setup.repository))))
            case .launching: await setup.fakes.client.resumeStart(.success("thread"))
            case .sendingFirstRequest: await setup.fakes.client.resumeTurn(.success("turn"))
            }
            await task.value
            try await Task.sleep(for: .milliseconds(50))
            assertReturnedToSetup(setup, error: nil)
            XCTAssertTrue(isNewWorktree(state.target), "\(stage)")
            XCTAssertTrue(setup.fakes.created.isEmpty, "\(stage)")
            XCTAssertTrue(setup.session.messages.isEmpty, "\(stage)")
            if stage == .launching || stage == .sendingFirstRequest {
                try await waitFor { await setup.fakes.client.isClosed }
            } else {
                let closed = await setup.fakes.client.isClosed
                XCTAssertFalse(closed, "\(stage)")
            }
        }
    }

    // MARK: - Failures

    func testFailureBeforeCreatingKeepsMessageAndShowsReason() async throws {
        let cases: [(Fakes) -> Void] = [
            { $0.base = HeldStep { _ in .failure(NewWorktreeError.noDefaultBranch) } },
            { $0.takenNames = HeldStep(returning: TakenNames(branches: ["feat", "feature"])) },
            { $0.create = HeldStep { _ in .failure(NewWorktreeError.git("fatal: invalid reference: origin/main")) } },
        ]
        let reasons = [
            NewWorktreeError.noDefaultBranch.localizedDescription,
            "Couldn't create the worktree: feat/x and its numbered variants are all taken.",
            "Couldn't create the worktree: fatal: invalid reference: origin/main",
        ]
        for (configure, reason) in zip(cases, reasons) {
            let setup = setup()
            configure(setup.fakes)
            let task = start(setup)
            await task?.value
            assertReturnedToSetup(setup, error: reason)
            XCTAssertTrue(isNewWorktree(setup.state.target))
            XCTAssertTrue(setup.fakes.created.isEmpty)
            let started = await setup.fakes.client.isClosed
            XCTAssertFalse(started)
        }
    }

    func testFailureAfterCreatingShowsCLIReasonAndListsNewWorktree() async throws {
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
            XCTAssertTrue(setup.session.messages.isEmpty)
            XCTAssertNil(setup.session.title)
            XCTAssertEqual(setup.fakes.created.map(\.repository.entries.count), [3])
            guard case .newWorktree(let repository, _) = setup.state.target else { return XCTFail("New Worktree must stay selected.") }
            XCTAssertEqual(repository.entries.count, 3)
            try await waitFor { await setup.fakes.client.isClosed }
        }
    }

    func testFailureWithoutNoticeUsesGenericReason() async throws {
        let first = ControlledAgentClient(), second = ControlledAgentClient()
        var clients = [first, second]
        let setup = setup(connect: { _, _ in clients.removeFirst() })
        setup.fakes.validate = HeldStep(returning: mainFolder)
        setup.state.request(try target("/temporary/main", in: setup.repository), sessionActive: false)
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
        setup.state.request(try target("/temporary/main", in: setup.repository), sessionActive: false)
        let task = start(setup)
        await task?.value
        XCTAssertNil(setup.state.target)
        XCTAssertNil(setup.state.selectedItem)
        XCTAssertEqual(setup.state.error, CocoaError(.fileNoSuchFile).localizedDescription)
        XCTAssertFalse(setup.state.isStarting)
        XCTAssertEqual(setup.state.draft, Self.message)
        XCTAssertEqual(setup.state.unavailableReason, "Select a worktree in the sidebar.")
    }

    func testCanceledValidationResultIsDiscardedByTheNextStart() async throws {
        for outcome in [Result<URL, Error>.success(mainFolder), .failure(CocoaError(.fileNoSuchFile))] {
            let setup = setup()
            let held = HeldStep<WorktreeSelection, URL>.held
            setup.fakes.validate = held
            let other = URL(fileURLWithPath: "/temporary/feature", isDirectory: true)
            setup.state.request(try target("/temporary/main", in: setup.repository), sessionActive: false)
            let first = try XCTUnwrap(start(setup))
            try await waitFor { held.calls.count == 1 }
            setup.state.cancel()

            setup.state.request(try target("/temporary/feature", in: setup.repository), sessionActive: false)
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
        state.request(try target("/temporary/feature", in: setup.repository), sessionActive: false)
        state.request(try target("/temporary/feature", in: setup.repository), sessionActive: true)
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertNil(state.pendingTarget)
        XCTAssertNil(state.start(launch, session: setup.session, executable: { .found(executable) }, onWorktreeCreated: { _, _ in }))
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

        setup.state.request(try target("/temporary/feature", in: setup.repository), sessionActive: false)
        let feature = URL(fileURLWithPath: "/temporary/feature", isDirectory: true)
        XCTAssertEqual(setup.state.target?.item, .worktree(repositoryID, feature))
        XCTAssertEqual(setup.state.selectedItem, setup.state.target?.item)
        XCTAssertNil(setup.state.error)
        XCTAssertTrue(setup.state.canSend)
    }

    func testRequestDuringSessionWaitsForConfirmation() throws {
        let repository = repository(["/temporary/main", "/temporary/feature"])
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let current = try target("/temporary/main", in: repository)
        state.request(current, sessionActive: false)

        let next = try target("/temporary/feature", in: repository)
        state.request(next, sessionActive: true)
        XCTAssertEqual(selectionID(state.pendingTarget), selectionID(next))
        XCTAssertEqual(selectionID(state.target), selectionID(current))
        XCTAssertEqual(state.selectedItem, next.item)
    }

    func testConfirmingSwitchUsesGivenTargetInEitherOrder() throws {
        let repository = repository(["/temporary/main", "/temporary/feature"])
        for buttonFirst in [true, false] {
            let state = WorktreeSessionStart(namer: .fallbackOnly)
            state.request(try target("/temporary/main", in: repository), sessionActive: false)
            let next = try target("/temporary/feature", in: repository)
            state.request(next, sessionActive: true)

            if buttonFirst {
                state.confirmSwitch(to: next)
                state.cancelSwitch()
            } else {
                state.cancelSwitch()
                state.confirmSwitch(to: next)
            }
            XCTAssertEqual(selectionID(state.target), selectionID(next))
            XCTAssertNil(state.pendingTarget)
            XCTAssertEqual(state.selectedItem, next.item)
        }
    }

    func testCancellingSwitchKeepsCurrentTarget() throws {
        let repository = repository(["/temporary/main", "/temporary/feature"])
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let current = try target("/temporary/main", in: repository)
        state.request(current, sessionActive: false)
        state.request(try target("/temporary/feature", in: repository), sessionActive: true)

        state.cancelSwitch()
        XCTAssertEqual(selectionID(state.target), selectionID(current))
        XCTAssertNil(state.pendingTarget)
        XCTAssertEqual(state.selectedItem, current.item)
    }

    func testRequestingSameTargetDuringSessionDoesNotAskToSwitch() throws {
        let repository = repository(["/temporary/main"])
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        let original = try target("/temporary/main", in: repository)
        state.request(original, sessionActive: false)

        state.request(try target("/temporary/main", in: repository), sessionActive: true)
        XCTAssertNil(state.pendingTarget)
        XCTAssertEqual(selectionID(state.target), selectionID(original))
    }

    func testRemovedRepositoryClearsOnlyItsTargetPendingTargetAndError() throws {
        let setup = setup()
        let state = setup.state
        state.request(try target("/temporary/main", in: setup.repository), sessionActive: false)
        start(setup, executable: .notExecutable)
        XCTAssertNotNil(state.error)
        let other = RepositoryID()
        state.request(try target("/temporary/other", in: repository(["/temporary/other"]), id: other), sessionActive: true)
        XCTAssertNotNil(state.pendingTarget)

        XCTAssertNil(state.repositoriesChanged(repositoryList([repositoryID]), session: setup.session))
        XCTAssertNil(state.pendingTarget)
        XCTAssertEqual(state.target?.repositoryID, repositoryID)
        XCTAssertNotNil(state.error)
        XCTAssertTrue(state.hasRepository)

        XCTAssertNil(state.repositoriesChanged(repositoryList([other]), session: setup.session))
        XCTAssertNil(state.target)
        XCTAssertNil(state.selectedItem)
        XCTAssertNil(state.error)
        XCTAssertTrue(state.hasRepository)
        XCTAssertEqual(state.unavailableReason, "Select a worktree in the sidebar.")

        state.repositoriesChanged(repositoryList([]), session: setup.session)
        XCTAssertFalse(state.hasRepository)
        XCTAssertFalse(state.canSend)
    }

    func testFinishOpeningSelectsOrAsksToSwitch() throws {
        let other = RepositoryID()
        let opened = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        for sessionActive in [false, true] {
            let setup = setup()
            let state = setup.state
            let current = try target("/temporary/main", in: setup.repository)
            state.request(current, sessionActive: false)
            state.finishOpening(state.beginOpening(), target: opened, sessionActive: sessionActive)
            if sessionActive {
                XCTAssertEqual(state.target?.item, current.item)
                XCTAssertEqual(state.pendingTarget?.item, .newWorktree(other))
            } else {
                XCTAssertEqual(state.target?.item, .newWorktree(other))
                XCTAssertNil(state.pendingTarget)
            }
        }
    }

    func testChoiceAfterOpeningCancelsItsSelection() throws {
        let setup = setup()
        let state = setup.state
        let other = RepositoryID()
        let opened = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        let token = state.beginOpening()
        let chosen = try target("/temporary/feature", in: setup.repository)
        state.request(chosen, sessionActive: false)
        state.finishOpening(token, target: opened, sessionActive: false)
        XCTAssertEqual(state.target?.item, chosen.item)
    }

    func testLaterOpeningCancelsTheEarlierSelection() throws {
        let setup = setup()
        let state = setup.state
        let first = RepositoryID(), second = RepositoryID()
        let earlier = state.beginOpening()
        let later = state.beginOpening()
        state.finishOpening(earlier, target: .newWorktree(repository(["/temporary/first"]), first), sessionActive: false)
        XCTAssertEqual(state.target?.item, .newWorktree(repositoryID))
        state.finishOpening(later, target: .newWorktree(repository(["/temporary/second"]), second), sessionActive: false)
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
        state.finishOpening(token, target: .newWorktree(repository(["/temporary/other"]), other), sessionActive: false)
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
        XCTAssertNil(state.pendingTarget)

        state.cancel()
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.failure(CancellationError()))
        await task?.value
        state.finishOpening(token, target: .newWorktree(repository(["/temporary/other"]), other), sessionActive: false)
        XCTAssertEqual(state.selectedItem, .newWorktree(repositoryID))
    }

    // MARK: - Removed repositories

    /// Starts a session in the main worktree and waits until the first request is accepted.
    private func startSession(_ setup: Setup) async throws {
        setup.fakes.validate = HeldStep(returning: mainFolder)
        setup.state.request(try target("/temporary/main", in: setup.repository), sessionActive: false)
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
            XCTAssertEqual(state.sessionRepository(setup.session.phase), repositoryID)

            XCTAssertNil(state.repositoriesChanged(repositoryList([RepositoryID()]), session: setup.session))
            XCTAssertNil(state.step, "\(launching)")
            XCTAssertNil(state.error, "\(launching)")
            XCTAssertNil(state.target, "\(launching)")
            XCTAssertEqual(setup.session.phase, .setup, "\(launching)")
            XCTAssertNil(state.sessionRepository(setup.session.phase), "\(launching)")
            if launching {
                try await waitFor { await setup.fakes.client.isClosed }
            } else {
                setup.fakes.base.resume(.failure(CancellationError()))
            }
            await task.value
            XCTAssertNil(state.error, "\(launching)")
        }
    }

    func testRemovingTheSessionRepositoryClosesTheSession() async throws {
        let setup = setup()
        try await startSession(setup)
        XCTAssertEqual(setup.session.phase, .running)
        let other = RepositoryID()

        XCTAssertNil(setup.state.repositoriesChanged(repositoryList([repositoryID]), session: setup.session))
        XCTAssertEqual(setup.session.phase, .running)
        let closing = try XCTUnwrap(setup.state.repositoriesChanged(repositoryList([other]), session: setup.session))
        XCTAssertEqual(setup.session.phase, .setup)
        XCTAssertNil(setup.state.target)
        await closing.value
        let closed = await setup.fakes.client.isClosed
        XCTAssertTrue(closed)
    }

    func testRemovingTheSessionRepositoryAfterSwitchingKeepsTheNewTarget() async throws {
        let setup = setup()
        try await startSession(setup)
        let other = RepositoryID()
        let next = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        setup.state.request(next, sessionActive: true)
        setup.state.confirmSwitch(to: next)

        let closing = setup.state.repositoriesChanged(repositoryList([other]), session: setup.session)
        XCTAssertNotNil(closing)
        await closing?.value
        XCTAssertEqual(setup.state.target?.item, .newWorktree(other))
        XCTAssertEqual(setup.session.phase, .setup)
    }

    func testSessionRepositoryFollowsStartupAndTheStartedSession() async throws {
        XCTAssertNil(WorktreeSessionStart(namer: .fallbackOnly).sessionRepository(.setup))
        let setup = setup()
        let state = setup.state
        XCTAssertNil(state.sessionRepository(setup.session.phase), "Selecting alone doesn't register a session.")

        setup.fakes.base = .held
        let token = state.beginOpening()
        let task = start(setup)
        state.finishOpening(token, target: .newWorktree(repository(["/temporary/other"]), RepositoryID()), sessionActive: false)
        XCTAssertEqual(state.sessionRepository(setup.session.phase), repositoryID)
        state.cancel()
        try await waitFor { setup.fakes.base.calls.count == 1 }
        setup.fakes.base.resume(.failure(CancellationError()))
        await task?.value
        XCTAssertNil(state.sessionRepository(setup.session.phase))

        try await startSession(setup)
        XCTAssertEqual(state.sessionRepository(setup.session.phase), repositoryID)
        let other = RepositoryID()
        let next = WorkTarget.newWorktree(repository(["/temporary/other"]), other)
        state.request(next, sessionActive: true)
        state.confirmSwitch(to: next)
        XCTAssertEqual(state.sessionRepository(setup.session.phase), repositoryID)
        XCTAssertEqual(state.sessionRepository(.disconnected), repositoryID)
        await setup.session.close()
        XCTAssertNil(state.sessionRepository(setup.session.phase))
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
        state.request(current, sessionActive: false)

        let other = try target("/temporary/main", in: repository, id: RepositoryID())
        XCTAssertNotEqual(other.item, current.item)
        state.request(other, sessionActive: true)
        XCTAssertEqual(selectionID(state.pendingTarget), selectionID(other))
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
        XCTAssertEqual(setup.fakes.created.map(\.id), [repositoryID])
        XCTAssertEqual(setup.state.target?.repositoryID, repositoryID)
        await setup.session.close()
    }

    /// A repository list that holds the given IDs, as the sidebar lists them.
    private func repositoryList(_ ids: [RepositoryID]) -> RepositoryList {
        let suite = "WorktreeSessionStartTests-\(UUID().uuidString)"
        suites.append(suite)
        let store = UserDefaults(suiteName: suite)!
        let saved = ids.map { SavedRepository(id: $0, path: "/temporary/\($0.rawValue.uuidString)", isExpanded: true) }
        store.set(try? JSONEncoder().encode(saved), forKey: RepositoryList.storageKey)
        return RepositoryList(store: store, list: { _ in throw CancellationError() })
    }

    /// Lists repository under id and selects its New Worktree, as opening it in the window does.
    private func open(_ state: WorktreeSessionStart, _ repository: RepositoryWorktrees, id: RepositoryID? = nil) {
        let id = id ?? repositoryID
        state.repositoriesChanged(repositoryList([id]), session: ChatSession(namer: .fallbackOnly))
        state.finishOpening(state.beginOpening(), target: .newWorktree(repository, id), sessionActive: false)
    }

    private func repository(_ paths: [String], prunable: Set<String> = [],
                            support: NewWorktreeSupport = .available(defaultBranch: "main")) -> RepositoryWorktrees {
        let folders = paths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let identity = GitRepositoryIdentity(commonDirectory: folders[0].appendingPathComponent(".git"), device: 1, inode: 1)
        let entries = zip(paths, folders).map { GitWorktree(directory: $1, isPrunable: prunable.contains($0)) }
        return RepositoryWorktrees(openedFolder: folders[0], identity: identity, entries: entries, mainLocation: .confirmed,
                                   newWorktree: support)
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
