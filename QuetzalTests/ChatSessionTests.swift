import XCTest
@testable import Quetzal

@MainActor
final class ChatSessionTests: XCTestCase {
    private let settings = ModelSettings(model: nil, effort: "high")

    private func waitFor(_ condition: @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for session state.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testStreamCompletionBeforeStartReplyAndFollowUp() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1)
        p = {"threadId":"t","turnId":"1"}
        notify("item/agentMessage/delta",dict(p,itemId="a",delta="first"))
        notify("item/agentMessage/delta",dict(p,itemId="b",delta="second"))
        notify("item/agentMessage/delta",dict(p,itemId="a",delta=" part"))
        notify("item/completed",dict(p,item={"type":"agentMessage","id":"b","text":"second!"}))
        notify("item/completed",dict(p,item={"type":"agentMessage","id":"c","text":"final only"}))
        completed(1)
        time.sleep(.15)
        response(req,{"turn":{"id":"1"}})
        req = turn(2)
        send({"id":req["id"],"error":{"code":-1,"message":"Invalid effort"}})
        req = turn(2)
        response(req,{"turn":{"id":"2"}})
        notify("error",{"threadId":"t","turnId":"2","error":{"message":"Retrying"},"willRetry":True})
        notify("turn/completed",{"threadId":"t","turn":{"id":"2","status":"failed","error":{"message":"Sign in again"}}})
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        XCTAssertEqual(session.phase, .ready)
        let blank = await session.send(" \n")
        XCTAssertFalse(blank)
        XCTAssertTrue(session.messages.isEmpty)
        let accepted = await session.send("1")
        XCTAssertTrue(accepted)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.messages.map(\.text), ["1", "first part", "second!", "final only"])
        let rejected = await session.send("2")
        XCTAssertFalse(rejected)
        XCTAssertEqual(session.draft, "2")
        XCTAssertEqual(session.notice, "Invalid effort")
        XCTAssertTrue(session.canSend)
        await session.send("2")
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.messages.last?.text, "Sign in again")
        await withinDeadline("Close session") { await session.close() }
    }

    func testSelectingCodexModelDuringTurnAppliesItsCompatibleEffortToTheNextRequest() async throws {
        let server = try MockServer(#"""
        start({"model":"gpt-6.2-sol","config":{"model_reasoning_effort":"max"}})
        req = turn(1, model="gpt-6.2-sol", effort="max")
        response(req,{"turn":{"id":"1"}})
        for _ in range(100):
            if os.path.exists("complete"): break
            time.sleep(.03)
        assert os.path.exists("complete")
        completed(1)
        req = turn(2, model="gpt-5.5", effort="medium")
        response(req,{"turn":{"id":"2"}})
        completed(2)
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        let first = ModelSettings(model: "gpt-6.2-sol", effort: "max")
        await session.start(worktree: server.folder, settings: first, executable: server.executable)
        XCTAssertEqual(session.settings, first)
        await session.send("1")
        XCTAssertEqual(session.phase, .running)
        session.updateSettings(session.provider.selectingModel("gpt-5.5", in: session.settings))
        await session.start(worktree: server.folder, settings: first, executable: server.executable, provider: .claudeCode)
        XCTAssertEqual(session.provider, .codex)
        XCTAssertEqual(session.settings, ModelSettings(model: "gpt-5.5", effort: "medium"))
        try Data().write(to: server.folder.appendingPathComponent("complete"))
        try await waitFor { session.phase == .ready }
        await session.send("2")
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.messages.map(\.text), ["1", "2"])
        await session.close()
    }

    func testClaudeLeavesUnsentDraftWhenSettingsVerificationDisconnects() async throws {
        let server = try ClaudeMockServer(#"""
        start(effort="high")
        respond(control("apply_flag_settings", settings={"effortLevel":"low"}))
        confirmed(effort="medium")
        assert sys.stdin.readline() == ""
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        XCTAssertEqual(session.phase, .ready)
        session.updateSettings(ModelSettings(model: nil, effort: "low"))
        await session.send("not submitted")
        try await waitFor { session.phase == .disconnected }
        XCTAssertEqual(session.draft, "not submitted")
        XCTAssertEqual(session.messages.map(\.author), [.status])
        XCTAssertTrue(session.messages.first?.text.contains("reported effort medium") == true)
        XCTAssertTrue(session.canEditSettings)
        XCTAssertTrue(session.notice?.contains("reported effort medium") == true)
        await session.close()
    }

    func testInterruptBeforeStartReplyAndFailedInterruptAfterCompletion() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1)
        p = {"threadId":"t","turnId":"1","itemId":"file"}
        send({"id":1,"method":"item/fileChange/requestApproval","params":p})
        interrupt = read()
        assert interrupt["method"] == "turn/interrupt"
        completed(1,"interrupted")
        response(req,{"turn":{"id":"1"}})
        send({"id":interrupt["id"],"error":{"code":-1,"message":"Already completed"}})
        req = turn(2)
        response(req,{"turn":{"id":"2"}})
        completed(2)
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        let send = Task { await session.send("1") }
        try await waitFor { session.approvals.count == 1 }
        XCTAssertFalse(session.approvals[0].canAllow)
        XCTAssertTrue(session.canInterrupt)
        await session.send("spurious")
        await session.interrupt()
        _ = await send.value
        XCTAssertEqual(session.phase, .ready)
        XCTAssertNil(session.notice)
        XCTAssertTrue(session.approvals.isEmpty)
        XCTAssertEqual(session.messages.map(\.text), ["1", "Turn interrupted."])
        await session.send("2")
        try await waitFor { session.phase == .ready }
        await withinDeadline("Close session") { await session.close() }
    }

    func testDisconnectPreservesHistoryAndOtherWindow() async throws {
        let firstServer = try MockServer(#"""
        start()
        req = turn(1)
        response(req,{"turn":{"id":"1"}})
        notify("item/completed",{"threadId":"t","turnId":"1","item":{"id":"a","type":"agentMessage","text":"answer"}})
        send({"id":1,"method":"item/commandExecution/requestApproval","params":{"threadId":"t","turnId":"1","itemId":"cmd","command":"true"}})
        print("bad json", flush=True)
        """#)
        let secondServer = try MockServer("start()\ntime.sleep(60)")
        defer {
            try? firstServer.remove()
            try? secondServer.remove()
        }
        let first = ChatSession(namer: .fallbackOnly), second = ChatSession(namer: .fallbackOnly)
        await first.start(worktree: firstServer.folder, settings: settings, executable: firstServer.executable)
        await second.start(worktree: secondServer.folder, settings: settings, executable: secondServer.executable)
        await first.send("1")
        try await waitFor { first.phase == .disconnected }
        XCTAssertEqual(first.messages.map(\.text), ["1", "answer", CodexFailure.malformed.message])
        XCTAssertTrue(first.approvals.isEmpty)
        await withinDeadline("Close session") { await first.close() }
        XCTAssertEqual(first.phase, .setup)
        XCTAssertEqual(second.phase, .ready)
        await withinDeadline("Close session") { await second.close() }
    }

    func testClosingDuringStartupReapsChildAndAllowsFreshSession() async throws {
        let server = try MockServer("""
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open("pid.tmp", "w") as marker:
            marker.write(str(os.getpid()))
        os.rename("pid.tmp", "pid")
        read()
        time.sleep(60)
        """)
        let next = try MockServer("start()\ntime.sleep(60)")
        defer { try? server.remove(); try? next.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        let starting = Task { await session.start(worktree: server.folder, settings: settings, executable: server.executable) }
        let pidFile = server.folder.appendingPathComponent("pid")
        try await waitFor { FileManager.default.fileExists(atPath: pidFile.path) }
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        await withinDeadline("Close session") { await session.close() }
        await session.start(worktree: next.folder, settings: settings, executable: next.executable)
        await starting.value
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.worktree, next.folder)
        await withinDeadline("Close session") { await session.close() }
    }

    func testClosingImmediatelyReturnsToSetupBeforeTheChildIsReaped() async throws {
        let server = try MockServer("""
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        with open("pid.tmp", "w") as marker:
            marker.write(str(os.getpid()))
        os.rename("pid.tmp", "pid")
        read()
        time.sleep(60)
        """)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        let starting = Task { await session.start(worktree: server.folder, settings: settings, executable: server.executable) }
        let pidFile = server.folder.appendingPathComponent("pid")
        try await waitFor { FileManager.default.fileExists(atPath: pidFile.path) }
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        let closing = session.closeImmediately()
        XCTAssertEqual(session.phase, .setup)
        XCTAssertNil(session.notice)
        XCTAssertNil(session.worktree)
        XCTAssertTrue(session.messages.isEmpty)
        await withinDeadline("Close session") { await closing.value }
        await starting.value
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertEqual(session.phase, .setup)
    }

    func testClosingWhileWaitingForTurnStartRejectsTheRequest() async throws {
        let server = try MockServer("start()\nreq = turn(1)\ntime.sleep(60)")
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        let sending = Task { await session.send("1") }
        try await waitFor { session.phase == .sending }
        let closing = session.closeImmediately()
        XCTAssertEqual(session.phase, .setup)
        XCTAssertTrue(session.messages.isEmpty)
        XCTAssertEqual(session.draft, "")
        let accepted = await sending.value
        XCTAssertFalse(accepted)
        XCTAssertEqual(session.phase, .setup)
        XCTAssertNil(session.notice)
        await withinDeadline("Close session") { await closing.value }
    }

    func testRequestAcceptedJustBeforeDisconnectCountsAsStarted() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1)
        response(req,{"turn":{"id":"1"}})
        print("bad json", flush=True)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        let accepted = await session.send("1")
        XCTAssertTrue(accepted)
        try await waitFor { session.phase == .disconnected }
        XCTAssertEqual(session.messages.map(\.text), ["1", CodexFailure.malformed.message])
        await withinDeadline("Close session") { await session.close() }
    }

    func testDisconnectBeforeTurnStartReplyStillAcceptsTheRequest() async throws {
        let client = ControlledAgentClient()
        let session = ChatSession(namer: .fallbackOnly) { _, _ in client }
        let starting = Task { await session.start(worktree: URL(fileURLWithPath: "/temporary"), settings: settings,
                                                  executable: URL(fileURLWithPath: "/usr/bin/false")) }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        let sending = Task { await session.send("1") }
        _ = await client.waitForTurn()
        client.finish(throwing: CodexFailure.disconnected)
        try await waitFor { session.phase == .disconnected }
        await client.resumeTurn(.success("turn"))
        let accepted = await sending.value
        XCTAssertTrue(accepted)
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertEqual(session.messages.map(\.text), ["1", CodexFailure.disconnected.message])
        XCTAssertNil(session.notice)
        await session.close()
    }

    func testClaudeSessionStreamsApprovesInterruptsAndFollowsUp() async throws {
        let server = try ClaudeMockServer(#"""
        start(effort="high")
        user(1)
        send(begin("m"))
        send(block(0))
        send(delta(0,"Hel"))
        time.sleep(.1)
        send(delta(0,"lo"))
        send(ask("a","Bash",{"command":"ls"}))
        r = read()
        assert r["response"]["response"]["behavior"] == "allow", r
        send(assistant("m","Hello!"))
        send(result())
        user(2)
        send(ask("b","Write",{"file_path":"/x"}))
        r = read()
        assert r["type"] == "control_request" and r["request"] == {"subtype":"interrupt"}, r
        burst({"type":"control_response","response":{"subtype":"success","request_id":r["request_id"],"response":{}}},
            cancel("b"), result("error_during_execution"))
        user(3)
        send(assistant("m3","Again"))
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.provider, .claudeCode)
        await session.send("1")
        try await waitFor { session.messages.last?.text == "Hel" }
        try await waitFor { session.approvals.count == 1 }
        XCTAssertEqual(session.messages.map(\.text), ["1", "Hello"])
        XCTAssertEqual(session.messages.map(\.author), [.user, .claude])
        let request = session.approvals[0]
        XCTAssertEqual(request.title, "Run command")
        try await session.answer(request, allow: true).value
        XCTAssertTrue(session.approvals.isEmpty)
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(session.messages.map(\.text), ["1", "Hello!"])
        await session.send("2")
        try await waitFor { session.approvals.count == 1 }
        XCTAssertTrue(session.canInterrupt)
        await session.interrupt()
        try await waitFor { session.phase == .ready }
        XCTAssertTrue(session.approvals.isEmpty)
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.messages.map(\.text), ["1", "Hello!", "2", "Turn interrupted."])
        await session.send("3")
        try await waitFor { session.phase == .ready && session.messages.last?.text == "Again" }
        await withinDeadline("Close session") { await session.close() }
        XCTAssertEqual(session.phase, .setup)
    }

    func testClaudeOutOfTurnApprovalClearsOnCompletion() async throws {
        let server = try ClaudeMockServer(#"""
        start(effort="high")
        time.sleep(.3)
        send(ask("early","Bash",{"command":"ls"}))
        user(1)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        try await waitFor { session.approvals.count == 1 }
        XCTAssertEqual(session.approvals[0].key.turn, "")
        await session.send("1")
        try await waitFor { session.phase == .ready && session.approvals.isEmpty }
        await withinDeadline("Close session") { await session.close() }
    }

    func testClaudeStartupFailureShowsReason() async throws {
        let server = try ClaudeMockServer(#"""
        sys.stderr.write("error: option '--effort <level>' argument 'xhigh' is invalid.\n")
        sys.exit(1)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        XCTAssertEqual(session.phase, .disconnected)
        XCTAssertEqual(session.notice, "Claude Code exited: error: option '--effort <level>' argument 'xhigh' is invalid.")
        await withinDeadline("Close session") { await session.close() }
    }

    func testClaudeExitMidSessionKeepsHistory() async throws {
        let server = try ClaudeMockServer(#"""
        start(effort="high")
        user(1)
        send(assistant("m","answer"))
        send(result())
        user(2)
        send(ask("a","Bash",{"command":"ls"}))
        time.sleep(.3)
        sys.stderr.write("API connection lost\n")
        sys.exit(1)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        await session.send("1")
        try await waitFor { session.phase == .ready }
        await session.send("2")
        try await waitFor { session.phase == .disconnected }
        XCTAssertEqual(session.messages.map(\.text), ["1", "answer", "2", "Claude Code exited: API connection lost"])
        XCTAssertNil(session.notice)
        XCTAssertTrue(session.approvals.isEmpty)
        await withinDeadline("Close session") { await session.close() }
    }

    func testClaudeCloseWhileApprovalPendingReapsChild() async throws {
        let server = try ClaudeMockServer(#"""
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
        start(effort="high")
        with open("pid.tmp", "w") as marker:
            marker.write(str(os.getpid()))
        os.rename("pid.tmp", "pid")
        user(1)
        send(ask("a","Bash",{"command":"ls"}))
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        await session.send("1")
        try await waitFor { session.approvals.count == 1 }
        let pidFile = server.folder.appendingPathComponent("pid")
        let pid = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        await withinDeadline("Close session") { await session.close() }
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
        XCTAssertEqual(session.phase, .setup)
    }

    func testClaudeIgnoredProjectSettingsNotice() async throws {
        let notice = "Project settings in this folder are not applied, except permission deny and ask rules: .claude/settings.json, .mcp.json."
        for (settingsFile, expected) in [(#"{"hooks":{}}"#, [notice]), ("{bad", [notice + " Could not read: .claude/settings.json."]), (nil, [])] {
            let server = try ClaudeMockServer("start(effort=\"high\")\nwait()")
            defer { try? server.remove() }
            if let settingsFile {
                try FileManager.default.createDirectory(at: server.folder.appendingPathComponent(".claude"), withIntermediateDirectories: true)
                try Data(settingsFile.utf8).write(to: server.folder.appendingPathComponent(".claude/settings.json"))
                try Data("{}".utf8).write(to: server.folder.appendingPathComponent(".mcp.json"))
            }
            let session = ChatSession(namer: .fallbackOnly)
            await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode,
                                notices: ["First notice.", "Second notice."])
            XCTAssertEqual(session.phase, .ready)
            XCTAssertEqual(session.messages.map(\.text), ["First notice.", "Second notice."] + expected)
            XCTAssertTrue(session.messages.allSatisfy { $0.author == .status })
            await withinDeadline("Close session") { await session.close() }
        }
        let codex = try MockServer("start()\ntime.sleep(60)")
        defer { try? codex.remove() }
        try FileManager.default.createDirectory(at: codex.folder.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: codex.folder.appendingPathComponent(".claude/settings.json"))
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: codex.folder, settings: settings, executable: codex.executable)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertTrue(session.messages.isEmpty)
        await withinDeadline("Close session") { await session.close() }
    }

    /// A session ready for a message, and the client it runs on.
    private func controlled(_ provider: Provider = .claudeCode, permissionMode: String? = nil) async -> (ChatSession, ControlledAgentClient) {
        let queue = ClientQueue(), client: ControlledAgentClient
        let session = ChatSession(namer: .fallbackOnly, connect: queue.connect)
        let settings = ModelSettings(model: "opus", effort: "high", permissionMode: permissionMode)
        let starting = Task {
            await session.start(worktree: URL(fileURLWithPath: "/temporary/work", isDirectory: true), settings: settings,
                                executable: URL(fileURLWithPath: "/usr/bin/false"), provider: provider)
        }
        while queue.clients.isEmpty { await Task.yield() }
        client = queue.clients[0]
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        return (session, client)
    }

    // MARK: Thinking and tool calls

    private func key(_ item: String, turn: String = "1", thread: String = "thread") -> ItemKey {
        ItemKey(thread: thread, turn: turn, item: item)
    }

    private func call(_ command: String, _ status: ToolCall.Status = .running, result: String = "") -> ToolCall {
        var call = ToolCall(name: "Bash", arguments: .object(["command": .string(command)]), worktree: nil)
        call.status = status
        call.result = ToolText(endOf: result)
        return call
    }

    /// A session that runs turn 1.
    private func running(_ provider: Provider = .claudeCode) async -> (ChatSession, ControlledAgentClient) {
        let (session, client) = await controlled(provider)
        let sending = Task { await session.send("Hi") }
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("1"))
        _ = await sending.value
        return (session, client)
    }

    /// The rows after the user's message, such as "thinking text", "ls running", or a message's text.
    private func rows(_ session: ChatSession) -> [String] {
        session.messages.dropFirst().map { message in
            switch message.activity {
            case .thinking(let isComplete): "thinking\(isComplete ? "" : "…") \(message.text)"
            case .tool(let call): "\(call.summary) \(call.status)"
            case nil: message.text
            }
        }
    }

    private func toolStatuses(_ session: ChatSession) -> [ToolCall.Status] {
        session.messages.compactMap { if case .tool(let call) = $0.activity { call.status } else { nil } }
    }

    func testActivityKeepsTheOrderItArrivedIn() async throws {
        let (session, client) = await running()
        client.emit(.thinking(key("t"), text: "Let", final: false))
        client.emit(.thinking(key("t"), text: "Let me", final: false))
        client.emit(.tool(key("a"), call("ls")))
        client.emit(.message(key("m"), text: "Hel", final: false))
        client.emit(.tool(key("b"), call("pwd")))
        try await waitFor { session.messages.count == 5 }
        XCTAssertEqual(rows(session), ["thinking… Let me", "ls running", "Hel", "pwd running"])

        client.emit(.tool(key("a"), call("ls", .finished, result: "a.txt")))
        client.emit(.thinking(key("t"), text: "Let me see.", final: true))
        client.emit(.thinking(key("t"), text: "late", final: false))
        client.emit(.message(key("m"), text: "lo", final: false))
        client.emit(.tool(key("b"), call("pwd", .declined)))
        try await waitFor { self.toolStatuses(session) == [.finished, .declined] }
        XCTAssertEqual(rows(session), ["thinking Let me see.", "ls finished", "Hello", "pwd declined"])
        await session.close()
    }

    func testCommandsRunOnlyFromReplies() async throws {
        let client = ControlledAgentClient(), connection = FakeTerminalConnection()
        let session = ChatSession(namer: .fallbackOnly, connect: { _, _ in client }, makeCommand: { _ in connection })
        let starting = Task {
            await session.start(worktree: URL(fileURLWithPath: "/temporary/work"), settings: settings,
                                executable: URL(fileURLWithPath: "/usr/bin/false"), title: "Name")
        }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        client.emit(.thinking(key("t"), text: "```sh\nls\n```", final: true))
        client.emit(.tool(key("a"), call("```sh\nls\n```", .finished)))
        client.emit(.message(key("m"), text: "```sh\nls\n```", final: true))
        client.emit(.completed(thread: "thread", turn: "1", status: "completed", error: nil))
        try await waitFor { session.phase == .ready && session.messages.count == 3 }
        XCTAssertNil(session.messages[0].content)
        XCTAssertNil(session.messages[1].content)
        guard case .command(let block)? = session.messages[2].content?.segments.first else { return XCTFail("No command") }
        session.run(block)
        XCTAssertEqual(session.commands[block.id]?.state, .running)
        await session.close()
    }

    func testNoActivityStaysRunningAfterTheTurnEnds() async throws {
        let ends: [(status: String, tool: String, notice: [String])] = [
            ("completed", "finished", []), ("interrupted", "stopped", ["Turn interrupted."]), ("failed", "stopped", ["Turn failed."])
        ]
        for (status, tool, notice) in ends {
            let (session, client) = await running()
            client.emit(.thinking(key("t"), text: "Let me", final: false))
            client.emit(.tool(key("a"), call("ls")))
            client.emit(.tool(key("b"), call("pwd", .failed)))
            client.emit(.completed(thread: "thread", turn: "1", status: status, error: nil))
            try await waitFor { session.phase == .ready }
            let expected = ["thinking Let me", "ls \(tool)", "pwd failed"] + notice
            XCTAssertEqual(rows(session), expected)

            client.emit(.thinking(key("t"), text: "late", final: true))
            client.emit(.tool(key("a"), call("ls", .failed)))
            client.emit(.tool(key("c"), call("late")))
            client.emit(.permissionMode("plan"))
            try await waitFor { session.settings.permissionMode == "plan" }
            XCTAssertEqual(rows(session), expected)
            XCTAssertEqual(session.phase, .ready)
            await session.close()
        }
    }

    func testNoActivityStaysRunningAfterADisconnectOrCloseSession() async throws {
        for closes in [false, true] {
            let (session, client) = await running()
            client.emit(.thinking(key("t"), text: "Let me", final: false))
            client.emit(.tool(key("a"), call("ls")))
            try await waitFor { session.messages.count == 3 }
            if closes {
                let closing = session.closeKeepingRecordImmediately()
                XCTAssertEqual(rows(session), ["thinking Let me", "ls stopped"])
                await closing.value
                XCTAssertTrue(session.messages.isEmpty)
            } else {
                client.finish(throwing: CodexFailure("Lost"))
                try await waitFor { session.phase == .disconnected }
                XCTAssertEqual(rows(session), ["thinking Let me", "ls stopped", "Lost"])
            }
            await session.close()
        }
    }

    func testActivityOfAnotherThreadIsIgnored() async throws {
        let (session, client) = await running()
        client.emit(.thinking(key("t", thread: "sub"), text: "sub", final: true))
        client.emit(.tool(key("a", thread: "sub"), call("ls")))
        client.emit(.message(key("m"), text: "Hi", final: true))
        try await waitFor { session.messages.count > 1 }
        XCTAssertEqual(rows(session), ["Hi"])
        await session.close()
    }

    func testActivityBeforeTheStartReplyBeginsTheTurn() async throws {
        for event in [AgentEvent.thinking(key("t"), text: "Let me", final: false), .tool(key("a"), call("ls"))] {
            let (session, client) = await controlled()
            let sending = Task { await session.send("Hi") }
            _ = await client.waitForTurn()
            XCTAssertEqual(session.phase, .sending)
            client.emit(event)
            try await waitFor { session.phase == .running }
            XCTAssertTrue(session.canInterrupt)
            await client.resumeTurn(.success("1"))
            _ = await sending.value
            await session.close()
        }
    }

    func testTheAuthorIsNamedOncePerGroup() async throws {
        let (session, client) = await running()
        client.emit(.thinking(key("t"), text: "Let me", final: true))
        client.emit(.tool(key("a"), call("ls", .finished)))
        client.emit(.message(key("m"), text: "One", final: true))
        client.emit(.message(key("n"), text: "Two", final: true))
        client.emit(.tool(key("b"), call("pwd", .finished)))
        client.emit(.completed(thread: "thread", turn: "1", status: "interrupted", error: nil))
        client.emit(.tool(key("c", turn: "2"), call("date", .finished)))
        try await waitFor { session.messages.count == 8 }
        XCTAssertEqual(session.messages.map(\.showsAuthor), [true, true, false, false, true, false, true, true])
        await session.close()
    }

    func testThinkingClosesWhenItIsCompleteUnlessTheUserChose() async throws {
        let (session, client) = await running()
        for item in ["a", "b", "c"] { client.emit(.thinking(key(item), text: item, final: false)) }
        client.emit(.tool(key("tool"), call("ls")))
        try await waitFor { session.messages.count == 5 }
        func expanded() -> [Bool] { session.messages.dropFirst().map(\.isExpanded) }
        XCTAssertEqual(expanded(), [true, true, true, false])

        session.setExpanded(false, message: session.messages[2].id)
        session.setExpanded(false, message: session.messages[3].id)
        session.setExpanded(true, message: session.messages[3].id)
        session.setExpanded(true, message: session.messages[4].id)
        XCTAssertEqual(expanded(), [true, false, true, true])
        for item in ["a", "b", "c"] { client.emit(.thinking(key(item), text: item, final: true)) }
        client.emit(.tool(key("tool"), call("ls", .finished)))
        try await waitFor { self.toolStatuses(session) == [.finished] }
        XCTAssertEqual(expanded(), [false, false, true, true])
        session.setExpanded(true, message: session.messages[1].id)
        XCTAssertEqual(expanded(), [true, false, true, true])
        await session.close()
    }

    func testCodexToolsEndedByAnInterruptionAreStopped() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1)
        response(req,{"turn":{"id":"1"}})
        def run(when, id, status): notify("item/" + when, {"threadId":"t","turnId":"1","item":{"type":"commandExecution",
            "id":id,"command":id,"cwd":"/","commandActions":[],"status":status}})
        for id in ["before","refused","declined","done","ended","left"]: run("started",id,"inProgress")
        run("completed","before","failed")
        interrupt = read()
        send({"id":interrupt["id"],"error":{"code":-1,"message":"Not now"}})
        time.sleep(.2)
        run("completed","refused","failed")
        interrupt = read()
        run("completed","declined","declined")
        run("completed","done","completed")
        run("completed","ended","failed")
        response(interrupt,{})
        completed(1,"interrupted")
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        await session.send("1")
        try await waitFor { self.toolStatuses(session).first == .failed && session.messages.count == 7 }
        await session.interrupt()
        XCTAssertEqual(session.notice, "Not now")
        try await waitFor { self.toolStatuses(session)[1] == .failed }
        await session.interrupt()
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(toolStatuses(session), [.failed, .failed, .declined, .finished, .stopped, .stopped])
        await withinDeadline("Close session") { await session.close() }
    }

    func testClaudeToolsEndedByAnInterruptionAreStopped() async throws {
        let server = try ClaudeMockServer(#"""
        start(effort="high")
        user(1)
        for id in ["before","ended","left"]: send(use("m",id,"Bash",{"command":id}))
        send(used("before","No",True))
        r = read()
        assert r["request"] == {"subtype":"interrupt"}, r
        burst(used("ended","Stopped",True,{"non_execution_kind":"user-rejected","call_ended":"stopped_during_run"}),
            {"type":"control_response","response":{"subtype":"success","request_id":r["request_id"],"response":{}}},
            result("error_during_execution"))
        wait()
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, provider: .claudeCode)
        await session.send("1")
        try await waitFor { self.toolStatuses(session) == [.failed, .running, .running] }
        await session.interrupt()
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(rows(session), ["before failed", "ended stopped", "left stopped", "Turn interrupted."])
        await withinDeadline("Close session") { await session.close() }
    }

    func testSelectedPermissionModeShowsOnceTheCLIReportsIt() async throws {
        let (session, client) = await controlled(permissionMode: "auto")
        let started = await client.startedSettings
        XCTAssertEqual(started?.permissionMode, "auto")
        client.emit(.permissionMode("default"))
        try await waitFor { session.settings.permissionMode == "default" }
        let selecting = Task { await session.selectPermissionMode("plan") }
        let requested = await client.waitForModes(1)
        XCTAssertEqual(requested, ["plan"])
        XCTAssertEqual(session.settings.permissionMode, "default")
        client.emit(.permissionMode("plan"))
        try await waitFor { session.settings.permissionMode == "plan" }
        await client.resumeMode(.success(()))
        await selecting.value
        XCTAssertNil(session.notice)
        XCTAssertEqual(session.phase, .ready)
        await session.close()
    }

    func testSelectingTheShownPermissionModeStillReachesTheCLI() async throws {
        let (session, client) = await controlled(permissionMode: "default")
        let first = Task { await session.selectPermissionMode("auto") }
        _ = await client.waitForModes(1)
        XCTAssertEqual(session.settings.permissionMode, "default")
        let second = Task { await session.selectPermissionMode("default") }
        let requested = await client.waitForModes(2)
        XCTAssertEqual(requested, ["auto", "default"])
        await client.resumeMode(.success(()))
        await client.resumeMode(.success(()))
        await first.value
        await second.value
        await session.close()
    }

    func testPermissionModeCanChangeThroughoutARequest() async throws {
        let (session, client) = await controlled()
        func select(_ mode: String, count: Int) async {
            let phase = session.phase, approvals = session.approvals
            let selecting = Task { await session.selectPermissionMode(mode) }
            let requested = await client.waitForModes(count)
            XCTAssertEqual(requested.last, mode)
            await client.resumeMode(.success(()))
            await selecting.value
            XCTAssertEqual(session.phase, phase)
            XCTAssertEqual(session.approvals, approvals)
        }
        let sending = Task { await session.send("1") }
        _ = await client.waitForTurn()
        XCTAssertEqual(session.phase, .sending)
        await select("auto", count: 1)
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        client.emit(.approval(ApprovalRequest(id: .string("a"), kind: .tool, key: ItemKey(thread: "thread", turn: "turn", item: "use"),
                                              params: .object(["tool_name": .string("Bash"), "input": .object([:])]))))
        try await waitFor { session.approvals.count == 1 }
        XCTAssertEqual(session.phase, .running)
        await select("acceptEdits", count: 2)
        await session.interrupt()
        XCTAssertEqual(session.phase, .interrupting)
        await select("plan", count: 3)
        XCTAssertEqual(session.approvals.count, 1)
        await session.close()
    }

    func testRejectedPermissionModeKeepsTheModeAndShowsTheReason() async throws {
        let (session, client) = await controlled(permissionMode: "plan")
        let selecting = Task { await session.selectPermissionMode("auto") }
        _ = await client.waitForModes(1)
        await client.resumeMode(.failure(ClaudeCodeFailure("auto mode disabled by settings")))
        await selecting.value
        XCTAssertEqual(session.settings.permissionMode, "plan")
        XCTAssertEqual(session.notice, "auto mode disabled by settings")
        XCTAssertEqual(session.phase, .ready)
        let again = Task { await session.selectPermissionMode("default") }
        _ = await client.waitForModes(2)
        XCTAssertNil(session.notice)
        await client.resumeMode(.success(()))
        await again.value
        await session.close()
    }

    func testSendingKeepsThePermissionModeTheCLIChanged() async throws {
        let (session, client) = await controlled(permissionMode: "plan")
        client.emit(.permissionMode("acceptEdits"))
        try await waitFor { session.settings.permissionMode == "acceptEdits" }
        let sending = Task { await session.send("1") }
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        let requested = await client.requestedModes
        XCTAssertEqual(requested, [])
        XCTAssertEqual(session.settings.permissionMode, "acceptEdits")
        await session.close()
    }

    func testChangingTheModelOrEffortKeepsThePermissionMode() async throws {
        let (session, _) = await controlled(permissionMode: "plan")
        session.updateSettings(session.provider.selectingModel("sonnet", in: session.settings))
        session.updateSettings(ModelSettings(model: "sonnet", effort: "low"))
        XCTAssertEqual(session.settings, ModelSettings(model: "sonnet", effort: "low", permissionMode: "plan"))
        session.updateSettings(ModelSettings(model: "sonnet", effort: "low", permissionMode: "auto"))
        XCTAssertEqual(session.settings.permissionMode, "plan")
        await session.close()
    }

    func testCodexIgnoresPermissionModes() async throws {
        let (session, client) = await controlled(.codex)
        await session.selectPermissionMode("auto")
        XCTAssertNil(session.settings.permissionMode)
        XCTAssertNil(session.notice)
        await session.closeKeepingRecord()
        await session.selectPermissionMode("auto")
        XCTAssertNil(session.settings.permissionMode)
        let requested = await client.requestedModes
        XCTAssertEqual(requested, [])
    }
}

