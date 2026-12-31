import XCTest
@testable import Quetzal

/// Hands out a new ControlledAgentClient for every connection a session makes.
@MainActor
final class ClientQueue {
    private(set) var clients: [ControlledAgentClient] = []
    var last: ControlledAgentClient? { clients.last }

    var connect: ChatSession.Connect {
        { [self] _, _ in
            let client = ControlledAgentClient()
            clients.append(client)
            return client
        }
    }
}

/// Holds each history read until the test returns it.
@MainActor
final class HistoryProbe {
    private(set) var reads: [(provider: Provider, id: String, worktree: URL)] = []
    private var waiting: [CheckedContinuation<[HistoryEntry], Error>] = []

    var read: ChatSession.ReadHistory {
        { [self] provider, id, worktree in
            try await withCheckedThrowingContinuation { continuation in
                reads.append((provider, id, worktree))
                waiting.append(continuation)
            }
        }
    }

    func finish(_ result: Result<[HistoryEntry], Error>) {
        guard !waiting.isEmpty else { return }
        waiting.removeFirst().resume(with: result)
    }
}

@MainActor
final class ChatSessionResumeTests: XCTestCase {
    private let settings = ModelSettings(model: nil, effort: "high")
    private let worktree = URL(fileURLWithPath: "/temporary/work", isDirectory: true)
    private let executable = URL(fileURLWithPath: "/usr/bin/false")

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for session state.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func record(provider: Provider = .codex, name: String? = "Saved") -> SessionRecord {
        SessionRecord(id: SessionID(), provider: provider, cliSessionID: "saved-thread", worktree: worktree.path, name: name)
    }

    private func restored(_ queue: ClientQueue, history: HistoryProbe? = nil, provider: Provider = .codex,
                          name: String? = "Saved", namer: WorkNamer = .fallbackOnly) -> ChatSession {
        ChatSession(restoring: record(provider: provider, name: name), settings: settings, namer: namer,
                    connect: queue.connect, readHistory: (history ?? HistoryProbe()).read)
    }

    /// A session started on a ControlledAgentClient and ready for a message.
    private func started(_ queue: ClientQueue, provider: Provider = .codex) async throws -> ChatSession {
        let session = ChatSession(namer: .fallbackOnly, connect: queue.connect)
        let starting = Task {
            await session.start(worktree: worktree, settings: settings, executable: executable, provider: provider)
        }
        try await waitFor { !queue.clients.isEmpty }
        _ = await queue.clients[0].waitForStart()
        await queue.clients[0].resumeStart(.success("thread"))
        await starting.value
        return session
    }

