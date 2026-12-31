import XCTest
@testable import Quetzal

@MainActor
final class ChatSessionEventTests: XCTestCase {
    private var events: [SessionEvent] = []

    private let failedByDisconnect = SessionEvent.responseFinished(.failed, error: CodexFailure.disconnected.message)

    override func setUp() async throws { events = [] }

    // MARK: Responses

    func testEachResponseFinishesOnceWithItsStatusAndReason() async throws {
        let approvals = try await recorded()
        let cases: [(status: String, reported: String?, error: String?, expected: SessionEvent)] = [
            ("completed", nil, nil, .responseFinished(.completed, error: nil)),
            ("completed", "Retrying", nil, .responseFinished(.completed, error: nil)),
            ("failed", "Retrying", "Sign in again", .responseFinished(.failed, error: "Sign in again")),
            ("failed", "Overloaded", nil, .responseFinished(.failed, error: "Overloaded")),
            ("failed", nil, nil, .responseFinished(.failed, error: nil)),
            ("interrupted", "Retrying", "Stopped", .responseFinished(.interrupted, error: nil))
        ]
        for (index, response) in cases.enumerated() {
            let turn = "t\(index)"
            try await approvals.respond(turn)
            if let reported = response.reported {
                approvals.client.emit(.error(thread: "thread", turn: turn, message: reported, retrying: true))
            }
            for _ in 0..<2 { try await approvals.complete(turn, response.status, error: response.error) }
            XCTAssertEqual(approvals.session.phase, .ready)
            XCTAssertEqual(events, cases[...index].map(\.expected))
        }
        await approvals.session.close()
    }

    func testTheEndOfAnotherTurnDoesntFinishTheResponse() async throws {
        let approvals = try await recorded()
        try await approvals.respond("turn")
        try await approvals.complete("other")
        XCTAssertEqual(events, [])
        XCTAssertEqual(approvals.session.phase, .running)
        try await approvals.complete("turn")
        XCTAssertEqual(events, [.responseFinished(.completed, error: nil)])
        await approvals.session.close()
    }

