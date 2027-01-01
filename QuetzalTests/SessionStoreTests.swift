import XCTest
@testable import Quetzal

@MainActor
final class SessionStoreTests: XCTestCase {
    private let settings = ModelSettings(model: nil, effort: nil)
    private let executable = URL(fileURLWithPath: "/usr/bin/false")
    private var folder: URL!
    private var clients: [ControlledAgentClient] = []

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("b"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var index: SessionIndex { SessionIndex(url: folder.appendingPathComponent("Index/Sessions.json")) }
    private var worktreeA: URL { folder.appendingPathComponent("a", isDirectory: true) }
    private var worktreeB: URL { folder.appendingPathComponent("b", isDirectory: true) }
    private var repositoryIdentity: OpenedFolderIdentity {
        .repository(GitRepositoryIdentity(commonDirectory: folder.appendingPathComponent(".git", isDirectory: true),
                                          device: 1, inode: 1))
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for store state.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func store(index: SessionIndex? = nil) -> SessionStore {
        SessionStore(index: index) { [settings] in ChatSession(restoring: $0, settings: settings, namer: .fallbackOnly) }
    }

    /// A session started on a ControlledAgentClient in worktree with its first request accepted. thread names it in the CLI.
    private func running(in worktree: URL, thread: String = "thread", title: String? = "Name",
                         namer: WorkNamer = .fallbackOnly) async throws -> ChatSession {
        let client = ControlledAgentClient()
        clients.append(client)
        let session = ChatSession(namer: namer) { _, _ in client }
        let starting = Task { await session.start(worktree: worktree, settings: self.settings, executable: self.executable, title: title) }
        _ = await client.waitForStart()
        await client.resumeStart(.success(thread))
        await starting.value
        let sending = Task { await session.send("first") }
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        return session
    }

    private func worktree(_ url: URL, prunable: Bool = false) -> GitWorktree {
        GitWorktree(directory: url, isPrunable: prunable)
    }

    /// What the sidebar lists for the given worktrees of a repository, or for a folder outside Git.
    private func repository(_ worktrees: [GitWorktree], identity: OpenedFolderIdentity? = nil) -> RepositoryWorktrees {
        RepositoryWorktrees(openedFolder: folder, identity: identity ?? repositoryIdentity, entries: worktrees,
                            mainLocation: .confirmed, newWorktree: .noOrigin)
    }

    func testReusedWorktreePathDoesNotListOtherRepositorySessions() async throws {
        try await checkWorktreePathReuse(clone: false)
    }

    func testReusedWorktreePathDoesNotListOtherCloneSessions() async throws {
        try await checkWorktreePathReuse(clone: true)
    }

    func testLegacyRecordStaysUnassignedWhenANewSessionIsSaved() async throws {
        let directory = index.url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyID = SessionID()
        let path = worktreeA.resolvingSymlinksInPath().path
        let legacy = SessionRecord(id: legacyID, provider: .claudeCode, cliSessionID: "old", worktree: path, name: "Old")
        let contents = """
        {"version":1,"sessions":[
          {"id":"\(legacyID.rawValue)","provider":"claude-code","cliSessionID":"old","worktree":"\(path)","name":"Old"}
        ]}
        """
        try Data(contents.utf8).write(to: index.url)
        let store = store(index: index)
        let target = worktree(worktreeA)
        XCTAssertEqual(store.records, [legacy])
        XCTAssertTrue(store.records(in: target, repositoryIdentity: repositoryIdentity).isEmpty)

        let session = try await running(in: worktreeA)
        let currentID = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        let reopened = self.store(index: index)
        XCTAssertEqual(reopened.records.map(\.id), [currentID, legacyID])
        XCTAssertEqual(reopened.record(legacyID), legacy)
        XCTAssertEqual(reopened.records(in: target, repositoryIdentity: repositoryIdentity).map(\.id), [currentID])
        await store.closeAll()
    }

    private func checkWorktreePathReuse(clone: Bool) async throws {
        let original = folder.appendingPathComponent("original", isDirectory: true)
        let replacement = folder.appendingPathComponent("replacement", isDirectory: true)
        let shared = folder.appendingPathComponent("shared", isDirectory: true).resolvingSymlinksInPath()
        if clone {
            let origin = folder.appendingPathComponent("origin", isDirectory: true)
            try await initializeRepository(at: origin)
            try await git(["clone", "--template=", origin.path, original.path], in: origin)
            try await git(["clone", "--template=", origin.path, replacement.path], in: origin)
        } else {
            try await initializeRepository(at: original)
            try await initializeRepository(at: replacement)
        }
        try await git(["worktree", "add", "--detach", shared.path], in: original)
        let catalog = GitWorktreeCatalog()
        let originalList = try await catalog.list(in: original)
        let originalWorktree = try XCTUnwrap(originalList.entries.first { $0.resolvedDirectory.path == shared.path })
        let session = try await running(in: originalWorktree.resolvedDirectory)
        let store = store(index: index)
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: originalList.identity))
        await store.closeAll()
        let reopened = self.store(index: index)
        let reopenedCatalog = try await catalog.list(in: original)
        let reopenedWorktree = try XCTUnwrap(reopenedCatalog.entries.first { $0.resolvedDirectory.path == shared.path })
        XCTAssertEqual(reopened.records(in: reopenedWorktree, repositoryIdentity: reopenedCatalog.identity).map(\.id), [id])
        try await git(["worktree", "remove", shared.path], in: original)
        try await git(["worktree", "add", "--detach", shared.path], in: replacement)
        let replacementList = try await catalog.list(in: replacement)
        let replacementWorktree = try XCTUnwrap(replacementList.entries.first { $0.resolvedDirectory.path == shared.path })
        XCTAssertNotEqual(originalList.identity, replacementList.identity)
        XCTAssertEqual(originalWorktree.resolvedDirectory, replacementWorktree.resolvedDirectory)
        XCTAssertEqual(reopened.records(in: replacementWorktree, repositoryIdentity: replacementList.identity).map(\.id), [])
    }