    func testDisconnectKeepsTheComposerAndAddsTheReason() async throws {
        let queue = ClientQueue()
        let session = try await started(queue)
        XCTAssertTrue(session.canEditDraft)
        session.draft = "typed"
        queue.clients[0].finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        XCTAssertEqual(session.messages.map(\.author), [.status])
        XCTAssertEqual(session.messages.last?.text, CodexFailure.disconnected.message)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.draft, "typed")
        XCTAssertTrue(session.canSend)
        XCTAssertTrue(session.canEditDraft)
        XCTAssertTrue(session.canEditSettings)
        session.draft = " "
        XCTAssertFalse(session.canSend)
    }

    func testClosingEndsTheConversationThatACommandCapturedAndADisconnectDoesnt() async throws {
        let queue = ClientQueue()
        let session = try await started(queue)
        func resume() async throws {
            let count = queue.clients.count + 1
            let sending = Task { await session.send("again") }
            try await waitFor { queue.clients.count == count }
            let client = queue.clients[count - 1]
            _ = await client.waitForStart()
            await client.resumeStart(.success("thread"))
            _ = await client.waitForTurn()
            await client.resumeTurn(.success("turn"))
            let accepted = await sending.value
            XCTAssertTrue(accepted)
        }
        let conversation = CommandConversation(session)
        queue.clients[0].finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        XCTAssertTrue(conversation.isLive)
        try await resume()
        XCTAssertTrue(conversation.isLive)

        await session.closeKeepingRecord()
        XCTAssertFalse(conversation.isLive)
        let closed = CommandConversation(session)
        XCTAssertTrue(closed.isLive)
        try await resume()
        XCTAssertFalse(conversation.isLive)
        XCTAssertTrue(closed.isLive)
        await session.close()
        XCTAssertFalse(closed.isLive)
    }

    func testSendingAfterDisconnectResumesOnANewConnection() async throws {
        let queue = ClientQueue()
        let session = try await started(queue)
        let old = queue.clients[0]
        old.finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        let sending = Task { await session.send("again", executable: { _ in XCTFail("The executable is known."); return .canceled }) }
        try await waitFor { queue.clients.count == 2 }
        let new = queue.clients[1]
        _ = await new.waitForStart()
        XCTAssertEqual(session.phase, .resuming)
        XCTAssertFalse(session.canEditDraft)
        XCTAssertEqual(session.draft, "")
        let resumed = await new.resumedThread
        XCTAssertEqual(resumed, "thread")
        await new.resumeStart(.success("thread"))
        let sent = await new.waitForTurn()
        XCTAssertEqual(sent, "again")
        old.emit(.message(ItemKey(thread: "thread", turn: "old", item: "a"), text: "stale", final: true))
        await new.resumeTurn(.success("turn"))
        let accepted = await sending.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(session.phase, .running)
        new.emit(.message(ItemKey(thread: "thread", turn: "turn", item: "a"), text: "fresh", final: true))
        new.emit(.completed(thread: "thread", turn: "turn", status: "completed", error: nil))
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.messages.map(\.text), [CodexFailure.disconnected.message, "again", "fresh"])
        let oldClosed = await old.isClosed
        XCTAssertTrue(oldClosed)
        await session.close()
    }

    func testSendingInAClosedSessionResumesAndKeepsTheReadHistory() async throws {
        let queue = ClientQueue(), history = HistoryProbe()
        let session = restored(queue, history: history)
        session.loadHistoryIfNeeded()
        try await waitFor { !history.reads.isEmpty }
        history.finish(.success([.user("before"), .agent("answer")]))
        try await waitFor { session.history == .live }
        session.draft = "next"
        let sending = Task { await session.send(session.draft, executable: { _ in .found(self.executable) }) }
        try await waitFor { queue.clients.count == 1 }
        _ = await queue.clients[0].waitForStart()
        XCTAssertEqual(session.phase, .resuming)
        XCTAssertEqual(session.messages.map(\.text), ["before", "answer", "next"])
        await queue.clients[0].resumeStart(.success("saved-thread"))
        _ = await queue.clients[0].waitForTurn()
        await queue.clients[0].resumeTurn(.success("turn"))
        let accepted = await sending.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(session.history, .live)
        XCTAssertEqual(session.phase, .running)
        await session.close()
    }

    func testFailedResumeReturnsTheMessageAndThePhase() async throws {
        for streamEndsFirst in [false, true] {
            let queue = ClientQueue()
            let session = restored(queue)
            let sending = Task { await session.send("hello", executable: { _ in .found(self.executable) }) }
            try await waitFor { queue.clients.count == 1 }
            let client = queue.clients[0]
            _ = await client.waitForStart()
            if streamEndsFirst {
                client.finish(throwing: CodexFailure("Codex exited: no rollout found"))
                try await Task.sleep(for: .milliseconds(50))
            }
            await client.resumeStart(.failure(CodexFailure("no rollout found for thread id saved-thread")))
            let accepted = await sending.value
            XCTAssertFalse(accepted)
            XCTAssertEqual(session.phase, .closed, "\(streamEndsFirst)")
            XCTAssertEqual(session.draft, "hello")
            XCTAssertTrue(session.messages.isEmpty, "\(streamEndsFirst)")
            XCTAssertEqual(session.notice, "no rollout found for thread id saved-thread")
            let closed = await client.isClosed
            XCTAssertTrue(closed)
        }
    }

    func testFailedResumeAfterDisconnectStaysDisconnected() async throws {
        let queue = ClientQueue()
        let session = try await started(queue)
        queue.clients[0].finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        let sending = Task { await session.send("hello") }
        try await waitFor { queue.clients.count == 2 }
        _ = await queue.clients[1].waitForStart()
        await queue.clients[1].resumeStart(.failure(CodexFailure("Codex did not open the selected worktree.")))
        _ = await sending.value
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertEqual(session.messages.map(\.text), [CodexFailure.disconnected.message])
        XCTAssertEqual(session.draft, "hello")
    }

    func testDisconnectBeforeTheResumedTurnStartsReturnsTheMessage() async throws {
        let queue = ClientQueue()
        let session = restored(queue)
        let sending = Task { await session.send("hello", executable: { _ in .found(self.executable) }) }
        try await waitFor { queue.clients.count == 1 }
        let client = queue.clients[0]
        _ = await client.waitForStart()
        await client.resumeStart(.success("saved-thread"))
        _ = await client.waitForTurn()
        client.finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        await client.resumeTurn(.failure(CodexFailure.disconnected))
        let accepted = await sending.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertEqual(session.draft, "hello")
        XCTAssertEqual(session.messages.map(\.text), [CodexFailure.disconnected.message])
    }

    func testClosingWhileResumingStopsTheNewConnection() async throws {
        let queue = ClientQueue()
        let session = restored(queue)
        let sending = Task { await session.send("hello", executable: { _ in .found(self.executable) }) }
        try await waitFor { queue.clients.count == 1 }
        _ = await queue.clients[0].waitForStart()
        await session.closeKeepingRecord()
        let closed = await queue.clients[0].isClosed
        XCTAssertTrue(closed)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertEqual(session.draft, "hello")
        XCTAssertTrue(session.messages.isEmpty)
        let accepted = await sending.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.history, .notLoaded)
    }

    func testCancelingTheExecutablePanelChangesNothing() async {
        let queue = ClientQueue()
        let session = restored(queue)
        session.draft = "hello"
        let accepted = await session.send("hello", executable: { _ in .canceled })
        XCTAssertFalse(accepted)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertEqual(session.draft, "hello")
        XCTAssertNil(session.notice)
        XCTAssertTrue(queue.clients.isEmpty)
    }

    func testRestoredSessionReadsHistoryOnlyWhenClosedAndNotLoaded() async throws {
        let queue = ClientQueue(), history = HistoryProbe()
        let session = restored(queue, history: history, provider: .claudeCode)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertEqual(session.history, .notLoaded)
        XCTAssertEqual(session.cliSessionID, "saved-thread")
        XCTAssertEqual(session.title, "Saved")
        XCTAssertEqual(session.settings, settings)
        XCTAssertTrue(session.canEditSettings)
        session.loadHistoryIfNeeded()
        session.loadHistoryIfNeeded()
        XCTAssertEqual(session.history, .loading)
        try await waitFor { !history.reads.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(history.reads.count, 1)
        XCTAssertEqual(history.reads.first?.provider, .claudeCode)
        XCTAssertEqual(history.reads.first?.id, "saved-thread")
        XCTAssertEqual(history.reads.first?.worktree, worktree)
        session.draft = "hello"
        XCTAssertFalse(session.canSend)
        XCTAssertFalse(session.canEditDraft)
        let sent = await session.send("hello")
        XCTAssertFalse(sent)
        history.finish(.success([.user("q"), .agent("a"), .status("Turn interrupted.")]))
        try await waitFor { session.history == .live }
        XCTAssertEqual(session.messages.map(\.author), [.user, .claude, .status])
        XCTAssertEqual(session.messages.map(\.text), ["q", "a", "Turn interrupted."])
        XCTAssertTrue(session.canSend)
        session.loadHistoryIfNeeded()
        XCTAssertEqual(history.reads.count, 1)
        XCTAssertTrue(queue.clients.isEmpty, "Reading the history never resumes the CLI.")
    }

    func testReadingGoesOnWhenTheCallerIsCanceled() async throws {
        let session = ChatSession(restoring: record(), settings: settings, namer: .fallbackOnly,
                                  connect: { _, _ in ControlledAgentClient() },
                                  readHistory: { _, _, _ in
                                      try await Task.sleep(for: .milliseconds(50))
                                      return [.user("q"), .agent("a")]
                                  })
        let caller = Task { session.loadHistoryIfNeeded() }
        caller.cancel()
        await caller.value
        try await waitFor { session.history == .live }
        XCTAssertEqual(session.messages.map(\.author), [.user, .codex])
    }

    func testUnreadableHistoryStillAllowsSending() async throws {
        let queue = ClientQueue(), history = HistoryProbe()
        let session = restored(queue, history: history)
        session.loadHistoryIfNeeded()
        try await waitFor { !history.reads.isEmpty }
        history.finish(.failure(CodexFailure("thread not loaded: saved-thread")))
        try await waitFor { session.history != .loading }
        XCTAssertEqual(session.history, .unavailable(reason: "thread not loaded: saved-thread"))
        session.draft = "hello"
        XCTAssertTrue(session.canSend)
        XCTAssertTrue(session.canEditDraft)
    }

    func testCloseKeepingRecordDropsTheConversationAfterTheCLIExits() async throws {
        let queue = ClientQueue()
        let session = try await started(queue)
        let sending = Task { await session.send("1") }
        _ = await queue.clients[0].waitForTurn()
        await queue.clients[0].resumeTurn(.success("turn"))
        _ = await sending.value
        queue.clients[0].emit(.approval(ApprovalRequest(id: .string("a"), kind: .command, key: ItemKey(thread: "thread", turn: "turn", item: "c"),
                                                        params: .object(["command": .string("ls")]))))
        try await waitFor { session.approvals.count == 1 }
        session.draft = "unsent"
        let closing = session.closeKeepingRecordImmediately()
        XCTAssertEqual(session.phase, .closed)
        XCTAssertTrue(session.approvals.isEmpty)
        XCTAssertEqual(session.history, .live)
        XCTAssertEqual(session.messages.map(\.text), ["1"])
        await closing.value
        let closed = await queue.clients[0].isClosed
        XCTAssertTrue(closed)
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.history, .notLoaded)
        XCTAssertEqual(session.draft, "unsent")
        XCTAssertEqual(session.cliSessionID, "thread")
        XCTAssertEqual(session.worktree, worktree)
        XCTAssertTrue(session.canEditDraft)
    }

    func testResumedSessionNamesOnlyWhenUnnamed() async throws {
        for name in ["Saved", nil] as [String?] {
            let queue = ClientQueue(), probe = NamingProbe()
            let session = restored(queue, name: name, namer: probe.namer)
            var changes: [String?] = []
            session.onTitleChange = { changes.append($0) }
            let sending = Task { await session.send("hello", executable: { _ in .found(self.executable) }) }
            try await waitFor { queue.clients.count == 1 }
            _ = await queue.clients[0].waitForStart()
            await queue.clients[0].resumeStart(.success("saved-thread"))
            _ = await queue.clients[0].waitForTurn()
            await queue.clients[0].resumeTurn(.success("turn"))
            _ = await sending.value
            if name == nil {
                try await waitFor { probe.messages == ["hello"] }
                probe.resolve(0, title: "Named later")
                try await waitFor { session.title == "Named later" }
                XCTAssertEqual(changes, ["Named later"])
            } else {
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertTrue(probe.messages.isEmpty)
                XCTAssertEqual(session.title, "Saved")
                XCTAssertTrue(changes.isEmpty)
            }
            await session.close()
        }
    }

    func testDraftCanBeEditedOnlyWhenMessagesAreAccepted() async throws {
        let queue = ClientQueue()
        let session = ChatSession(namer: .fallbackOnly, connect: queue.connect)
        XCTAssertFalse(session.canEditDraft)
        let starting = Task { await session.start(worktree: worktree, settings: settings, executable: executable) }
        try await waitFor { !queue.clients.isEmpty }
        _ = await queue.clients[0].waitForStart()
        XCTAssertEqual(session.phase, .connecting)
        XCTAssertFalse(session.canEditDraft)
        await queue.clients[0].resumeStart(.success("thread"))
        await starting.value
        XCTAssertTrue(session.canEditDraft)
        let sending = Task { await session.send("1") }
        _ = await queue.clients[0].waitForTurn()
        XCTAssertEqual(session.phase, .sending)
        XCTAssertFalse(session.canEditDraft)
        await queue.clients[0].resumeTurn(.success("turn"))
        _ = await sending.value
        XCTAssertEqual(session.phase, .running)
        XCTAssertFalse(session.canEditDraft)
        await session.interrupt()
        XCTAssertEqual(session.phase, .interrupting)
        XCTAssertFalse(session.canEditDraft)
        await session.close()
    }

    func testResumingUsesTheLastPermissionModeOrTheOneChosenSince() async throws {
        for disconnects in [true, false] {
            for chosen in [nil, "auto"] as [String?] {
                let queue = ClientQueue()
                let session = try await started(queue, provider: .claudeCode)
                queue.clients[0].emit(.permissionMode("plan"))
                try await waitFor { session.settings.permissionMode == "plan" }
                if disconnects {
                    queue.clients[0].finish(throwing: ClaudeCodeFailure.disconnected)
                    try await waitFor { session.phase == .disconnected }
                } else {
                    await session.closeKeepingRecord()
                }
                XCTAssertEqual(session.settings.permissionMode, "plan")
                if let chosen {
                    await session.selectPermissionMode(chosen)
                    XCTAssertEqual(session.settings.permissionMode, chosen)
                }
                let sending = Task { await session.send("again", executable: { _ in .found(self.executable) }) }
                try await waitFor { queue.clients.count == 2 }
                _ = await queue.clients[1].waitForStart()
                let resumed = await queue.clients[1].startedSettings
                XCTAssertEqual(resumed?.permissionMode, chosen ?? "plan", "\(disconnects)")
                let requested = await queue.clients[0].requestedModes
                XCTAssertEqual(requested, [])
                await session.close()
                _ = await sending.value
            }
        }
    }

    func testPermissionModeFailureAfterClosingIsNotShown() async throws {
        let queue = ClientQueue()
        let session = try await started(queue, provider: .claudeCode)
        let selecting = Task { await session.selectPermissionMode("auto") }
        _ = await queue.clients[0].waitForModes(1)
        await session.closeKeepingRecord()
        await selecting.value
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertNil(session.settings.permissionMode)
    }

    func testRestoredSessionLeavesThePermissionModeToTheCLI() async throws {
        let queue = ClientQueue()
        let session = restored(queue, provider: .claudeCode)
        XCTAssertNil(session.settings.permissionMode)
        let sending = Task { await session.send("hello", executable: { _ in .found(self.executable) }) }
        try await waitFor { queue.clients.count == 1 }
        let client = queue.clients[0]
        _ = await client.waitForStart()
        let resumed = await client.startedSettings
        XCTAssertEqual(resumed, settings)
        XCTAssertEqual(session.phase, .resuming)
        await session.selectPermissionMode("auto")
        XCTAssertNil(session.settings.permissionMode)
        let requested = await client.requestedModes
        XCTAssertEqual(requested, [])
        client.emit(.permissionMode("plan"))
        await client.resumeStart(.success("saved-thread"))
        try await waitFor { session.settings.permissionMode == "plan" }
        await session.close()
        _ = await sending.value
    }
}