/// Holds each name proposal until the test returns it with resolve.
final class NamingProbe: @unchecked Sendable {
    private struct Call {
        let message: String
        var cancelled = false
        var continuation: CheckedContinuation<NameProposal, Error>?
        var result: Result<NameProposal, Error>?
    }

    private let lock = NSLock()
    private var calls: [Call] = []

    var namer: WorkNamer {
        WorkNamer(timeout: .seconds(30), model: { _ in nil }, propose: { [self] in try await propose($0) })
    }

    var messages: [String] { lock.withLock { calls.map(\.message) } }

    func isCancelled(_ index: Int) -> Bool { lock.withLock { calls[index].cancelled } }

    func resolve(_ index: Int, title: String) {
        let continuation = lock.withLock {
            calls[index].result = .success(NameProposal(type: "fix", slug: "named", title: title))
            defer { calls[index].continuation = nil }
            return calls[index].continuation
        }
        continuation?.resume(returning: NameProposal(type: "fix", slug: "named", title: title))
    }

    private func propose(_ request: NamingRequest) async throws -> NameProposal {
        let start = try XCTUnwrap(request.prompt.range(of: "<request>\n")?.upperBound)
        let end = try XCTUnwrap(request.prompt.range(of: "\n</request>", options: .backwards)?.lowerBound)
        let index = lock.withLock {
            calls.append(Call(message: String(request.prompt[start..<end])))
            return calls.count - 1
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let result: Result<NameProposal, Error>? = lock.withLock {
                    if calls[index].result == nil { calls[index].continuation = continuation }
                    return calls[index].result
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            lock.withLock { calls[index].cancelled = true }
        }
    }
}

extension ChatSessionTests {
    /// Rejects the first turn when sendRejected allows it.
    private static let turnErrorThenSuccess = #"""
    start()
    req = read()
    assert req["method"] == "turn/start"
    for _ in range(200):
        if os.path.exists("naming"): break
        time.sleep(.03)
    assert os.path.exists("naming")
    send({"id":req["id"],"error":{"code":-1,"message":"Busy"}})
    req = read()
    assert req["method"] == "turn/start"
    response(req,{"turn":{"id":"1"}})
    completed(1)
    time.sleep(60)
    """#

    /// Sends the first message to a server running turnErrorThenSuccess, which rejects it only after probe has recorded its
    /// naming. Otherwise the error could come first, and the calls could be missing or in another order.
    @discardableResult
    private func sendRejected(_ text: String, in session: ChatSession, to server: MockServer, probe: NamingProbe) async throws -> Bool {
        let sending = Task { await session.send(text) }
        try await waitFor { probe.messages.count == 1 }
        try Data().write(to: server.folder.appendingPathComponent("naming"))
        return await sending.value
    }

    func testFirstMessageNamesSessionOnce() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1)
        response(req,{"turn":{"id":"1"}})
        completed(1)
        req = turn(2)
        response(req,{"turn":{"id":"2"}})
        completed(2)
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        XCTAssertNil(session.title)
        await session.send("1")
        try await waitFor { probe.messages.count == 1 }
        XCTAssertEqual(probe.messages, ["1"])
        XCTAssertNil(session.title)
        probe.resolve(0, title: "Login fix")
        try await waitFor { session.title == "Login fix" }
        await session.send("2")
        try await waitFor { session.phase == .ready }
        XCTAssertEqual(probe.messages, ["1"])
        XCTAssertEqual(session.title, "Login fix")
        await withinDeadline("Close session") { await session.close() }
        XCTAssertNil(session.title)
    }

    func testGivenTitleSkipsNaming() async throws {
        let server = try MockServer("start()\nreq = turn(1)\nresponse(req,{\"turn\":{\"id\":\"1\"}})\ncompleted(1)\ntime.sleep(60)")
        defer { try? server.remove() }
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable, title: "Given name")
        XCTAssertEqual(session.title, "Given name")
        let accepted = await session.send("1")
        XCTAssertTrue(accepted)
        try await waitFor { session.phase == .ready }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(probe.messages.isEmpty)
        XCTAssertEqual(session.title, "Given name")
        await withinDeadline("Close session") { await session.close() }
        XCTAssertNil(session.title)
    }

    func testFailedNamingUsesFirstLine() async throws {
        let server = try MockServer("start()\nreq = turn(1)\nresponse(req,{\"turn\":{\"id\":\"1\"}})\ncompleted(1)\ntime.sleep(60)")
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        await session.send("1")
        try await waitFor { session.title == "1" }
        await withinDeadline("Close session") { await session.close() }
    }

    func testCloseBeforeNamingDiscardsName() async throws {
        let server = try MockServer("start()\nreq = turn(1)\nresponse(req,{\"turn\":{\"id\":\"1\"}})\ntime.sleep(60)")
        defer { try? server.remove() }
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        await session.send("1")
        try await waitFor { probe.messages.count == 1 }
        await withinDeadline("Close session") { await session.close() }
        XCTAssertTrue(probe.isCancelled(0))
        probe.resolve(0, title: "Late")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.title)
    }

    func testTurnStartErrorDiscardsNamingAndRetriesWithResentMessage() async throws {
        let server = try MockServer(Self.turnErrorThenSuccess)
        defer { try? server.remove() }
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        let rejected = try await sendRejected("first", in: session, to: server, probe: probe)
        XCTAssertFalse(rejected)
        XCTAssertEqual(session.draft, "first")
        XCTAssertEqual(session.notice, "Busy")
        XCTAssertEqual(probe.messages, ["first"])
        XCTAssertTrue(probe.isCancelled(0))
        probe.resolve(0, title: "Old")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.title)
        await session.send("second")
        try await waitFor { probe.messages.count == 2 }
        XCTAssertEqual(probe.messages, ["first", "second"])
        probe.resolve(1, title: "Second")
        try await waitFor { session.title == "Second" }
        await withinDeadline("Close session") { await session.close() }
    }

    func testNamingFinishedBeforeTurnStartErrorIsDiscarded() async throws {
        let server = try MockServer(#"""
        start()
        req = read()
        assert req["method"] == "turn/start"
        time.sleep(.5)
        send({"id":req["id"],"error":{"code":-1,"message":"Busy"}})
        req = read()
        assert req["method"] == "turn/start"
        response(req,{"turn":{"id":"1"}})
        completed(1)
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        let sending = Task { await session.send("first") }
        try await waitFor { session.title == "first" }
        _ = await sending.value
        XCTAssertEqual(session.draft, "first")
        XCTAssertNil(session.title)
        await session.send("second")
        try await waitFor { session.title == "second" }
        await withinDeadline("Close session") { await session.close() }
    }

    func testOldNamingFinishingDoesNotDetachNewRound() async throws {
        let server = try MockServer(Self.turnErrorThenSuccess)
        defer { try? server.remove() }
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        try await sendRejected("first", in: session, to: server, probe: probe)
        await session.send("second")
        try await waitFor { probe.messages.count == 2 }
        probe.resolve(0, title: "Old")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.title)
        XCTAssertFalse(probe.isCancelled(1))
        await withinDeadline("Close session") { await session.close() }
        XCTAssertTrue(probe.isCancelled(1))
        probe.resolve(1, title: "New")
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(session.title)
    }

    func testNamingFinishesAfterDisconnect() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1)
        response(req,{"turn":{"id":"1"}})
        print("bad json", flush=True)
        """#)
        defer { try? server.remove() }
        let probe = NamingProbe()
        let session = ChatSession(namer: probe.namer)
        await session.start(worktree: server.folder, settings: settings, executable: server.executable)
        await session.send("1")
        try await waitFor { session.phase == .disconnected }
        try await waitFor { probe.messages.count == 1 }
        probe.resolve(0, title: "Named")
        try await waitFor { session.title == "Named" }
        await withinDeadline("Close session") { await session.close() }
    }
}
