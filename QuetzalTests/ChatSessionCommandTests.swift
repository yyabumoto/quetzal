import XCTest
@testable import Quetzal

@MainActor
final class ChatSessionCommandTests: XCTestCase {
    private let settings = ModelSettings(model: nil, effort: nil)
    private let worktree = URL(fileURLWithPath: "/temporary/work", isDirectory: true)
    private let executable = URL(fileURLWithPath: "/usr/bin/false")
    private var queue = ClientQueue()
    private var history = HistoryProbe()
    /// The connections made for each script, in order.
    private var connections: [String: [FakeTerminalConnection]] = [:]
    private var startError: TerminalStartError?
    private var foundExecutable: URL?

    private static let commands = ["o", "a", "b", "c"]
    private static let reply = commands.map { "```bash\n\($0)\n```\n" }.joined()

    override func setUp() async throws {
        queue = ClientQueue()
        history = HistoryProbe()
        connections = [:]
        startError = nil
        foundExecutable = nil
    }

    // MARK: Helpers

    private func waitFor(_ what: String = "session state", line: UInt = #line,
                         _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for \(what) (line \(line)).") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func makeCommand(_ script: String) -> any TerminalConnection {
        let connection = FakeTerminalConnection()
        connection.startError = startError
        connections[script, default: []].append(connection)
        return connection
    }

