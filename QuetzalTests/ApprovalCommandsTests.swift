import XCTest
@testable import Quetzal

@MainActor
final class ApprovalCommandsTests: XCTestCase {
    private typealias Answer = ControlledAgentClient.Answer
    private let changed = "Approval details changed. Review the updated request."
    private var registry: CommandRegistry!

    override func setUp() async throws {
        registry = CommandRegistry()
        try registry.registerBuiltIns(CommandContribution(commands: AppDelegate.builtInCommands(plugins: nil)))
    }

    private func waitFor(line: UInt = #line, _ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out.", line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func invoke<Arguments: Sendable>(_ id: CommandID, _ arguments: Arguments, in session: ChatSession) -> CommandStart {
        registry.invoke(CommandInvocation(id: id, arguments: arguments), in: CommandScene(.application),
                        conversation: .captured(CommandConversation(session)))
    }

    // MARK: Snapshots

    func testASnapshotStaysTheSameWhileTheDetailsDo() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        let request = ApprovalSession.request("ls")
        try await approvals.emit(request)
        let snapshot = try XCTUnwrap(session.approvalSnapshots.first)
        XCTAssertEqual(snapshot.request, request)
        try await approvals.emit(request)
        XCTAssertEqual(session.approvalSnapshots, [snapshot], "The same details again")
        let other = ApprovalSession.request("pwd", id: "b", item: "other")
        try await approvals.emit(other)
        XCTAssertEqual(session.approvalSnapshots.first, snapshot, "Another approval")
        XCTAssertEqual(session.approvalSnapshots.map(\.request), [request, other])
        XCTAssertNotEqual(session.approvalSnapshots[1].id, snapshot.id)
        XCTAssertNotEqual(session.approvalSnapshots[1].approval, snapshot.approval)
        try await approvals.withdraw(other)
        XCTAssertEqual(session.approvalSnapshots, [snapshot])
        await session.close()
        XCTAssertEqual(session.approvalSnapshots, [])
    }

    func testEveryChangeOfTheDetailsHasANewSnapshotOfTheSameApproval() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        var snapshots: [ApprovalSnapshot] = []
        // Lua can't tell null from a missing field, nor an empty list from an empty table.
        let parameters: [JSON] = [.object(["command": .string("ls")]), .object(["command": .string("rm")]),
                                  .object(["command": .string("ls")]), .object(["command": .string("ls"), "x": .null]),
                                  .object(["command": .string("ls"), "x": .array([])]),
                                  .object(["command": .string("ls"), "x": .object([:])])]
        for params in parameters {
            try await approvals.emit(ApprovalRequest(id: .string("a"), kind: .command, key: ApprovalSession.request().key, params: params))
            XCTAssertEqual(session.approvalSnapshots.count, 1)
            snapshots += session.approvalSnapshots
        }
        XCTAssertEqual(snapshots.map(\.request.params), parameters)
        XCTAssertEqual(Set(snapshots.map(\.id)).count, parameters.count, "Also when the details change back")
        XCTAssertEqual(Set(snapshots.map(\.approval)).count, 1)

        // A request ID that another item uses.
        try await approvals.emit(ApprovalSession.request("ls", item: "other"))
        XCTAssertNotEqual(session.approvalSnapshots.first?.approval, snapshots[0].approval)
        await session.close()
    }

    func testTheSameRequestIsAnotherApprovalAfterItEndedOrOnAnotherConnection() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        let request = ApprovalSession.request()
        try await approvals.emit(request)
        var snapshots = session.approvalSnapshots
        try await approvals.withdraw(request)
        try await approvals.emit(request)
        snapshots += session.approvalSnapshots
        try await approvals.disconnect()
        XCTAssertEqual(session.approvalSnapshots, [])
        try await approvals.resume()
        try await approvals.emit(request)
        snapshots += session.approvalSnapshots
        XCTAssertEqual(snapshots.map(\.request), [request, request, request])
        XCTAssertEqual(Set(snapshots.map(\.id)).count, 3)
        XCTAssertEqual(Set(snapshots.map(\.approval)).count, 3)
        await session.close()
    }

    // MARK: Commands

    func testTheListHasWhatAPluginNeedsToDecide() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        XCTAssertEqual(invoke(ApprovalCommands.listID, NoArguments(), in: session), .performed(.array([])))
        let params: JSON = .object(["command": .string("swift test"), "cwd": .string("/work"), "reason": .null, "list": .array([])])
        let command = ApprovalRequest(id: .integer(1), kind: .command, key: ApprovalSession.request().key, params: params)
        let move = try XCTUnwrap(FileChange(path: "a", kind: .object(["type": .string("update"), "move_path": .string("b")])))
        let add = try XCTUnwrap(FileChange(path: "c", kind: .object(["type": .string("add")])))
        let files = ApprovalRequest(id: .integer(2), kind: .file, key: ApprovalSession.request(item: "files").key, params: .object([:]),
                                    changes: [move, add])
        let incomplete = ApprovalSession.request(nil, id: "c", item: "incomplete")
        try await approvals.emit(command, files, incomplete)
        guard case .performed(.array(let list)) = invoke(ApprovalCommands.listID, NoArguments(), in: session) else {
            return XCTFail("No list")
        }
        XCTAssertEqual(list.map { $0["snapshot"].text }, session.approvalSnapshots.map(\.id.uuidString))
        XCTAssertEqual(list.map { $0["approval"].text }, session.approvalSnapshots.map(\.approval.uuidString))
        XCTAssertEqual(list.map { $0["title"] }, [.string("Run command"), .string("Change files"), .string("Run command")])
        XCTAssertEqual(list[0]["details"], .array([.string("swift test"), .string("Working directory: /work")]))
        XCTAssertEqual(list.map { $0["canAllow"] }, [.bool(true), .bool(true), .bool(false)])
        XCTAssertEqual(list[0]["kind"], .string("item/commandExecution/requestApproval"))
        XCTAssertEqual(list[0]["parameters"], params)
        XCTAssertEqual(list[0]["changes"], .array([]))
        XCTAssertEqual(list[1]["changes"], .array([
            .object(["path": .string("a"), "operation": .string("update"), "destination": .string("b")]),
            .object(["path": .string("c"), "operation": .string("add"), "destination": .null])
        ]))
        await session.close()
    }

    func testTheListHasEveryDetailOfAToolRequest() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        let content = (1...2_000).map { "line \($0)\n" }.joined()
        let request = ApprovalRequest(id: .string("a"), kind: .tool, key: ApprovalSession.request().key, params: .object([
            "tool_name": .string("Write"), "input": .object(["file_path": .string("/work/a"), "content": .string(content)])
        ]))
        try await approvals.emit(request)
        guard case .performed(.array(let list)) = invoke(ApprovalCommands.listID, NoArguments(), in: session) else {
            return XCTFail("No list")
        }
        XCTAssertEqual(list.map { $0["details"] }, [.array(request.details.map(JSON.string))])
        XCTAssertEqual(list[0]["details"].elements?.first, .string("/work/a"))
        XCTAssertTrue(request.details[1].hasSuffix("\n    line 2000\n    "))
        await session.close()
    }

    func testTheListHasInvisibleCharactersAsSent() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        let request = ApprovalSession.request("rm a\u{202E}txt.b")
        try await approvals.emit(request)
        guard case .performed(.array(let list)) = invoke(ApprovalCommands.listID, NoArguments(), in: session) else {
            return XCTFail("No list")
        }
        XCTAssertEqual(list.map { $0["details"] }, [.array([.string("rm a\u{202E}txt.b")])])
        XCTAssertEqual(list.map { $0["parameters"] }, [request.params])
        await session.close()
    }

    func testAnAnswerWaitsForTheCLI() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        await approvals.client.holdAnswers()
        let request = ApprovalSession.request()
        try await approvals.emit(request)
        let snapshot = session.approvalSnapshots[0]
        guard case .scheduled(let task?) = invoke(ApprovalCommands.allowID, ApprovalCommands.Allow(snapshot: snapshot.id), in: session) else {
            return XCTFail("Allow didn't start.")
        }
        for start in [invoke(ApprovalCommands.allowID, ApprovalCommands.Allow(snapshot: snapshot.id), in: session),
                      invoke(ApprovalCommands.declineID, ApprovalCommands.Decline(approval: snapshot.approval), in: session)] {
            XCTAssertEqual(start, .unavailable(.disabled("The approval is already being answered.")))
        }
        try await waitFor { await approvals.client.answers.count == 1 }
        XCTAssertEqual(session.answering, [request.id])
        XCTAssertEqual(session.approvals, [request])
        await approvals.client.resumeAnswer(.success(()))
        let result = try await task.value
        XCTAssertEqual(result, .null)
        XCTAssertEqual(session.approvals, [])
        XCTAssertEqual(session.answering, [])
        await session.close()
    }

    func testAFailedAnswerSaysWhyWithoutANoticeAndCanBeRepeated() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        await approvals.client.holdAnswers()
        let request = ApprovalSession.request()
        try await approvals.emit(request)
        let allow = ApprovalCommands.Allow(snapshot: session.approvalSnapshots[0].id)
        func start() async throws -> Task<JSON, any Error> {
            let answers = await approvals.client.answers.count
            guard case .scheduled(let task?) = invoke(ApprovalCommands.allowID, allow, in: session) else {
                throw CodexFailure("Allow didn't start.")
            }
            try await waitFor { await approvals.client.answers.count == answers + 1 }
            return task
        }
        let failing = try await start()
        await approvals.client.resumeAnswer(.failure(CodexFailure("Broken pipe")))
        let failure = await failing.result
        XCTAssertThrowsError(try failure.get()) { XCTAssertEqual($0.localizedDescription, "Broken pipe") }
        XCTAssertEqual(session.answering, [])
        XCTAssertNil(session.notice, "Only the card shows it.")

        let withdrawn = try await start()
        try await approvals.withdraw(request)
        await approvals.client.resumeAnswer(.failure(CodexFailure("The request has ended.")))
        let gone = await withdrawn.result
        XCTAssertThrowsError(try gone.get()) { XCTAssertEqual($0 as? CommandUnavailableReason, .staleTarget) }
        await session.close()
    }

    // MARK: The approval card

    func testTheCardAnswersOnceAndWithoutANotice() async throws {
        for allow in [true, false] {
            let approvals = try await ApprovalSession(), session = approvals.session
            let request = ApprovalSession.request()
            try await approvals.emit(request)
            let snapshot = session.approvalSnapshots[0]
            registry.answer(snapshot, allow: allow, in: session)
            registry.answer(snapshot, allow: allow, in: session)
            try await waitFor { session.approvals.isEmpty }
            registry.answer(snapshot, allow: allow, in: session)
            try await Task.sleep(for: .milliseconds(20))
            let answers = await approvals.client.answers
            XCTAssertEqual(answers, [Answer(request: request, allow: allow)])
            XCTAssertNil(session.notice)
            XCTAssertEqual(session.answering, [])
            await session.close()
        }
    }

    func testTheCardAsksForAnotherReviewWhenTheDetailsChanged() async throws {
        let approvals = try await ApprovalSession(), session = approvals.session
        try await approvals.emit(ApprovalSession.request("ls"))
        let reviewed = session.approvalSnapshots[0]
        let update = ApprovalSession.request("rm")
        try await approvals.emit(update)
        registry.answer(reviewed, allow: true, in: session)
        XCTAssertEqual(session.notice, changed)
        XCTAssertEqual(session.approvals, [update])
        XCTAssertEqual(session.answering, [])
        var answers = await approvals.client.answers
        XCTAssertEqual(answers, [])

        registry.answer(session.approvalSnapshots[0], allow: true, in: session)
        try await waitFor { session.approvals.isEmpty }
        answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: update, allow: true)])
        await session.close()
    }

    func testTheCardShowsWhyAnAnswerFailedWhileItsApprovalIsPending() async throws {
        for allow in [true, false] {
            let approvals = try await ApprovalSession(), session = approvals.session
            await approvals.client.holdAnswers()
            let request = ApprovalSession.request()
            try await approvals.emit(request)
            registry.answer(session.approvalSnapshots[0], allow: allow, in: session)
            try await waitFor { await approvals.client.answers.count == 1 }
            await approvals.client.resumeAnswer(.failure(CodexFailure("Broken pipe")))
            try await waitFor { session.notice != nil }
            XCTAssertEqual(session.notice, "Broken pipe")
            XCTAssertEqual(session.approvals, [request])
            XCTAssertEqual(session.answering, [])
            await session.close()
        }
    }

    func testAnAnswerThatOutlivesItsConnectionLeavesTheNextOneAlone() async throws {
        for result in [.success(()), .failure(CodexFailure("Broken pipe"))] as [Result<Void, Error>] {
            let approvals = try await ApprovalSession(), session = approvals.session
            let request = ApprovalSession.request()
            func answer() async throws -> ControlledAgentClient {
                let client = approvals.client
                await client.holdAnswers()
                try await approvals.emit(request)
                registry.answer(session.approvalSnapshots[0], allow: true, in: session)
                try await waitFor { await client.answers.count == 1 }
                return client
            }
            let old = try await answer()
            try await approvals.disconnect()
            try await approvals.resume()
            let new = try await answer()

            await old.resumeAnswer(result)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(session.approvals, [request])
            XCTAssertEqual(session.answering, [request.id])
            XCTAssertNil(session.notice)
            await new.resumeAnswer(.success(()))
            try await waitFor { session.approvals.isEmpty }
            await session.close()
        }
    }
}