    private func initializeRepository(at directory: URL) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try await git(["init", "--template="], in: directory)
        try await git(["-c", "user.name=Test", "-c", "user.email=test@example.com", "-c", "commit.gpgsign=false",
                       "commit", "--allow-empty", "-m", "Initial commit"], in: directory)
    }

    private func git(_ arguments: [String], in directory: URL) async throws {
        let result = try await GitCommand.run(arguments, in: directory)
        guard result.status == 0 else { throw CodexFailure(result.errorLine ?? "Git command failed.") }
    }

    func testAdoptAddsAtTheTopOfTheRepositoryAndSaves() async throws {
        let probe = NamingProbe()
        let store = store(index: index)
        let repository = RepositoryID()
        let sessions = [try await running(in: worktreeA, thread: "1"), try await running(in: worktreeB, thread: "2"),
                        try await running(in: worktreeA, thread: "3", title: nil, namer: probe.namer)]
        try await waitFor { probe.messages.count == 1 }
        defer { probe.resolve(0, title: "Decided") }
        let first = try XCTUnwrap(store.adopt(sessions[0], in: repository, repositoryIdentity: repositoryIdentity))
        let other = try XCTUnwrap(store.adopt(sessions[1], in: repository, repositoryIdentity: repositoryIdentity))
        let second = try XCTUnwrap(store.adopt(sessions[2], in: repository, repositoryIdentity: repositoryIdentity))
        XCTAssertEqual(store.records(in: worktree(worktreeA), repositoryIdentity: repositoryIdentity).map(\.id), [second, first])
        XCTAssertEqual(store.records(in: worktree(worktreeB), repositoryIdentity: repositoryIdentity).map(\.id), [other])
        let listed = store.listed(in: self.repository([worktree(worktreeA), worktree(worktreeB)]))
        XCTAssertEqual(listed.map(\.id), [second, other, first])
        XCTAssertEqual(listed.map(\.worktree.directory), [worktreeA, worktreeB, worktreeA])
        XCTAssertEqual(store.record(first)?.cliSessionID, "1")
        XCTAssertEqual(store.record(first)?.name, "Name")
        XCTAssertNil(store.record(second)?.name)
        XCTAssertEqual(store.record(first)?.worktree, worktreeA.resolvingSymlinksInPath().standardizedFileURL.path)
        XCTAssertEqual(index.load(), .loaded(store.records))
        XCTAssertTrue(store.hasLiveSession(in: repository))
        for session in [first, other, second] { await store.session(session)?.close() }
    }

    func testAdoptNeedsACLISessionAndWorktree() {
        let store = store(index: index)
        XCTAssertNil(store.adopt(ChatSession(namer: .fallbackOnly), in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(index.load(), .loaded([]))
    }

    func testDecidedNameIsSaved() async throws {
        let probe = NamingProbe()
        let store = store(index: index)
        let session = try await running(in: worktreeA, title: nil, namer: probe.namer)
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        try await waitFor { probe.messages.count == 1 }
        probe.resolve(0, title: "Decided")
        try await waitFor { store.record(id)?.name == "Decided" }
        guard case .loaded(let saved) = index.load() else { return XCTFail() }
        XCTAssertEqual(saved.first?.name, "Decided")
        await session.close()
    }

    func testMoveChangesOnlyThePositionInTheRepository() async throws {
        let store = store(index: index)
        let foreign = OpenedFolderIdentity.repository(GitRepositoryIdentity(
            commonDirectory: folder.appendingPathComponent("other.git", isDirectory: true), device: 1, inode: 2))
        var ids: [SessionID] = []
        for (number, url, identity) in [(1, worktreeB, foreign), (2, worktreeA, repositoryIdentity),
                                        (3, worktreeB, repositoryIdentity), (4, worktreeA, repositoryIdentity)] {
            let session = try await running(in: url, thread: "\(number)")
            ids.append(try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: identity)))
        }
        let (other, a1, b, a2) = (ids[0], ids[1], ids[2], ids[3])
        let repository = repository([worktree(worktreeA), worktree(worktreeB)])
        func listed() -> [SessionID] { store.listed(in: repository).map(\.id) }
        XCTAssertEqual(listed(), [a2, b, a1])

        store.move(a1, before: b, in: repository)
        XCTAssertEqual(listed(), [a2, a1, b])
        XCTAssertEqual(store.record(a1)?.worktree, worktreeA.resolvingSymlinksInPath().standardizedFileURL.path)
        store.move(b, before: a2, in: repository)
        XCTAssertEqual(listed(), [b, a2, a1])
        store.move(b, before: nil, in: repository)
        XCTAssertEqual(listed(), [a2, a1, b])
        store.move(b, before: nil, in: repository)
        XCTAssertEqual(listed(), [a2, a1, b], "The last session stays last.")

        let records = store.records
        store.move(a1, before: other, in: repository)
        store.move(other, before: a1, in: repository)
        store.move(other, before: nil, in: repository)
        XCTAssertEqual(store.records, records, "Sessions of another repository can't be moved or be a destination.")
        XCTAssertEqual(store.listed(in: self.repository([worktree(worktreeB)], identity: foreign)).map(\.id), [other])
        XCTAssertEqual(index.load(), .loaded(store.records))
        let reopened = self.store(index: index)
        XCTAssertEqual(reopened.listed(in: repository).map(\.id), [a2, a1, b])
        for id in ids { await store.session(id)?.close() }
    }

    func testListedSkipsUnavailableAndMissingWorktrees() async throws {
        let store = store()
        for (thread, url) in [("1", worktreeA), ("2", worktreeB)] {
            store.adopt(try await running(in: url, thread: thread), in: RepositoryID(), repositoryIdentity: repositoryIdentity)
        }
        let onlyB = store.listed(in: repository([worktree(worktreeA, prunable: true), worktree(worktreeB)]))
        XCTAssertEqual(onlyB.map(\.record.cliSessionID), ["2"])
        XCTAssertEqual(store.listed(in: repository([worktree(worktreeA)])).map(\.record.cliSessionID), ["1"])
        await store.closeAll()
    }

    func testRecordsMatchResolvedPathsAndSkipUnavailableWorktrees() async throws {
        let link = folder.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: worktreeA)
        let store = store()
        let session = try await running(in: worktreeA)
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        XCTAssertEqual(store.records(in: worktree(link), repositoryIdentity: repositoryIdentity).map(\.id), [id])
        XCTAssertTrue(store.records(in: worktree(worktreeA, prunable: true), repositoryIdentity: repositoryIdentity).isEmpty)
        XCTAssertTrue(store.records(in: worktree(worktreeB), repositoryIdentity: repositoryIdentity).isEmpty)
        await store.session(id)?.close()
    }

    func testRestoredRecordsGetClosedSessionsWithoutConnecting() throws {
        let record = SessionRecord(id: SessionID(), provider: .claudeCode, cliSessionID: "saved", worktree: worktreeA.path, name: nil)
        try index.save([record])
        var made: [SessionRecord] = []
        let store = SessionStore(index: index) { record in
            made.append(record)
            return ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                               connect: { _, _ in XCTFail("Restoring never connects."); return ControlledAgentClient() })
        }
        XCTAssertEqual(store.records, [record])
        XCTAssertNil(store.loadProblem)
        XCTAssertEqual(store.rowState(record.id), .none)
        XCTAssertFalse(store.canClose(record.id))
        let session = try XCTUnwrap(store.session(record.id))
        XCTAssertTrue(store.session(record.id) === session)
        XCTAssertEqual(made, [record])
        XCTAssertEqual(session.phase, .closed)
        XCTAssertEqual(session.history, .notLoaded)
        XCTAssertEqual(session.provider, .claudeCode)
        XCTAssertFalse(store.isUsing(worktreeA))
        XCTAssertNil(store.session(SessionID()))
    }

    func testUnreadableIndexStartsEmpty() throws {
        try FileManager.default.createDirectory(at: index.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: index.url)
        let store = store(index: index)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertNotNil(store.loadProblem)
    }

    func testCloseStopsTheCLIAndKeepsTheRecord() async throws {
        let store = store(index: index)
        let repository = RepositoryID()
        let session = try await running(in: worktreeA)
        let id = try XCTUnwrap(store.adopt(session, in: repository, repositoryIdentity: repositoryIdentity))
        XCTAssertEqual(store.rowState(id), .running)
        XCTAssertTrue(store.needsConfirmationToClose(id))
        XCTAssertTrue(store.canClose(id))
        await store.close(id)
        let closed = await clients[0].isClosed
        XCTAssertTrue(closed)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertNotNil(store.record(id))
        XCTAssertEqual(index.load(), .loaded(store.records))
        XCTAssertEqual(store.rowState(id), .none)
        XCTAssertFalse(store.needsConfirmationToClose(id))
        XCTAssertFalse(store.canClose(id))
        XCTAssertFalse(store.hasLiveSession(in: repository))
        XCTAssertFalse(store.isUsing(worktreeA))
    }

    func testRowStatesAndConfirmation() async throws {
        let store = store()
        let session = try await running(in: worktreeA)
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        let client = clients[0]
        XCTAssertEqual(store.rowState(id), .running)
        let key = ItemKey(thread: "thread", turn: "turn", item: "c")
        client.emit(.approval(ApprovalRequest(id: .string("a"), kind: .command, key: key, params: .object(["command": .string("ls")]))))
        try await waitFor { store.rowState(id) == .waitingForApproval }
        XCTAssertTrue(store.needsConfirmationToClose(id))
        XCTAssertEqual(store.busyCount, 1)
        client.emit(.completed(thread: "thread", turn: "turn", status: "completed", error: nil))
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(store.rowState(id), .none)
        XCTAssertFalse(store.needsConfirmationToClose(id))
        XCTAssertEqual(store.busyCount, 0)
        let sending = Task { await session.send("second") }
        try await waitFor { session.phase == .sending }
        XCTAssertEqual(store.rowState(id), .running)
        client.finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        // Closing the client fails the startTurn call that is still waiting.
        await client.close()
        _ = await sending.value
        XCTAssertEqual(store.rowState(id), .disconnected)
        XCTAssertFalse(store.needsConfirmationToClose(id))
        XCTAssertTrue(store.canClose(id))
        XCTAssertEqual(store.busyCount, 0)
        await session.close()
    }

    func testCloseAllStopsEveryCLI() async throws {
        let store = store()
        let repository = RepositoryID()
        let first = try await running(in: worktreeA, thread: "1")
        let second = try await running(in: worktreeB, thread: "2")
        store.adopt(first, in: repository, repositoryIdentity: repositoryIdentity)
        store.adopt(second, in: repository, repositoryIdentity: repositoryIdentity)
        XCTAssertEqual(store.busyCount, 2)
        await store.closeAll()
        for client in clients {
            let closed = await client.isClosed
            XCTAssertTrue(closed)
        }
        XCTAssertEqual([first.phase, second.phase], [.closed, .closed])
        XCTAssertEqual(store.busyCount, 0)
    }

    func testClosingARepositoryClosesOnlyItsSessionsIncludingHiddenOnes() async throws {
        let store = store()
        let removed = RepositoryID(), kept = RepositoryID()
        let shown = try await running(in: worktreeA, thread: "1")
        // A session whose worktree left the list isn't shown, but its CLI still counts.
        let hidden = try await running(in: folder.appendingPathComponent("gone", isDirectory: true), thread: "2")
        let other = try await running(in: worktreeB, thread: "3")
        store.adopt(shown, in: removed, repositoryIdentity: repositoryIdentity)
        store.adopt(hidden, in: removed, repositoryIdentity: repositoryIdentity)
        store.adopt(other, in: kept, repositoryIdentity: repositoryIdentity)
        XCTAssertTrue(store.hasLiveSession(in: removed))
        XCTAssertTrue(store.isUsing(worktreeA))
        store.closeSessions(in: removed)
        XCTAssertEqual([shown.phase, hidden.phase], [.closed, .closed])
        XCTAssertEqual(other.phase, .running)
        XCTAssertFalse(store.hasLiveSession(in: removed))
        XCTAssertTrue(store.hasLiveSession(in: kept))
        XCTAssertFalse(store.isUsing(worktreeA))
        XCTAssertTrue(store.isUsing(worktreeB))
        XCTAssertEqual(store.records.count, 3)
        await other.close()
    }

    func testResumingRecordsTheRepositoryOfTheSelectedRow() async throws {
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "saved", worktree: worktreeA.path, name: "Saved")
        try index.save([record])
        let client = ControlledAgentClient()
        let store = SessionStore(index: index) { record in
            ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                        connect: { _, _ in client })
        }
        let first = RepositoryID(), second = RepositoryID()
        let session = try XCTUnwrap(store.session(record.id))
        XCTAssertFalse(store.hasLiveSession(in: first))
        store.beginResume(record.id, in: first)
        store.beginResume(record.id, in: second)
        let sending = Task { await session.send("hello", executable: { _ in .found(self.executable) }) }
        _ = await client.waitForStart()
        await client.resumeStart(.success("saved"))
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        XCTAssertFalse(store.hasLiveSession(in: first))
        XCTAssertTrue(store.hasLiveSession(in: second))
        store.closeSessions(in: second)
        XCTAssertEqual(session.phase, .closed)
    }

    /// A store with one closed session in worktreeA, whose history suggests a command that runs on connection.
    private func closedSessionRunningACommand(on connection: FakeTerminalConnection, from repository: RepositoryID) async throws
        -> (store: SessionStore, id: SessionID, session: ChatSession) {
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "saved", worktree: worktreeA.path, name: "Saved")
        try index.save([record])
        let store = SessionStore(index: index) { record in
            ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                        connect: { _, _ in XCTFail("The command must not resume the session."); return ControlledAgentClient() },
                        readHistory: { _, _, _ in [.agent("```sh\nls\n```")] }, makeCommand: { _ in connection })
        }
        let session = try XCTUnwrap(store.session(record.id))
        session.loadHistoryIfNeeded()
        try await waitFor { session.history == .live }
        guard case .command(let block)? = session.messages.first?.content?.segments.first else {
            throw CodexFailure("The history must have a command.")
        }
        store.beginResume(record.id, in: repository)
        session.run(block)
        return (store, record.id, session)
    }

    func testARunningCommandMakesAClosedSessionBusy() async throws {
        let repository = RepositoryID(), connection = FakeTerminalConnection()
        let (store, id, session) = try await closedSessionRunningACommand(on: connection, from: repository)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertEqual(store.rowState(id), .running)
        XCTAssertTrue(store.canClose(id))
        XCTAssertTrue(store.needsConfirmationToClose(id))
        XCTAssertEqual(store.busyCount, 1)
        XCTAssertTrue(store.isUsing(worktreeA))
        XCTAssertTrue(store.hasLiveSession(in: repository))
        XCTAssertTrue(store.hasRunningCommand(in: repository))
        XCTAssertFalse(store.hasRunningCommand(in: RepositoryID()))
        await store.close(id)
        XCTAssertTrue(connection.isClosed)
        XCTAssertEqual(store.rowState(id), .none)
        XCTAssertFalse(store.canClose(id))
        XCTAssertEqual(store.busyCount, 0)
        XCTAssertFalse(store.isUsing(worktreeA))
        XCTAssertFalse(store.hasLiveSession(in: repository))
        XCTAssertFalse(store.hasRunningCommand(in: repository))
    }

    func testClosingARepositoryStopsTheCommandsOfItsSessions() async throws {
        let repository = RepositoryID(), connection = FakeTerminalConnection()
        let (store, _, session) = try await closedSessionRunningACommand(on: connection, from: repository)
        store.closeSessions(in: RepositoryID())
        XCTAssertTrue(session.hasRunningCommand)
        store.closeSessions(in: repository)
        try await waitFor { connection.isClosed && !session.hasRunningCommand }
    }

    func testCloseAllWaitsForCommands() async throws {
        let connection = FakeTerminalConnection()
        connection.holdsClose = true
        let (store, _, session) = try await closedSessionRunningACommand(on: connection, from: RepositoryID())
        var returned = false
        let closing = Task {
            await store.closeAll()
            returned = true
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(returned)
        connection.release()
        await closing.value
        XCTAssertTrue(connection.isClosed)
        XCTAssertFalse(session.hasRunningCommand)
    }

    // MARK: - Events

    func testEventsDuringStartupFollowSessionStarted() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        let sending = try await approvals.send()
        try await approvals.emit(ApprovalSession.request())
        let snapshot = try XCTUnwrap(session.approvalSnapshots.first)
        try await approvals.complete("turn", "failed", error: "Overloaded")
        await approvals.client.resumeTurn(.success("turn"))
        _ = await sending.value

        let store = store(index: index)
        var events: [SessionEvent] = [], received: [SessionRecord] = []
        store.onEvent = { event, record, conversation in
            events.append(event)
            received.append(record)
            XCTAssertTrue(conversation.session === session)
            XCTAssertEqual(self.index.load(), .loaded([record]), "The session is already saved.")
        }
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        let expected: [SessionEvent] = [.started, .approvalWaiting(snapshot, isUpdate: false),
                                        .responseFinished(.failed, error: "Overloaded")]
        XCTAssertEqual(events, expected)
        XCTAssertEqual(received.map(\.id), [id, id, id])
        try await approvals.disconnect()
        XCTAssertEqual(events, expected + [.closed(.disconnected)])
        await store.closeAll()
    }

    func testEventsOfAFailedStartupDontReachTheNextSession() async throws {
        let queue = ClientQueue()
        let session = ChatSession(namer: .fallbackOnly, connect: queue.connect)
        /// Starts the session until the CLI has the first message.
        func start() async throws -> Task<Bool, Never> {
            let count = queue.clients.count + 1
            let starting = Task { await session.start(worktree: worktreeA, settings: settings, executable: executable) }
            try await waitFor { queue.clients.count == count }
            let client = queue.clients[count - 1]
            _ = await client.waitForStart()
            await client.resumeStart(.success("thread"))
            await starting.value
            let sending = Task { await session.send("first") }
            _ = await client.waitForTurn()
            return sending
        }
        let store = store()
        var events: [SessionEvent] = []
        store.onEvent = { event, _, _ in events.append(event) }

        let failing = try await start()
        queue.last?.emit(.completed(thread: "thread", turn: "turn", status: "failed", error: "Overloaded"))
        try await waitFor { session.phase == .ready }
        await session.close()
        _ = await failing.value

        let sending = try await start()
        queue.last?.emit(.completed(thread: "thread", turn: "turn", status: "completed", error: nil))
        try await waitFor { session.phase == .ready }
        await queue.last?.resumeTurn(.success("turn"))
        _ = await sending.value
        XCTAssertEqual(events, [])
        store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity)
        XCTAssertEqual(events, [.started, .responseFinished(.completed, error: nil)])
        await store.closeAll()
    }

    func testADisconnectDuringStartupFollowsSessionStarted() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        let sending = try await approvals.send()
        XCTAssertEqual(session.phase, .sending)
        try await approvals.disconnect()
        await approvals.client.resumeTurn(.success("turn"))
        let accepted = await sending.value
        XCTAssertTrue(accepted)

        let store = store()
        var events: [SessionEvent] = []
        store.onEvent = { event, _, _ in events.append(event) }
        store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity)
        XCTAssertEqual(events, [.started, .closed(.disconnected)])
        await store.closeAll()
        XCTAssertEqual(events, [.started, .closed(.disconnected)])
    }

    func testResumingARestoredSessionDoesntStartItAgain() async throws {
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread", worktree: worktreeA.path, name: "Saved")
        try index.save([record])
        let client = ControlledAgentClient()
        let store = SessionStore(index: index) { [settings] in
            ChatSession(restoring: $0, settings: settings, namer: .fallbackOnly, connect: { _, _ in client })
        }
        var events: [SessionEvent] = [], received: [SessionRecord] = []
        store.onEvent = { event, record, _ in
            events.append(event)
            received.append(record)
        }
        let session = try XCTUnwrap(store.session(record.id))
        let sending = Task { await session.send("again", executable: { _ in .found(self.executable) }) }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        client.emit(.completed(thread: "thread", turn: "turn", status: "completed", error: nil))
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(events, [.responseFinished(.completed, error: nil)])
        XCTAssertEqual(received, [record])
        await store.closeAll()
    }

    func testClosingReportsTheConversationBeforeItEnds() async throws {
        let store = store()
        let repository = RepositoryID()
        var events: [SessionEvent] = [], conversations: [CommandConversation] = []
        store.onEvent = { event, _, conversation in
            events.append(event)
            conversations.append(conversation)
            XCTAssertTrue(conversation.isLive)
        }
        for close in [{ store.closeSessions(in: repository) }, { await store.closeAll() }] as [@MainActor () async -> Void] {
            let session = try await running(in: worktreeA)
            store.adopt(session, in: repository, repositoryIdentity: repositoryIdentity)
            (events, conversations) = ([], [])
            await close()
            XCTAssertEqual(events, [.responseFinished(.interrupted, error: nil), .closed(.closed)])
            XCTAssertEqual(conversations.map(\.isLive), [false, false])
        }
    }

    // MARK: - Outside Git

    private func folderIdentity(_ url: URL) -> OpenedFolderIdentity {
        .folder(url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    /// Adds two sessions outside Git in worktreeA, names the second, and moves the first before it.
    private func changeSessionsOutsideGit(in store: SessionStore) async throws -> [SessionID] {
        let probe = NamingProbe()
        let identity = folderIdentity(worktreeA), repository = RepositoryID()
        let first = try await running(in: worktreeA, thread: "outside-1")
        let second = try await running(in: worktreeA, thread: "outside-2", title: nil, namer: probe.namer)
        let ids = [try XCTUnwrap(store.adopt(first, in: repository, repositoryIdentity: identity)),
                   try XCTUnwrap(store.adopt(second, in: repository, repositoryIdentity: identity))]
        try await waitFor { probe.messages.count == 1 }
        probe.resolve(0, title: "Decided")
        try await waitFor { store.record(ids[1])?.name == "Decided" }
        let list = self.repository([worktree(worktreeA)], identity: identity)
        XCTAssertEqual(store.listed(in: list).map(\.id), [ids[1], ids[0]])
        store.move(ids[0], before: ids[1], in: list)
        XCTAssertEqual(store.listed(in: list).map(\.id), ids)
        return ids
    }

    /// Writes an index with sessions 1 and 3 of repositoryIdentity and session 2 saved without an identity, all in
    /// worktreeA, formatted unlike SessionIndex does. Returns their IDs.
    private func writeIndex() throws -> [SessionID] {
        let ids = [SessionID(), SessionID(), SessionID()]
        let path = worktreeA.resolvingSymlinksInPath().standardizedFileURL.path
        let common = folder.appendingPathComponent(".git", isDirectory: true).path
        let identity = #","repositoryIdentity":{"commonDirectory":"\#(common)","device":"1","inode":"1"}"#
        let entries = ids.enumerated().map { number, id in
            #"{"id":"\#(id.rawValue)","provider":"codex","cliSessionID":"\#(number + 1)","worktree":"\#(path)","#
                + #""name":"Saved"\#(number == 1 ? "" : identity)}"#
        }
        try FileManager.default.createDirectory(at: index.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"version":1,"sessions":[\#(entries.joined(separator: ","))]}"#.utf8).write(to: index.url)
        return ids
    }

    func testSessionsOutsideGitAreListedMovedAndClosed() async throws {
        let store = store(index: index)
        let identity = folderIdentity(worktreeA), repository = RepositoryID()
        var ids: [SessionID] = []
        for thread in ["1", "2", "3"] {
            let session = try await running(in: worktreeA, thread: thread)
            ids.insert(try XCTUnwrap(store.adopt(session, in: repository, repositoryIdentity: identity)), at: 0)
        }
        let other = try await running(in: worktreeB, thread: "4")
        let otherID = try XCTUnwrap(store.adopt(other, in: RepositoryID(), repositoryIdentity: folderIdentity(worktreeB)))
        let row = worktree(worktreeA)
        let list = self.repository([row], identity: identity)
        XCTAssertEqual(store.records(in: row, repositoryIdentity: identity).map(\.id), ids)
        XCTAssertEqual(store.records(in: worktree(worktreeB), repositoryIdentity: folderIdentity(worktreeB)).map(\.id), [otherID])
        XCTAssertNil(store.record(ids[0])?.repositoryIdentity)

        store.move(ids[2], before: ids[0], in: list)
        XCTAssertEqual(store.records(in: row, repositoryIdentity: identity).map(\.id), [ids[2], ids[0], ids[1]])
        store.move(ids[2], before: nil, in: list)
        XCTAssertEqual(store.records(in: row, repositoryIdentity: identity).map(\.id), ids)
        store.move(ids[0], before: otherID, in: list)
        XCTAssertEqual(store.records(in: row, repositoryIdentity: identity).map(\.id), ids)

        XCTAssertTrue(store.isUsing(worktreeA))
        XCTAssertTrue(store.hasLiveSession(in: repository))
        await store.close(ids[0])
        XCTAssertEqual(store.session(ids[0])?.phase, .closed)
        XCTAssertEqual(store.records(in: row, repositoryIdentity: identity).map(\.id), ids, "Closing keeps the row.")
        XCTAssertTrue(store.hasLiveSession(in: repository))
        store.closeSessions(in: repository)
        XCTAssertFalse(store.isUsing(worktreeA))
        XCTAssertFalse(store.hasLiveSession(in: repository))
        XCTAssertEqual(store.records(in: row, repositoryIdentity: identity).map(\.id), ids)
        await store.closeAll()
    }

    func testSessionsOutsideGitDontCreateTheIndex() async throws {
        let store = store(index: index)
        _ = try await changeSessionsOutsideGit(in: store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.url.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.url.deletingLastPathComponent().path))
        await store.closeAll()
    }

    func testSessionsOutsideGitLeaveTheIndexUnchanged() async throws {
        let saved = try writeIndex()
        let contents = try Data(contentsOf: index.url)
        let store = store(index: index)
        let before = store.records
        XCTAssertEqual(before.map(\.id), saved)
        _ = try await changeSessionsOutsideGit(in: store)
        XCTAssertEqual(try Data(contentsOf: index.url), contents)

        let session = try await running(in: worktreeA, thread: "git")
        let added = try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity))
        guard case .loaded(let records) = index.load() else { return XCTFail("The index must be readable.") }
        XCTAssertEqual(records.map(\.id), [added] + saved)
        XCTAssertEqual(Array(records.suffix(3)), before)
        await store.closeAll()
    }

    func testSessionsOutsideGitLeaveAnUnreadableIndexInPlace() async throws {
        try FileManager.default.createDirectory(at: index.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let contents = Data("{".utf8)
        try contents.write(to: index.url)
        let store = store(index: index)
        _ = try await changeSessionsOutsideGit(in: store)
        XCTAssertEqual(try Data(contentsOf: index.url), contents)
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.unreadableURL.path))
        await store.closeAll()
    }

    func testFolderOutsideGitDoesNotListSavedSessionsOfTheSamePath() throws {
        let saved = try writeIndex()
        let store = store(index: index)
        let row = worktree(worktreeA)
        XCTAssertTrue(store.records(in: row, repositoryIdentity: folderIdentity(worktreeA)).isEmpty)
        XCTAssertEqual(store.records(in: row, repositoryIdentity: repositoryIdentity).map(\.id), [saved[0], saved[2]])
    }

    func testSessionsOutsideGitStayListedWhenTheFolderBecomesARepository() async throws {
        let store = store(index: index)
        let repository = repository([worktree(worktreeA)])
        func listed() -> [SessionID] { store.listed(in: repository).map(\.id) }
        func saved() throws -> [SessionID] {
            guard case .loaded(let records) = index.load() else { throw CodexFailure("The index must be readable.") }
            return records.map(\.id)
        }
        let outside = try await changeSessionsOutsideGit(in: store)
        XCTAssertEqual(listed(), outside)
        var git: [SessionID] = []
        for thread in ["1", "2"] {
            let session = try await running(in: worktreeA, thread: thread)
            git.append(try XCTUnwrap(store.adopt(session, in: RepositoryID(), repositoryIdentity: repositoryIdentity)))
        }
        XCTAssertEqual(listed(), [git[1], git[0], outside[0], outside[1]])

        store.move(git[1], before: outside[1], in: repository)
        XCTAssertEqual(listed(), [git[0], outside[0], git[1], outside[1]])
        XCTAssertEqual(try saved(), git)

        store.move(outside[1], before: git[0], in: repository)
        XCTAssertEqual(listed(), [outside[1], git[0], outside[0], git[1]])
        store.move(git[0], before: nil, in: repository)
        XCTAssertEqual(listed(), [outside[1], outside[0], git[1], git[0]])
        XCTAssertEqual(try saved(), [git[1], git[0]])
        await store.closeAll()
    }

    func testFixturesAndTestHostsUseNoIndex() throws {
        XCTAssertNil(AppDelegate.sessionIndex(arguments: ["/Quetzal", "--ui-fixture", "settings"], environment: [:]))
        XCTAssertNil(AppDelegate.sessionIndex(arguments: ["/Quetzal"], environment: ["XCTestConfigurationFilePath": "/x"]))
        XCTAssertEqual(AppDelegate.sessionIndex(arguments: ["/Quetzal"], environment: [:]), SessionIndex(url: try SessionIndex.defaultURL()))
        XCTAssertNil(AppDelegate.sessionIndex(arguments: ProcessInfo.processInfo.arguments,
                                              environment: ProcessInfo.processInfo.environment),
                     "This test host must not read the user's index.")
    }
}