    /// A ready session whose last response suggests commands.
    private func ready(namer: WorkNamer = .fallbackOnly, title: String? = "Name") async throws -> ChatSession {
        let session = ChatSession(namer: namer, connect: queue.connect, readHistory: history.read,
                                  makeCommand: { self.makeCommand($0) }, findExecutable: { _ in self.foundExecutable })
        let starting = Task { await session.start(worktree: worktree, settings: settings, executable: executable, title: title) }
        try await waitFor { self.queue.last != nil }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        let sending = Task { await session.send("go") }
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("t0"))
        _ = await sending.value
        emitReply(turn: "t0")
        complete("t0")
        try await waitFor { session.phase == .ready }
        return session
    }

    /// A closed session that read a history whose last response is reply, by default with the same commands.
    private func closed(reply: String = ChatSessionCommandTests.reply) async throws -> ChatSession {
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread", worktree: worktree.path, name: "Name")
        let session = ChatSession(restoring: record, settings: settings, namer: .fallbackOnly, connect: queue.connect,
                                  readHistory: history.read, makeCommand: { self.makeCommand($0) },
                                  findExecutable: { _ in self.foundExecutable })
        session.loadHistoryIfNeeded()
        try await readHistory(session, reply: reply)
        return session
    }

    private func readHistory(_ session: ChatSession, reply: String = ChatSessionCommandTests.reply) async throws {
        let reads = history.reads.count
        if reads == 0 { try await waitFor { self.history.reads.count == 1 } }
        history.finish(.success([.user("go"), .agent(reply)]))
        try await waitFor { session.history == .live }
    }

    /// The client of the last connection.
    private var client: ControlledAgentClient { queue.last! }

    private func emitReply(turn: String) {
        client.emit(.message(ItemKey(thread: "thread", turn: turn, item: "reply"), text: Self.reply, final: true))
    }

    private func complete(_ turn: String, _ status: String = "completed") {
        client.emit(.completed(thread: "thread", turn: turn, status: status, error: nil))
    }

    private func block(_ script: String, in session: ChatSession) throws -> CommandBlock {
        for case .command(let block) in session.messages.flatMap({ $0.content?.segments ?? [] }) where block.script == script {
            return block
        }
        throw CodexFailure("No response has the command \(script).")
    }

    private func run(_ script: String, in session: ChatSession) throws {
        session.run(try block(script, in: session))
    }

    private func end(_ script: String, _ exit: ShellExit = .status(1)) {
        connections[script]?.last?.end(exit)
    }

    private func command(_ script: String, in session: ChatSession) throws -> CommandRun {
        try XCTUnwrap(session.commands[try block(script, in: session).id])
    }

    private func delivery(_ script: String, in session: ChatSession) throws -> CommandRun.Delivery {
        try command(script, in: session).delivery
    }

    /// The commands whose results text contains, in order.
    private func scripts(in text: String?) -> [String] {
        (text ?? "").matches(of: /```bash\n(.+)\n```/).map { String($0.1) }
    }

    /// Waits until the current client got a request with exactly these results, and returns it.
    @discardableResult
    private func request(_ expected: [String], in session: ChatSession, line: UInt = #line) async throws -> String {
        try await waitFor("a request with \(expected)", line: line) {
            guard session.phase == .sending, let client = self.queue.last else { return false }
            return self.scripts(in: await client.sentTexts.last) == expected
        }
        return await client.sentTexts.last ?? ""
    }

    /// Waits until a new connection resumes the session.
    private func resuming(_ session: ChatSession, connection: Int, line: UInt = #line) async throws {
        try await waitFor("connection \(connection)", line: line) { self.queue.clients.count == connection && session.phase == .resuming }
        _ = await client.waitForStart()
    }

    private func accept(_ turn: String, in session: ChatSession) async throws {
        await client.resumeTurn(.success(turn))
        try await waitFor { session.phase == .running }
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(60))
    }

    /// Sends text from the composer.
    private func send(_ text: String, in session: ChatSession) -> Task<Bool, Never> {
        session.draft = text
        return Task { await session.send(session.draft, executable: { _ in .found(self.executable) }) }
    }

    // MARK: Sending

    func testAResultIsSentAtOnceWhenReady() async throws {
        let session = try await ready()
        try run("a", in: session)
        XCTAssertEqual(connections["a"]?.first?.directory, worktree)
        XCTAssertTrue(session.hasRunningCommand)
        connections["a"]?[0].write("out\r\n")
        end("a")
        let text = try await request(["a"], in: session)
        XCTAssertEqual(text, "I ran this command in the worktree, outside your sandbox:\n\n```bash\na\n```\n\n"
                       + "Exit code 1. Output:\n\n```\nout\n```")
        XCTAssertEqual(session.messages.last?.author, .user)
        XCTAssertEqual(session.messages.last?.text, "Sent the result of “a” (exit code 1).")
        XCTAssertNil(session.messages.last?.content)
        XCTAssertEqual(try delivery("a", in: session), .sent)
        XCTAssertFalse(session.hasRunningCommand)
        try await accept("t1", in: session)
        await session.close()
    }

    func testResultsWaitForTheRequestAndGoInOneMessage() async throws {
        let session = try await ready()
        let sending = send("question", in: session)
        try await request([], in: session)
        for script in ["a", "b", "c"] { try run(script, in: session) }
        end("b")
        XCTAssertEqual(try delivery("b", in: session), .afterRequest)
        try await accept("t1", in: session)
        _ = await sending.value
        client.emit(.approval(ApprovalRequest(id: .string("x"), kind: .command, key: ItemKey(thread: "thread", turn: "t1", item: "i"),
                                              params: .object(["command": .string("ls")]))))
        try await waitFor { session.approvals.count == 1 }
        end("a", .signal(9))
        try await settle()
        let before = await client.sentTexts.count
        XCTAssertEqual(before, 2)
        complete("t1")
        try await request(["b", "a"], in: session)
        XCTAssertEqual(session.messages.last?.text, "Sent the result of “b” (exit code 1).\nSent the result of “a” (signal 9).")
        XCTAssertEqual(try command("c", in: session).state, .running)
        await session.close()
    }

    func testAfterAFailedRequestResultsWaitForTheNextMessage() async throws {
        for outcome in ["failed", "interrupted", "disconnected"] {
            queue = ClientQueue()
            let session = try await ready()
            let sending = send("question", in: session)
            try await request([], in: session)
            try await accept("t1", in: session)
            _ = await sending.value
            for script in ["a", "b"] { try run(script, in: session) }
            end("a")
            if outcome == "disconnected" {
                client.finish(throwing: CodexFailure.disconnected)
                try await waitFor { session.phase == .disconnected }
            } else {
                complete("t1", outcome)
                try await waitFor { session.phase == .ready }
            }
            try await settle()
            XCTAssertEqual(try delivery("a", in: session), .withNextMessage, outcome)
            XCTAssertNotEqual(session.phase, .sending, outcome)

            // A result that arrives later is sent alone.
            end("b")
            if outcome == "disconnected" {
                try await resuming(session, connection: 2)
                await client.resumeStart(.success("thread"))
            }
            try await request(["b"], in: session)
            XCTAssertEqual(try delivery("a", in: session), .withNextMessage, outcome)
            try await accept("t2", in: session)
            complete("t2")
            try await waitFor { session.phase == .ready }
            let next = send("next", in: session)
            let text = try await request(["a"], in: session)
            XCTAssertTrue(text.hasSuffix("\n\nnext"), outcome)
            XCTAssertEqual(session.messages.last?.text, "Sent the result of “a” (exit code 1).\n\nnext", outcome)
            try await accept("t3", in: session)
            _ = await next.value
            await session.close()
        }
    }

    func testAResponseAfterTheCompletedTurnSendsWaitingResultsOnce() async throws {
        for result: Result<String, Error> in [.success("t1"), .failure(CodexFailure("late"))] {
            queue = ClientQueue()
            let session = try await ready()
            let sending = send("question", in: session)
            try await request([], in: session)
            try run("a", in: session)
            end("a")
            complete("t1")
            try await waitFor { session.phase == .ready }
            try await settle()
            XCTAssertEqual(session.phase, .ready, "The first request's response is still missing.")
            XCTAssertEqual(try delivery("a", in: session), .afterRequest)
            await client.resumeTurn(result)
            _ = await sending.value
            try await request(["a"], in: session)
            try await accept("t2", in: session)
            complete("t2")
            try await waitFor { session.phase == .ready }
            try await settle()
            let count = await client.sentTexts.count
            XCTAssertEqual(count, 3)
            await session.close()
        }
    }

    // MARK: The composer

    func testTheDraftStaysEditableWhileOnlyResultsAreSent() async throws {
        let session = try await closed()
        foundExecutable = executable
        session.draft = "0"
        func check(_ phase: ChatSession.Phase, line: UInt = #line) {
            XCTAssertEqual(session.phase, phase, line: line)
            XCTAssertTrue(session.canEditDraft, line: line)
            XCTAssertFalse(session.canSend, line: line)
            session.draft += "\(phase)"
        }
        try run("a", in: session)
        end("a")
        try await resuming(session, connection: 1)
        check(.resuming)
        await client.resumeStart(.success("thread"))
        try await request(["a"], in: session)
        check(.sending)
        try await accept("t1", in: session)
        check(.running)
        await session.interrupt()
        check(.interrupting)
        complete("t1", "interrupted")
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.draft, "0resumingsendingrunninginterrupting")
        XCTAssertTrue(session.canSend)

        // A failed submission, a completed turn, a disconnect, a failed resume, and Close Session keep it too.
        try run("b", in: session)
        end("b")
        try await request(["b"], in: session)
        session.draft = "failed"
        await client.resumeTurn(.failure(CodexFailure("Busy")))
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.draft, "failed")
        try run("c", in: session)
        end("c")
        try await request(["c"], in: session)
        try await accept("t2", in: session)
        complete("t2")
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.draft, "failed")
        try run("a", in: session)
        end("a")
        try await request(["a"], in: session)
        try await accept("t3", in: session)
        client.finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        XCTAssertEqual(session.draft, "failed")
        try run("o", in: session)
        end("o")
        try await resuming(session, connection: 2)
        session.draft = "not resumed"
        await client.resumeStart(.failure(CodexFailure("gone")))
        try await waitFor { session.phase == .disconnected }
        XCTAssertEqual(session.draft, "not resumed")
        try run("c", in: session)
        end("c")
        try await resuming(session, connection: 3)
        await session.closeKeepingRecord()
        XCTAssertEqual(session.draft, "not resumed")
        XCTAssertTrue(session.canEditDraft)
    }

    // MARK: Failures

    func testResultsStayWhenSendingFails() async throws {
        for resumes in [true, false] {
            queue = ClientQueue()
            foundExecutable = executable
            let session = resumes ? try await closed() : try await ready()
            history = HistoryProbe()
            // Fails the next request, at the resume or at startTurn.
            func fail(_ scripts: [String], connection: Int, meanwhile: () throws -> Void) async throws {
                if resumes {
                    try await resuming(session, connection: connection)
                    try meanwhile()
                    await client.resumeStart(.failure(CodexFailure("No luck")))
                } else {
                    try await request(scripts, in: session)
                    try meanwhile()
                    await client.resumeTurn(.failure(CodexFailure("No luck")))
                }
                try await waitFor { session.notice == "No luck" }
                try await settle()
                XCTAssertEqual(session.phase, resumes ? .closed : .ready)
            }
            let count = session.messages.count
            for script in Self.commands { try run(script, in: session) }
            end("o")
            try await fail(["o"], connection: 1) {}
            XCTAssertEqual(try delivery("o", in: session), .withNextMessage)
            XCTAssertEqual(session.messages.count, count)

            end("a")
            try await fail(["a"], connection: 2) { self.end("b") }
            for script in ["o", "a", "b"] { XCTAssertEqual(try delivery(script, in: session), .withNextMessage, script) }

            // A result that arrives later goes alone, and the user's message takes the others in the order they ended.
            end("c")
            if resumes {
                try await resuming(session, connection: 3)
                await client.resumeStart(.success("thread"))
            }
            try await request(["c"], in: session)
            try await accept("t1", in: session)
            complete("t1")
            try await waitFor { session.phase == .ready }
            let sending = send("next", in: session)
            let text = try await request(["o", "a", "b"], in: session)
            XCTAssertTrue(text.hasSuffix("\n\nnext"))
            try await accept("t2", in: session)
            _ = await sending.value
            await session.close()
        }
    }

    func testAFailedMessageReturnsOnlyItsTextToTheDraft() async throws {
        for resumes in [true, false] {
            queue = ClientQueue()
            history = HistoryProbe()
            let session = resumes ? try await closed() : try await ready()
            for script in ["a", "b"] { try run(script, in: session) }
            // Without a known CLI, or with a failed first request, a waits for the next message.
            foundExecutable = nil
            end("a")
            if !resumes {
                try await request(["a"], in: session)
                await client.resumeTurn(.failure(CodexFailure("Busy")))
            }
            try await waitFor { (try? self.delivery("a", in: session)) == .withNextMessage }
            let sending = send("question", in: session)
            if resumes {
                try await resuming(session, connection: 1)
                XCTAssertFalse(session.canEditDraft)
                end("b")
                await client.resumeStart(.failure(CodexFailure("No luck")))
            } else {
                try await request(["a"], in: session)
                end("b")
                await client.resumeTurn(.failure(CodexFailure("No luck")))
            }
            let accepted = await sending.value
            XCTAssertFalse(accepted)
            try await settle()
            XCTAssertEqual(session.phase, resumes ? .closed : .ready)
            XCTAssertEqual(session.draft, "question")
            XCTAssertEqual(session.notice, "No luck")
            for script in ["a", "b"] { XCTAssertEqual(try delivery(script, in: session), .withNextMessage, script) }
            await session.close()
        }
    }

    func testADisconnectBeforeTheResponseDoesntResumeYet() async throws {
        for text in [nil, "question"] as [String?] {
            for succeeds in [false, true] {
                queue = ClientQueue()
                let session = try await ready()
                for script in ["a", "b"] { try run(script, in: session) }
                var sending: Task<Bool, Never>?
                if let text { sending = send(text, in: session) } else { end("a") }
                let sent = text == nil ? ["a"] : []
                try await request(sent, in: session)
                let first = client
                first.finish(throwing: CodexFailure.disconnected)
                try await waitFor { session.phase == .disconnected }
                end("b")
                try await settle()
                XCTAssertEqual(queue.clients.count, 1, "Resuming now would lose what the request sent.")
                XCTAssertEqual(try delivery("b", in: session), .afterRequest)
                if succeeds {
                    await first.resumeTurn(.success("t1"))
                    try await resuming(session, connection: 2)
                    await client.resumeStart(.success("thread"))
                    try await request(["b"], in: session)
                } else {
                    await first.resumeTurn(.failure(CodexFailure.disconnected))
                    try await waitFor { (try? self.delivery("b", in: session)) == .withNextMessage }
                    if text == nil { XCTAssertEqual(try delivery("a", in: session), .withNextMessage) }
                    try await settle()
                    XCTAssertEqual(session.phase, .disconnected)
                    XCTAssertEqual(session.draft, text ?? "")
                    XCTAssertEqual(queue.clients.count, 1)
                }
                _ = await sending?.value
                await session.close()
            }
        }
    }

    func testClosingWhileSendingDropsEveryResult() async throws {
        let session = try await ready()
        for script in ["a", "b", "c"] { try run(script, in: session) }
        end("a")
        try await request(["a"], in: session)
        end("b")
        let running = try XCTUnwrap(connections["c"]?.last)
        // Closing the client fails the startTurn call that is still waiting.
        await session.closeKeepingRecord()
        XCTAssertTrue(running.isClosed)
        XCTAssertTrue(session.commands.isEmpty)
        XCTAssertFalse(session.isActive)
        XCTAssertNil(session.notice)
        try await settle()
        XCTAssertEqual(session.phase, .closed)

        session.loadHistoryIfNeeded()
        try await readHistory(session)
        let sending = send("next", in: session)
        try await resuming(session, connection: 2)
        await client.resumeStart(.success("thread"))
        let text = try await request([], in: session)
        XCTAssertEqual(text, "next")
        try await accept("t2", in: session)
        _ = await sending.value
        await session.close()
    }

    func testClosingBeforeTheResponseDoesntHoldLaterResults() async throws {
        let session = try await ready()
        let sending = send("question", in: session)
        try await request([], in: session)
        await session.closeKeepingRecord()
        _ = await sending.value
        session.loadHistoryIfNeeded()
        try await readHistory(session)
        try run("a", in: session)
        end("a")
        try await resuming(session, connection: 2)
        await client.resumeStart(.success("thread"))
        try await request(["a"], in: session)
        await session.close()
    }

    // MARK: Resuming

    func testAClosedSessionResumesForAResult() async throws {
        let session = try await closed()
        foundExecutable = executable
        try run("a", in: session)
        XCTAssertEqual(session.phase, .closed)
        XCTAssertTrue(session.isActive)
        end("a")
        try await resuming(session, connection: 1)
        let thread = await client.resumedThread
        XCTAssertEqual(thread, "thread")
        await client.resumeStart(.success("thread"))
        try await request(["a"], in: session)
        XCTAssertEqual(session.messages.map(\.text).last, "Sent the result of “a” (exit code 1).")
        await session.close()
    }

    func testResultsWaitWhenTheCLIIsntFound() async throws {
        let session = try await closed()
        for script in ["a", "b"] { try run(script, in: session) }
        end("a")
        end("b")
        try await waitFor { session.notice == "Quetzal couldn't find the Codex CLI." }
        XCTAssertEqual(session.phase, .closed)
        XCTAssertTrue(queue.clients.isEmpty)
        for script in ["a", "b"] { XCTAssertEqual(try delivery(script, in: session), .withNextMessage) }
        // Canceling the file panel keeps them too.
        let canceled = await session.send("next", executable: { _ in .canceled })
        XCTAssertFalse(canceled)
        XCTAssertEqual(try delivery("a", in: session), .withNextMessage)
        let sending = send("next", in: session)
        try await resuming(session, connection: 1)
        await client.resumeStart(.success("thread"))
        try await request(["a", "b"], in: session)
        try await accept("t1", in: session)
        _ = await sending.value
        await session.close()
    }

    // MARK: Commands

    func testRunGivesTheScriptWithItsInvisibleCharacters() async throws {
        let script = "rm a\u{202E}txt.b"
        let session = try await closed(reply: "```bash\n\(script)\n```")
        try run(script, in: session)
        XCTAssertEqual(Array(connections.keys), [script])
        await session.close()
    }

    func testStoppedAndFailedCommandsSendNothing() async throws {
        let session = try await ready()
        try run("a", in: session)
        await session.commands[try block("a", in: session).id]?.stop().value
        startError = .noShell
        try run("o", in: session)
        try await settle()
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(try command("a", in: session).state, .stopped)
        XCTAssertEqual(try delivery("a", in: session), .none)
        XCTAssertEqual(try command("o", in: session).state,
                       .failed(reason: "Quetzal couldn't find an executable login shell, SHELL, or /bin/zsh."))
        let count = await client.sentTexts.count
        XCTAssertEqual(count, 1)
        XCTAssertFalse(session.hasRunningCommand)
        await session.close()
    }

    func testTheResultOfAnInterruptedCommandIsSent() async throws {
        let session = try await ready()
        for (index, (script, exit, text)) in [("a", ShellExit.signal(SIGINT), "Ended by signal 2. "),
                                              ("b", .status(130), "Exit code 130. ")].enumerated() {
            try run(script, in: session)
            end(script, exit)
            let sent = try await request([script], in: session)
            XCTAssertTrue(sent.contains(text), sent)
            try await accept("t\(index + 1)", in: session)
            complete("t\(index + 1)")
            try await waitFor { session.phase == .ready }
        }
        await session.close()
    }

    func testRunningAgain() async throws {
        let session = try await ready()
        let first = try block("a", in: session)
        session.run(first)
        session.run(first)
        XCTAssertEqual(connections["a"]?.count, 1, "A running command isn't started again.")
        try run("b", in: session)
        XCTAssertEqual(session.commands.count, 2)
        let old = try command("a", in: session)
        await old.stop().value
        session.run(first)
        XCTAssertEqual(connections["a"]?.count, 2)
        XCTAssertNotEqual(try command("a", in: session).id, old.id)
        XCTAssertTrue(session.hasRunningCommand)
        await session.close()
        XCTAssertEqual(connections.values.flatMap { $0 }.filter(\.isClosed).count, 3)
        session.run(first)
        XCTAssertTrue(session.commands.isEmpty, "The setup screen has no worktree to run in.")
    }

    func testOnlyTheUsersTextNamesTheSession() async throws {
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer, connect: queue.connect, readHistory: history.read,
                                  makeCommand: { self.makeCommand($0) }, findExecutable: { _ in self.executable })
        // The first message fails, so the session stays unnamed with a conversation.
        let starting = Task { await session.start(worktree: worktree, settings: settings, executable: executable) }
        try await waitFor { self.queue.last != nil }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        emitReply(turn: "t0")
        complete("t0")
        try await waitFor { (try? self.block("a", in: session)) != nil && session.phase == .ready }
        for script in ["a", "b"] { try run(script, in: session) }
        end("a")
        try await request(["a"], in: session)
        try await settle()
        XCTAssertTrue(probe.messages.isEmpty)
        try await accept("t1", in: session)
        end("b")
        complete("t1", "failed")
        try await waitFor { session.phase == .ready }
        let sending = send("question", in: session)
        try await request(["b"], in: session)
        try await waitFor { probe.messages == ["question"] }
        try await accept("t2", in: session)
        _ = await sending.value
        await session.close()
    }

    func testClosingStopsCommandsAndDropsWaitingResults() async throws {
        let session = try await closed()
        for script in ["a", "b"] { try run(script, in: session) }
        end("a")
        try await waitFor { (try? self.delivery("a", in: session)) == .withNextMessage }
        let running = try XCTUnwrap(connections["b"]?.last)
        running.holdsClose = true
        let closing = session.closeKeepingRecordImmediately()
        try await settle()
        XCTAssertFalse(session.messages.isEmpty, "The conversation stays until the command ended.")
        XCTAssertTrue(session.isActive)
        running.release()
        await closing.value
        XCTAssertTrue(running.isClosed)
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertTrue(session.commands.isEmpty)
        XCTAssertEqual(session.history, .notLoaded)
        XCTAssertFalse(session.isActive)
    }

    func testRunningWhileClosingKeepsTheConversation() async throws {
        let session = try await ready()
        try run("a", in: session)
        let stopped = try XCTUnwrap(connections["a"]?.last)
        stopped.holdsClose = true
        let closing = session.closeKeepingRecordImmediately()
        try run("b", in: session)
        try await settle()
        stopped.release()
        await closing.value
        XCTAssertFalse(session.messages.isEmpty)
        XCTAssertEqual(session.history, .live)
        XCTAssertEqual(try command("a", in: session).state, .stopped)
        XCTAssertEqual(try command("b", in: session).state, .running)
        end("b")
        try await resuming(session, connection: 2)
        await session.close()
    }

    func testARunWhoseBlockChangedStaysWithItsMessage() async throws {
        let session = try await ready()
        let sending = send("more", in: session)
        try await request([], in: session)
        try await accept("t1", in: session)
        _ = await sending.value
        let key = ItemKey(thread: "thread", turn: "t1", item: "x")
        client.emit(.message(key, text: "```sh\nold\n```\n", final: false))
        try await waitFor { (try? self.block("old", in: session)) != nil }
        let old = try block("old", in: session)
        session.run(old)
        XCTAssertTrue(session.detachedRuns(of: try XCTUnwrap(session.messages.last)).isEmpty)
        client.emit(.message(key, text: "```sh\nnew\n```", final: true))
        try await waitFor { (try? self.block("new", in: session)) != nil }
        let message = try XCTUnwrap(session.messages.last)
        XCTAssertEqual(message.id, old.id.message)
        XCTAssertEqual(session.detachedRuns(of: message).map(\.block), [old])
        XCTAssertTrue(session.detachedRuns(of: session.messages[0]).isEmpty)
        await session.close()
    }

    func testAnUnfinishedResponseEndsWithItsTurnOrConnection() async throws {
        for disconnects in [false, true] {
            queue = ClientQueue()
            let session = try await ready()
            let sending = send("more", in: session)
            try await request([], in: session)
            try await accept("t1", in: session)
            _ = await sending.value
            client.emit(.message(ItemKey(thread: "thread", turn: "t1", item: "x"), text: "```sh\nlast\n```", final: false))
            try await waitFor { session.messages.last?.text.contains("last") == true }
            XCTAssertNil(try? block("last", in: session))
            if disconnects { client.finish(throwing: CodexFailure.disconnected) } else { complete("t1") }
            try await waitFor { (try? self.block("last", in: session)) != nil }
            await session.close()
        }
    }
}
