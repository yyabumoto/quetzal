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

    func testAdoptAddsAtTheBottomOfTheWorktreeAndSaves() async throws {
        let probe = NamingProbe()
        let store = store(index: index)
        let repository = RepositoryID()
        let sessions = [try await running(in: worktreeA, thread: "1"), try await running(in: worktreeB, thread: "2"),
                        try await running(in: worktreeA, thread: "3", title: nil, namer: probe.namer)]
        try await waitFor { probe.messages.count == 1 }
        defer { probe.resolve(0, title: "Decided") }
        let first = try XCTUnwrap(store.adopt(sessions[0], in: repository))
        let other = try XCTUnwrap(store.adopt(sessions[1], in: repository))
        let second = try XCTUnwrap(store.adopt(sessions[2], in: repository))
        XCTAssertEqual(store.records(in: worktree(worktreeA)).map(\.id), [first, second])
        XCTAssertEqual(store.records(in: worktree(worktreeB)).map(\.id), [other])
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
        XCTAssertNil(store.adopt(ChatSession(namer: .fallbackOnly), in: RepositoryID()))
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(index.load(), .loaded([]))
    }

    func testDecidedNameIsSaved() async throws {
        let probe = NamingProbe()
        let store = store(index: index)
        let session = try await running(in: worktreeA, title: nil, namer: probe.namer)
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID()))
        try await waitFor { probe.messages.count == 1 }
        probe.resolve(0, title: "Decided")
        try await waitFor { store.record(id)?.name == "Decided" }
        guard case .loaded(let saved) = index.load() else { return XCTFail() }
        XCTAssertEqual(saved.first?.name, "Decided")
        await session.close()
    }

    func testMoveStaysInsideTheWorktree() async throws {
        let store = store(index: index)
        let repository = RepositoryID()
        var ids: [SessionID] = []
        for (number, url) in [(1, worktreeA), (2, worktreeA), (3, worktreeB), (4, worktreeA)] {
            let session = try await running(in: url, thread: "\(number)")
            ids.append(try XCTUnwrap(store.adopt(session, in: repository)))
        }
        store.move(ids[3], before: ids[0])
        XCTAssertEqual(store.records(in: worktree(worktreeA)).map(\.id), [ids[3], ids[0], ids[1]])
        store.move(ids[3], before: nil)
        XCTAssertEqual(store.records(in: worktree(worktreeA)).map(\.id), [ids[0], ids[1], ids[3]])
        store.move(ids[0], before: ids[2])
        XCTAssertEqual(store.records(in: worktree(worktreeA)).map(\.id), [ids[0], ids[1], ids[3]])
        XCTAssertEqual(store.records(in: worktree(worktreeB)).map(\.id), [ids[2]])
        XCTAssertEqual(index.load(), .loaded(store.records))
        for id in ids { await store.session(id)?.close() }
    }

    func testRecordsMatchResolvedPathsAndSkipUnavailableWorktrees() async throws {
        let link = folder.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: worktreeA)
        let store = store()
        let session = try await running(in: worktreeA)
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID()))
        XCTAssertEqual(store.records(in: worktree(link)).map(\.id), [id])
        XCTAssertTrue(store.records(in: worktree(worktreeA, prunable: true)).isEmpty)
        XCTAssertTrue(store.records(in: worktree(worktreeB)).isEmpty)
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
        let id = try XCTUnwrap(store.adopt(session, in: repository))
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
        let id = try XCTUnwrap(store.adopt(session, in: RepositoryID()))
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
        store.adopt(first, in: repository)
        store.adopt(second, in: repository)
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
        store.adopt(shown, in: removed)
        store.adopt(hidden, in: removed)
        store.adopt(other, in: kept)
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

    func testWorktreeRowsStartExpandedAndShareTheirState() {
        let store = store()
        let row = worktree(worktreeA)
        XCTAssertTrue(store.isExpanded(row))
        store.setExpanded(row, false)
        XCTAssertFalse(store.isExpanded(worktree(worktreeA)), "Every window reads the same state.")
        XCTAssertTrue(store.isExpanded(worktree(worktreeB)))
        store.setExpanded(row, true)
        XCTAssertTrue(store.isExpanded(row))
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