    func testAResponseToResultsFinishesToo() async throws {
        let queue = ClientQueue(), command = FakeTerminalConnection()
        let session = ChatSession(namer: .fallbackOnly, connect: queue.connect, makeCommand: { _ in command })
        let starting = Task {
            await session.start(worktree: URL(fileURLWithPath: "/temporary/work", isDirectory: true),
                                settings: ModelSettings(model: nil, effort: nil), executable: URL(fileURLWithPath: "/usr/bin/false"))
        }
        try await waitFor { queue.last != nil }
        let client = queue.clients[0]
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        session.reportEvents { self.events.append($0) }

        let sending = Task { await session.send("go") }
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("t1"))
        _ = await sending.value
        client.emit(.message(ItemKey(thread: "thread", turn: "t1", item: "a"), text: "```sh\nls\n```", final: true))
        client.emit(.completed(thread: "thread", turn: "t1", status: "completed", error: nil))
        try await waitFor { session.phase == .ready }
        guard case .command(let block)? = session.messages.last?.content?.segments.first else {
            return XCTFail("The response must have a command.")
        }
        session.run(block)
        command.end(.status(0))
        try await waitFor { await client.sentTexts.count == 2 }
        XCTAssertEqual(events, [.responseFinished(.completed, error: nil)])
        await client.resumeTurn(.success("t2"))
        try await waitFor { session.phase == .running }
        client.emit(.completed(thread: "thread", turn: "t2", status: "completed", error: nil))
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(events, Array(repeating: .responseFinished(.completed, error: nil), count: 2))
        await session.close()
    }

    // MARK: Before the response starts

    func testADisconnectBeforeTheResponseOnlyClosesTheSession() async throws {
        let approvals = try await recorded()
        let sending = try await approvals.send()
        try await approvals.disconnect()
        await approvals.client.resumeTurn(.success("turn"))
        let accepted = await sending.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(events, [.closed(.disconnected)])
        await approvals.session.close()
    }

    func testClosingBeforeTheResponseOnlyClosesTheSession() async throws {
        let approvals = try await recorded()
        let sending = try await approvals.send()
        await approvals.session.closeKeepingRecord()
        _ = await sending.value
        XCTAssertEqual(events, [.closed(.closed)])
    }

    func testARejectedMessageHasNoEvents() async throws {
        let approvals = try await recorded()
        let sending = try await approvals.send()
        await approvals.client.resumeTurn(.failure(CodexFailure("Invalid effort")))
        let accepted = await sending.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(approvals.session.draft, "question")
        XCTAssertEqual(approvals.session.phase, .ready)
        XCTAssertEqual(events, [])
        await approvals.session.close()
    }

    func testAResponseThatEndsBeforeItsStartReplyFinishesOnce() async throws {
        let approvals = try await recorded()
        let sending = try await approvals.send()
        try await approvals.complete("turn")
        XCTAssertEqual(approvals.session.phase, .ready)
        await approvals.client.resumeTurn(.success("turn"))
        let accepted = await sending.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(approvals.session.phase, .ready)
        XCTAssertEqual(events, [.responseFinished(.completed, error: nil)])
        await approvals.session.close()
    }

    func testAStartedResponseFailsWithTheConnectionAlsoWhenTheMessageReturnsToTheDraft() async throws {
        let approvals = try await recorded()
        let sending = try await approvals.send()
        approvals.client.emit(.started(thread: "thread", turn: "turn"))
        try await waitFor { approvals.session.phase == .running }
        try await approvals.disconnect()
        await approvals.client.resumeTurn(.failure(CodexFailure.disconnected))
        let accepted = await sending.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(approvals.session.draft, "question")
        XCTAssertEqual(events, [failedByDisconnect, .closed(.disconnected)])
        await approvals.session.close()
    }

    // MARK: Closing

    func testADisconnectFailsTheResponseAndThenClosesTheSession() async throws {
        for (isResponding, expected) in [(true, [failedByDisconnect, .closed(.disconnected)]), (false, [.closed(.disconnected)])] {
            let approvals = try await recorded()
            if isResponding { try await approvals.respond("turn") }
            try await approvals.disconnect()
            XCTAssertEqual(events, expected)
            await approvals.session.close()
        }
    }

    func testCloseSessionInterruptsTheResponseAndThenClosesTheSession() async throws {
        for (isResponding, expected) in [(true, [SessionEvent.responseFinished(.interrupted, error: nil), .closed(.closed)]),
                                         (false, [.closed(.closed)])] {
            let approvals = try await recorded()
            if isResponding { try await approvals.respond("turn") }
            await approvals.session.closeKeepingRecord()
            XCTAssertEqual(events, expected)
        }
    }

    func testASessionClosesOncePerConnection() async throws {
        let approvals = try await recorded()
        let session = approvals.session
        try await approvals.disconnect()
        var expected = [SessionEvent.closed(.disconnected)]
        XCTAssertEqual(events, expected)

        try await failToResume(approvals)
        XCTAssertEqual(session.phase, .disconnected)
        await session.closeKeepingRecord()
        XCTAssertEqual(session.phase, .closed)
        try await failToResume(approvals)
        XCTAssertEqual(session.phase, .closed)
        let sending = try await beginResuming(approvals)
        await session.closeKeepingRecord()
        _ = await sending.value
        XCTAssertEqual(events, expected)

        try await approvals.resume()
        try await approvals.complete("turn")
        try await approvals.disconnect()
        expected += [.responseFinished(.completed, error: nil), .closed(.disconnected)]
        XCTAssertEqual(events, expected)

        try await approvals.resume()
        await session.closeKeepingRecord()
        expected += [.responseFinished(.interrupted, error: nil), .closed(.closed)]
        XCTAssertEqual(events, expected)
    }

    func testStoppingOnlyTheCommandsOfAClosedSessionHasNoEvents() async throws {
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread", worktree: "/temporary/work", name: "Name")
        let command = FakeTerminalConnection()
        let session = ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                                  readHistory: { _, _, _ in [.agent("```sh\nls\n```")] }, makeCommand: { _ in command })
        session.reportEvents { self.events.append($0) }
        session.loadHistoryIfNeeded()
        try await waitFor { session.history == .live }
        guard case .command(let block)? = session.messages.first?.content?.segments.first else {
            return XCTFail("The history must have a command.")
        }
        session.run(block)
        XCTAssertTrue(session.isActive)
        await session.closeKeepingRecord()
        XCTAssertTrue(command.isClosed)
        XCTAssertEqual(events, [])
    }

    // MARK: Approvals

    func testAnApprovalWaitsAgainOnlyWhenItsDetailsChange() async throws {
        let approvals = try await recorded()
        var expected: [SessionEvent] = []
        func emit(_ request: ApprovalRequest, isUpdate: Bool?, line: UInt = #line) async throws {
            try await approvals.emit(request)
            if let isUpdate {
                let snapshot = try XCTUnwrap(approvals.session.approvalSnapshots.first { $0.request == request }, line: line)
                expected.append(.approvalWaiting(snapshot, isUpdate: isUpdate))
            }
            XCTAssertEqual(events, expected, line: line)
        }
        try await emit(ApprovalSession.request("ls"), isUpdate: false)
        try await emit(ApprovalSession.request("ls"), isUpdate: nil)
        try await emit(ApprovalSession.request("rm"), isUpdate: true)
        try await emit(ApprovalSession.request("pwd", id: "b", item: "other"), isUpdate: false)
        // Another item uses the same request ID.
        try await emit(ApprovalSession.request("rm", item: "next"), isUpdate: false)
        try await approvals.withdraw(ApprovalSession.request("rm", item: "next"))
        try await emit(ApprovalSession.request("rm", item: "next"), isUpdate: false)
        await approvals.session.close()
    }

    // MARK: Helpers

    /// A ready session whose events are recorded from now on.
    private func recorded() async throws -> ApprovalSession {
        let approvals = try await ApprovalSession()
        events = []
        approvals.session.reportEvents { self.events.append($0) }
        return approvals
    }

    /// Returns while the CLI is resuming the conversation.
    private func beginResuming(_ approvals: ApprovalSession) async throws -> Task<Bool, Never> {
        let session = approvals.session, count = approvals.clients.count + 1
        let sending = Task { await session.send("question") }
        try await waitFor { approvals.clients.count == count }
        _ = await approvals.client.waitForStart()
        XCTAssertEqual(session.phase, .resuming)
        return sending
    }

    private func failToResume(_ approvals: ApprovalSession) async throws {
        let sending = try await beginResuming(approvals)
        await approvals.client.resumeStart(.failure(CodexFailure("No such thread")))
        let accepted = await sending.value
        XCTAssertFalse(accepted)
    }

    private func waitFor(line: UInt = #line, _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for the session (line \(line)).") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
