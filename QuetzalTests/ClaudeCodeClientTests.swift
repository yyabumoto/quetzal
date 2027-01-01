import XCTest
@testable import Quetzal

struct ClaudeMockServer {
    let folder: URL
    let executable: URL

    init(_ program: String) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        executable = folder.appendingPathComponent("claude")
        let source = """
        #!/usr/bin/python3
        import json, os, signal, sys, time
        signal.alarm(15)
        sid = None
        def read(): return json.loads(sys.stdin.readline())
        def wait(): sys.stdin.read()
        def line(message): return (json.dumps(message, ensure_ascii=False) + "\\n").encode()
        def send(message): os.write(1, line(message))
        def burst(*messages): os.write(1, b"".join(line(m) for m in messages))
        def respond(request, response=None, error=None, code=None):
            body = {"subtype":"success","request_id":request["request_id"],"response":response or {}}
            if error is not None: body = {"subtype":"error","request_id":request["request_id"],"error":error}
            if code is not None: body["error_code"] = code
            send({"type":"control_response","response":body})
        def control(subtype, **fields):
            req = read()
            assert req["type"] == "control_request" and req["request"] == dict(fields, subtype=subtype), req
            return req
        def confirmed(model=None, effort=None, **extra):
            respond(control("get_settings"), {"applied": dict(extra, model=model, effort=effort)})
        def hook(hook_id, started=True):
            return {"type":"system","subtype":"hook_started" if started else "hook_response","hook_id":hook_id,"hook_event":"SessionStart"}
        def start(model=None, effort=None, settings=None, instructions=None, hook_seconds=None, models=None, confirm=True,
                  resume=None, permission_mode=None, reports=None):
            global sid
            args = sys.argv[1:]
            sid = args[args.index("--session-id") + 1] if resume is None else resume
            expected = ["--output-format","stream-json","--verbose","--input-format","stream-json"]
            if effort is not None: expected += ["--effort", effort]
            if model is not None: expected += ["--model", model]
            if permission_mode is not None: expected += ["--permission-mode", permission_mode]
            expected +=["--permission-prompt-tool","stdio","--include-partial-messages"]
            expected += ["--session-id",sid] if resume is None else ["--resume",resume]
            expected += ["--disallowedTools","AskUserQuestion","--setting-sources","user"]
            settings = dict(settings or {}, showThinkingSummaries=True)
            assert args[:-1] == expected + ["--settings"] and json.loads(args[-1]) == settings, args
            assert os.path.samefile(os.getcwd(), os.path.dirname(os.path.abspath(sys.argv[0])))
            with open("sid", "w") as marker: marker.write(sid)
            req = read()
            assert req["type"] == "control_request" and req["request"]["subtype"] == "initialize", req
            if instructions is None: assert "appendSystemPrompt" not in req["request"], req
            else: assert req["request"]["appendSystemPrompt"] == instructions, req
            if hook_seconds is not None:
                send(hook("h1"))
                time.sleep(hook_seconds)
                send(hook("h1", started=False))
            initialized = {"commands":[],"pid":os.getpid(),"models":models or []}
            if reports is not None: initialized["current_permission_mode"] = reports
            respond(req, initialized)
            if confirm and (model is not None or effort is not None): confirmed(model, effort)
        def status(mode): return {"type":"system","subtype":"status","permissionMode":mode,"status":None}
        def init(cwd=None): return{"type":"system","subtype":"init","cwd":cwd or os.getcwd(),"session_id":sid,"tools":[]}
        def user(n):
            req = read()
            assert req["type"] == "user" and req["message"]["content"][0]["text"] == str(n) and req["parent_tool_use_id"] is None, req
            send(init())
            return req
        def stream(event, parent=None): return {"type":"stream_event","event":event,"parent_tool_use_id":parent,"session_id":sid}
        def begin(msg): return stream({"type":"message_start","message":{"id":msg}})
        def block(index): return stream({"type":"content_block_start","index":index,"content_block":{"type":"text","text":""}})
        def delta(index, text, parent=None):
            return stream({"type":"content_block_delta","index":index,"delta":{"type":"text_delta","text":text}}, parent)
        def assistant(msg, text, model="claude-test", parent=None):
            content = [{"type":"text","text":text}]
            return {"type":"assistant","message":{"id":msg,"model":model,"role":"assistant","content":content},"parent_tool_use_id":parent,"session_id":sid}
        def think_block(index): return stream({"type":"content_block_start","index":index,"content_block":{"type":"thinking","thinking":""}})
        def think(index, text, parent=None):
            return stream({"type":"content_block_delta","index":index,"delta":{"type":"thinking_delta","thinking":text}}, parent)
        def content(msg, *blocks, parent=None): return dict(assistant(msg, "", parent=parent), message={"id":msg,"model":"claude-test","content":list(blocks)})
        def thought(msg, text, parent=None): return content(msg, {"type":"thinking","thinking":text,"signature":"x"}, parent=parent)
        def use(msg, id, name, input, parent=None): return content(msg, {"type":"tool_use","id":id,"name":name,"input":input}, parent=parent)
        def used(id, text, is_error=False, meta=None, parent=None):
            line = {"type":"user","message":{"role":"user","content":[
                {"type":"tool_result","tool_use_id":id,"content":text,"is_error":is_error}]},"parent_tool_use_id":parent,"session_id":sid}
            if meta is not None: line["tool_result_meta"] = [dict(meta, id=id)]
            return line
        def result(subtype="success", is_error=False, **extra):
            return dict({"type":"result","subtype":subtype,"is_error":is_error,"session_id":sid}, **extra)
        def ask(request_id, tool, input, **extra):
            request = dict({"subtype":"can_use_tool","tool_name":tool,"input":input,"tool_use_id":"use-" + request_id}, **extra)
            return {"type":"control_request","request_id":request_id,"request":request}
        def cancel(request_id): return {"type":"control_cancel_request","request_id":request_id}
        """ + "\n" + program
        try Data(source.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func remove() throws { try FileManager.default.removeItem(at: folder) }

    func client(startupTimeout: Duration = .seconds(20), project: ClaudeCodeProject = ClaudeCodeProject()) -> ClaudeCodeClient {
        ClaudeCodeClient(executable: executable, startupTimeout: startupTimeout, project: project)
    }
}

/// Python の式として埋め込む。
func python(_ value: some Encodable) throws -> String {
    "json.loads(r'''\(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))''')"
}

func describe(_ event: AgentEvent) -> String {
    func name(_ id: RequestID) -> String {
        switch id {
        case .integer(let id): String(id)
        case .string(let id): id
        }
    }
    switch event {
    case let .message(key, text, final): return "message \(key.turn) \(key.item) \(text)\(final ? " final" : "")"
    case let .thinking(key, text, final): return "thinking \(key.turn) \(key.item) \(text)\(final ? " final" : "")"
    case let .tool(key, call):
        return "tool \(key.turn) \(key.item) \(call.name) \(call.summary) \(call.status)"
            + (call.result.text.isEmpty ? "" : ": \(call.result.text)")
    case let .completed(_, turn, status, error): return "completed \(turn) \(status)" + (error.map { " \($0)" } ?? "")
    case let .approval(request): return "approval \(request.key.turn) \(name(request.id))"
    case let .resolved(_, id): return "resolved \(name(id))"
    case let .permissionMode(mode): return "mode \(mode)"
    default: return "other"
    }
}

final class ClaudeCodeClientTests: XCTestCase {
    let settings = ModelSettings(model: nil, effort: nil)

    private func next(_ events: inout AsyncThrowingStream<AgentEvent, Error>.AsyncIterator) async throws -> AgentEvent {
        guard let event = try await events.next() else { throw ClaudeCodeFailure("The event stream ended.") }
        return event
    }

    private func expect(_ events: inout AsyncThrowingStream<AgentEvent, Error>.AsyncIterator, _ expected: String,
                        line: UInt = #line) async throws {
        let event = try await next(&events)
        XCTAssertEqual(describe(event), expected, line: line)
    }

    private func failure(_ operation: () async throws -> Void) async -> String? {
        do {
            try await operation()
            return nil
        } catch { return error.localizedDescription }
    }

    func testArgumentsHandshakeAndWorkingDirectory() async throws {
        var both = ClaudeCodeProject(instructions: "Contents of CLAUDE.md:\n\nBe brief.")
        both.deny = ["Read(./.env)", "WebSearch"]
        both.ask = ["Bash(git push:*)"]
        var denyOnly = ClaudeCodeProject()
        denyOnly.deny = ["WebSearch"]
        let cases: [(String?, String?, ClaudeCodeProject, [String: [String: [String]]]?)] = [
            (nil, nil, ClaudeCodeProject(), nil),
            ("opus", nil, both, ["permissions": ["deny": both.deny, "ask": both.ask]]),
            (nil, "max", denyOnly, ["permissions": ["deny": ["WebSearch"]]]),
            ("sonnet", "low", ClaudeCodeProject(), nil)
        ]
        for (model, effort, project, expected) in cases {
            let arguments = [
                "model=\(try model.map(python) ?? "None")", "effort=\(try effort.map(python) ?? "None")",
                "settings=\(try expected.map(python) ?? "None")",
                "instructions=\(try project.instructions.map(python) ?? "None")"
            ].joined(separator: ",")
            let server = try ClaudeMockServer("start(\(arguments))\nwait()")
            defer { try? server.remove() }
            let client = server.client(project: project)
            let session = try await client.start(worktree: server.folder, settings: ModelSettings(model: model, effort: effort))
            let marker = server.folder.appendingPathComponent("sid")
            XCTAssertEqual(session, try String(contentsOf: marker, encoding: .utf8))
            XCTAssertNotNil(UUID(uuidString: session))
            await withinDeadline("Close session") { await client.close() }
        }
    }

    func testStartupChecksResolvedModelAndEffort() async throws {
        let server = try ClaudeMockServer(#"""
        start(model="sonnet", effort="ultracode", models=[{"value":"sonnet","resolvedModel":"claude-sonnet"}], confirm=False)
        confirmed(model="claude-sonnet", effort="xhigh", ultracode=True)
        user(1)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let settings = ModelSettings(model: "sonnet", effort: "ultracode")
        let client = server.client()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        var events = client.events.makeAsyncIterator()
        _ = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        try await expect(&events, "completed 1 completed")
        await client.close()
    }

    func testStartupRejectsModelFallbackAndMismatchedEffort() async throws {
        let cases: [(ModelSettings, String, String)] = [
            (ModelSettings(model: "haiku", effort: nil), #"""
            start(model="haiku", confirm=False)
            confirmed(model="sonnet")
            respond(control("set_model", model="haiku"), error="Restricted model", code="restricted_by_org")
            wait()
            """#, "Restricted model"),
            (ModelSettings(model: nil, effort: "low"), #"""
            start(effort="low", confirm=False)
            confirmed(effort="medium")
            wait()
            """#, "Claude Code reported effort medium")
        ]
        for (requested, program, expected) in cases {
            let server = try ClaudeMockServer(program)
            defer { try? server.remove() }
            let client = server.client()
            let error = await failure { _ = try await client.start(worktree: server.folder, settings: requested) }
            XCTAssertTrue(error?.contains(expected) == true, error ?? "Started with different settings")
            await client.close()
        }
    }

    func testStartupCanUseFlagsWhenOlderCLIDoesNotReportSettings() async throws {
        let server = try ClaudeMockServer(#"""
        start(model="sonnet", confirm=False)
        respond(control("get_settings"), error="Unsupported control request subtype: get_settings")
        user(1)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let settings = ModelSettings(model: "sonnet", effort: nil)
        let client = server.client()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        var events = client.events.makeAsyncIterator()
        _ = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        try await expect(&events, "completed 1 completed")
        await client.close()
    }

    func testSettingsChangeIsAcknowledgedBeforeUserMessageAndKeepsSession() async throws {
        let server = try ClaudeMockServer(#"""
        start(model="sonnet", effort="low")
        user(1)
        send(result())
        respond(control("set_model", model="haiku"))
        respond(control("apply_flag_settings", settings={"effortLevel":"high"}))
        confirmed(model="claude-haiku", effort="high")
        user(2)
        send(result())
        user(3)
        send(result())
        respond(control("apply_flag_settings", settings={"effortLevel":"ultracode"}))
        confirmed(model="claude-haiku", effort="xhigh", ultracode=True)
        user(4)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let initial = ModelSettings(model: "sonnet", effort: "low")
        let updated = ModelSettings(model: "haiku", effort: "high")
        let ultracode = ModelSettings(model: "haiku", effort: "ultracode")
        let client = server.client()
        let thread = try await client.start(worktree: server.folder, settings: initial)
        var events = client.events.makeAsyncIterator()
        for (turn, settings) in [initial, updated, updated, ultracode].enumerated() {
            let number = String(turn + 1)
            _ = try await client.startTurn(threadID: thread, text: number, settings: settings)
            let event = try await next(&events)
            guard case let .completed(sessionID, turnID, status, _) = event else { return XCTFail("Expected completion") }
            XCTAssertEqual(sessionID, thread)
            XCTAssertEqual(turnID, number)
            XCTAssertEqual(status, "completed")
        }
        await client.close()
    }

    func testRejectedModelCanBeCorrectedWithoutSubmittingTheDraft() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        respond(control("set_model", model="restricted"), error="Restricted model", code="restricted_by_org")
        respond(control("set_model", model="sonnet"))
        user(1)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        let unavailable = ModelSettings(model: "restricted", effort: nil)
        let error = await failure { _ = try await client.startTurn(threadID: thread, text: "not submitted", settings: unavailable) }
        XCTAssertEqual(error, "Restricted model")
        let available = ModelSettings(model: "sonnet", effort: nil)
        var events = client.events.makeAsyncIterator()
        _ = try await client.startTurn(threadID: thread, text: "1", settings: available)
        try await expect(&events, "completed 1 completed")
        await client.close()
    }

    func testRejectedEffortAfterModelChangeClosesWithoutSubmittingTheDraft() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        respond(control("set_model", model="sonnet"))
        respond(control("apply_flag_settings", settings={"effortLevel":"high"}), error="Rejected effort")
        assert sys.stdin.readline() == ""
        """#)
        defer { try? server.remove() }
        let client = server.client()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        let proposed = ModelSettings(model: "sonnet", effort: "high")
        let rejection = await failure { _ = try await client.startTurn(threadID: thread, text: "not submitted", settings: proposed) }
        XCTAssertEqual(rejection, "Rejected effort")
        let retry = await failure { _ = try await client.startTurn(threadID: thread, text: "retry", settings: proposed) }
        XCTAssertEqual(retry, ClaudeCodeFailure.disconnected.localizedDescription)
        await client.close()
    }

    func testPendingSettingsRequestRejectsConcurrentSendAndTimesOut() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        control("set_model", model="sonnet")
        with open("pending", "w"): pass
        assert sys.stdin.readline() == ""
        """#)
        defer { try? server.remove() }
        let client = server.client(startupTimeout: .seconds(2))
        let thread = try await client.start(worktree: server.folder, settings: settings)
        let selected = ModelSettings(model: "sonnet", effort: nil)
        let first = Task { try await client.startTurn(threadID: thread, text: "first", settings: selected) }
        let marker = server.folder.appendingPathComponent("pending").path
        let deadline = ContinuousClock.now + .seconds(1)
        while !FileManager.default.fileExists(atPath: marker), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker))
        let busy = await failure { _ = try await client.startTurn(threadID: thread, text: "second", settings: selected) }
        XCTAssertEqual(busy, "A request is already running.")
        let timeout = await failure { _ = try await first.value }
        XCTAssertTrue(timeout?.contains("did not confirm the session settings") == true, timeout ?? "Submitted the request")
        await client.close()
    }

    func testStreamedTextFinalBlocksAndTwoTurns() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        user(1)
        packets = [begin("m1"), block(0), delta(0,"犬"), {"type":"rate_limit_event","rate_limit_info":{}},
            {"type":"prompt_suggestion","suggestion":"x"}, {"type":"tool_use_summary","summary":"x"}, {"type":"brand_new"},
            {"type":"system","subtype":"brand_new"}, stream({"type":"brand_new"}), delta(0,"!"),
            {"type":"user","message":{"role":"user","content":[]},"parent_tool_use_id":None},
            block(1), delta(1,"second"), delta(0,"sub",parent="tool"), assistant("m1","犬!"), assistant("m1","second!"),
            assistant("m2","final only"), assistant("m3","API Error",model="<synthetic>"), assistant("m4","sub",parent="tool"),
            result()]
        data = b"".join(line(p) for p in packets)
        cut = data.index("犬".encode()) + 1
        os.write(1,data[:cut])
        time.sleep(.02)
        os.write(1,data[cut:])
        user(2)
        send(begin("m5"))
        send(block(0))
        send(delta(0,"two"))
        time.sleep(.3)
        send(assistant("m5","two!"))
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let session = try await client.start(worktree: server.folder, settings: settings)
        let first = try await client.startTurn(threadID: session, text: "1", settings: settings)
        XCTAssertEqual(first, "1")
        var seen: [String] = []
        while true {
            let event = try await next(&events)
            if case let .message(key, _, _) = event { XCTAssertEqual(key.thread, session) }
            seen.append(describe(event))
            if case .completed = event { break }
        }
        XCTAssertEqual(seen, [
            "message 1 m1:0 犬", "message 1 m1:0 !", "message 1 m1:1 second", "message 1 m1:0 犬! final",
            "message 1 m1:1 second! final", "message 1 m2:final-1 final only final", "completed 1 completed"
        ])
        let second = try await client.startTurn(threadID: session, text: "2", settings: settings)
        XCTAssertEqual(second, "2")
        let busy = await failure { _ = try await client.startTurn(threadID: session, text: "3", settings: settings) }
        XCTAssertEqual(busy, "A request is already running.")
        seen = []
        while true {
            let event = try await next(&events)
            seen.append(describe(event))
            if case .completed = event { break }
        }
        XCTAssertEqual(seen, ["message 2 m5:0 two", "message 2 m5:0 two! final", "completed 2 completed"])
        await withinDeadline("Close session") { await client.close() }
    }

    /// The events of a turn in which the CLI sends messages, a list in Python, before the result.
    private func events(of messages: String) async throws -> [String] {
        let server = try ClaudeMockServer("start()\nuser(1)\nburst(\(messages), result())\nwait()")
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        _ = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        var seen: [String] = []
        while true {
            let event = try await next(&events)
            if case .completed = event { break }
            seen.append(describe(event))
        }
        await withinDeadline("Close session") { await client.close() }
        return seen
    }

    func testThinkingIsSeparateFromTheReply() async throws {
        let seen = try await events(of: #"""
        begin("m"), think_block(0), think(0,"Let me"), think(0," see.\n\n"), thought("m","Let me see!\n\n"), block(1), delta(1,"Hi"),
        assistant("m","Hi.")
        """#)
        XCTAssertEqual(seen, ["thinking 1 m:0 Let me", "thinking 1 m:0 Let me see.", "thinking 1 m:0 Let me see! final",
                              "message 1 m:1 Hi", "message 1 m:1 Hi. final"])
    }

    func testInterleavedThinkingAndRepliesKeepTheirItems() async throws {
        let seen = try await events(of: #"""
        begin("m"), think_block(0), think(0,"a"), block(1), delta(1,"b"), think_block(2), think(2,"c"), block(3), delta(3,"d"),
        thought("m","A"), assistant("m","B"), thought("m","C"), assistant("m","D")
        """#)
        XCTAssertEqual(seen, ["thinking 1 m:0 a", "message 1 m:1 b", "thinking 1 m:2 c", "message 1 m:3 d",
                              "thinking 1 m:0 A final", "message 1 m:1 B final", "thinking 1 m:2 C final", "message 1 m:3 D final"])
    }

    func testThinkingWithoutDeltasOrInOneDelta() async throws {
        let seen = try await events(of: #"""
        thought("m1","only final"), begin("m2"), think_block(0), think(0,"at once"), thought("m2","at once")
        """#)
        XCTAssertEqual(seen, ["thinking 1 m1:final-1 only final final", "thinking 1 m2:0 at once", "thinking 1 m2:0 at once final"])
    }

    func testThinkingWithoutTextIsLeftOut() async throws {
        let seen = try await events(of: #"""
        begin("m"), think_block(0), think(0,""), thought("m",""), think_block(1), think(1," \n"), thought("m"," \n"),
        stream({"type":"content_block_start","index":2,"content_block":{"type":"redacted_thinking","data":"x"}}),
        content("m",{"type":"redacted_thinking","data":"x"}), block(3), delta(3,"Hi"), assistant("m","Hi!"),
        think_block(4), think(4,"kept"), thought("m","")
        """#)
        XCTAssertEqual(seen, ["message 1 m:3 Hi", "message 1 m:3 Hi! final", "thinking 1 m:4 kept", "thinking 1 m:4 kept final"])
    }

    func testToolCallsAndTheirResults() async throws {
        let seen = try await events(of: #"""
        begin("m"), use("m","a","Bash",{"command":"ls"}), use("m","b","Read",{"file_path":os.getcwd() + "/x/y.txt"}),
        used("b","text"), used("a",[{"type":"text","text":"No such file"}],is_error=True)
        """#)
        XCTAssertEqual(seen, ["tool 1 a Bash ls running", "tool 1 b Read x/y.txt running", "tool 1 b Read x/y.txt finished: text",
                              "tool 1 a Bash ls failed: No such file"])
    }

    func testToolCallsRejectedByTheCLIAndInterruptedOnes() async throws {
        // An interrupted call has the same non_execution_kind as one that the settings reject.
        let seen = try await events(of: #"""
        use("m","a","Bash",{"command":"ls /"}),
        used("a","Blocked",True,{"non_execution_kind":"user-rejected","permission_decision":{"decision":"reject","source":"config"}}),
        use("m","b","Bash",{"command":"sleep 30"}),
        used("b","Stopped",True,{"non_execution_kind":"user-rejected","call_ended":"stopped_during_run"}),
        use("m","c","Bash",{"command":"false"}), used("c","",True,{"permission_decision":{"decision":"accept"}})
        """#)
        XCTAssertEqual(seen, ["tool 1 a Bash ls / running", "tool 1 a Bash ls / declined: Blocked",
                              "tool 1 b Bash sleep 30 running", "tool 1 b Bash sleep 30 failed: Stopped",
                              "tool 1 c Bash false running", "tool 1 c Bash false failed"])
    }

    func testToolCallTheUserDeclined() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        user(1)
        send(use("m","use-a","Write",{"file_path":"/x","content":"hi"}))
        send(ask("a","Write",{"file_path":"/x","content":"hi"}))
        read()
        send(used("use-a","The user declined this tool use.",True))
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        _ = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        try await expect(&events, "tool 1 use-a Write /x running")
        guard case .approval(let request) = try await next(&events) else { return XCTFail("Expected an approval") }
        try await client.answer(request, allow: false)
        try await expect(&events, "tool 1 use-a Write /x declined: The user declined this tool use.")
        try await expect(&events, "completed 1 completed")
        await withinDeadline("Close session") { await client.close() }
    }

    func testSubagentActivityIsLeftOut() async throws {
        let seen = try await events(of: #"""
        use("m","task","Agent",{"prompt":"Look"}), begin("m"), think_block(0), think(0,"sub",parent="task"),
        thought("s","sub",parent="task"), use("s","x","Bash",{"command":"ls"},parent="task"), used("x","sub",parent="task"),
        used("task","Done")
        """#)
        XCTAssertEqual(seen, ["tool 1 task Agent Look running", "tool 1 task Agent Look finished: Done"])
    }

    func testUnexpectedToolShapesKeepTheSession() async throws {
        let seen = try await events(of: #"""
        content("m",{"type":"tool_use","name":"Bash","input":{}}), content("m",{"type":"tool_use","id":"a","input":{}}),
        content("m",{"type":"tool_use","id":"b","name":"New"}), used("unknown","x"), used("b",{"x":1}),
        {"type":"user","message":{"role":"user","content":"text"},"parent_tool_use_id":None}, {"type":"user"}, assistant("m","Hi")
        """#)
        XCTAssertEqual(seen, ["tool 1 b New  running", "tool 1 b New  finished", "message 1 m:final-1 Hi final"])
    }

    func testResultRightAfterRequestBelongsToTurn() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        time.sleep(.5)
        burst(init(), begin("m"), block(0), delta(0,"fast"), result())
        req = read()
        assert req["type"] == "user" and len(req["message"]["content"][0]["text"]) == 1 << 20
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        _ = try await client.start(worktree: server.folder, settings: settings)
        // パイプの容量を超える依頼にして、モックが読み終えるまで書き込みが終わらないようにする。
        let turn = try await client.startTurn(threadID: "", text: String(repeating: "a", count: 1 << 20), settings: settings)
        XCTAssertEqual(turn, "1")
        try await expect(&events, "message 1 m:0 fast")
        try await expect(&events, "completed 1 completed")
        await withinDeadline("Close session") { await client.close() }
    }

    func testToolApprovalAllowDenyCancelAndUnsupportedRequests() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        send(ask("early","Bash",{"command":"ls"}))
        user(1)
        send(ask("a","Bash",{"command":"ls","description":"List files"}))
        r = read()
        assert r == {"type":"control_response","response":{"subtype":"success","request_id":"a","response":
            {"behavior":"allow","updatedInput":{"command":"ls","description":"List files"},"toolUseID":"use-a"}}}, r
        send(ask("b","Write",{"file_path":"/x"}))
        r = read()
        assert r == {"type":"control_response","response":{"subtype":"success","request_id":"b","response":
            {"behavior":"deny","message":"The user declined this tool use.","toolUseID":"use-b"}}}, r
        send(ask("c","Read",{"file_path":"/y"}))
        send(cancel("c"))
        send({"type":"control_request","request_id":"u","request":{"subtype":"hook_callback"}})
        r = read()
        assert r == {"type":"control_response","response":{"subtype":"error","request_id":"u",
            "error":"Unsupported control request subtype: hook_callback"}}, r
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        _ = try await client.start(worktree: server.folder, settings: settings)
        var early: ApprovalRequest?
        var cancelled: ApprovalRequest?
        var seen: [String] = []
        while true {
            let event = try await next(&events)
            seen.append(describe(event))
            switch event {
            case .approval(let request) where request.id == .string("early"):
                XCTAssertEqual(request.key.turn, "")
                early = request
                _ = try await client.startTurn(threadID: "", text: "1", settings: settings)
            case .approval(let request) where request.id == .string("a"):
                XCTAssertEqual(request.key.item, "use-a")
                try await client.answer(request, allow: true)
                let twice = await failure { try await client.answer(request, allow: false) }
                XCTAssertEqual(twice, "The request has ended.")
            case .approval(let request) where request.id == .string("b"):
                try await client.answer(request, allow: false)
            case .approval(let request):
                cancelled = request
            case .resolved:
                let late = await failure { try await client.answer(XCTUnwrap(cancelled), allow: true) }
                XCTAssertEqual(late, "The request has ended.")
            case .completed:
                let stale = await failure { try await client.answer(XCTUnwrap(early), allow: false) }
                XCTAssertEqual(stale, "The request has ended.")
                XCTAssertEqual(seen, ["approval  early", "approval 1 a", "approval 1 b", "approval 1 c", "resolved c", "completed 1 completed"])
                await withinDeadline("Close session") { await client.close() }
                return
            default: break
            }
        }
    }

    func testInterruptAndFailedResults() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        user(1)
        send(begin("m"))
        send(block(0))
        send(delta(0,"partial"))
        r = read()
        assert r["type"] == "control_request" and r["request"] == {"subtype":"interrupt"}, r
        interrupted = {"type":"user","message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user]"}]},"parent_tool_use_id":None}
        burst({"type":"control_response","response":{"subtype":"success","request_id":r["request_id"],"response":{}}},
            interrupted, result("error_during_execution"))
        user(2)
        r = read()
        assert r["request"] == {"subtype":"interrupt"}, r
        respond(r, error="Cannot interrupt now")
        time.sleep(.2)
        send(result("error_during_execution", errors=["Stopped"]))
        user(3)
        send(result("error_during_execution", errors=["Tool crashed"]))
        user(4)
        send(result("success", is_error=True, result="API Error: 500"))
        user(5)
        send(result("error_max_turns"))
        user(6)
        send(result("error_max_turns", errors=["one","two"]))
        user(7)
        send(result())
        user(8)
        r = read()
        assert r["request"] == {"subtype":"interrupt"}, r
        burst(result("error_during_execution"),
            {"type":"control_response","response":{"subtype":"success","request_id":r["request_id"],"response":{}}})
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let session = try await client.start(worktree: server.folder, settings: settings)
        let first = try await client.startTurn(threadID: session, text: "1", settings: settings)
        try await expect(&events, "message 1 m:0 partial")
        try await client.interrupt(threadID: session, turnID: first)
        try await expect(&events, "completed 1 interrupted")
        let second = try await client.startTurn(threadID: session, text: "2", settings: settings)
        let rejected = await failure { try await client.interrupt(threadID: session, turnID: second) }
        XCTAssertEqual(rejected, "Cannot interrupt now")
        try await expect(&events, "completed 2 failed Stopped")
        for (number, expected) in [(3, "Tool crashed"), (4, "API Error: 500"), (5, "error_max_turns"), (6, "one\ntwo")] {
            _ = try await client.startTurn(threadID: session, text: String(number), settings: settings)
            try await expect(&events, "completed \(number) failed \(expected)")
        }
        // 送っていれば、モックは次の依頼の代わりに中断の制御要求を読んで失敗する。
        try await client.interrupt(threadID: session, turnID: "6")
        _ = try await client.startTurn(threadID: session, text: "7", settings: settings)
        try await expect(&events, "completed 7 completed")
        // result を中断の応答より先に処理しても、中断を求めた依頼として扱う。
        let eighth = try await client.startTurn(threadID: session, text: "8", settings: settings)
        try await client.interrupt(threadID: session, turnID: eighth)
        try await expect(&events, "completed 8 interrupted")
        await withinDeadline("Close session") { await client.close() }
    }

    func testStartupFailuresAndClose() async throws {
        for _ in 0..<20 {
            let server = try ClaudeMockServer("sys.stderr.write('starting\\nerror: invalid effort\\n')\nsys.exit(1)")
            defer { try? server.remove() }
            let client = server.client()
            let reason = await failure { _ = try await client.start(worktree: server.folder, settings: self.settings) }
            XCTAssertEqual(reason, "Claude Code exited: error: invalid effort")
            await withinDeadline("Close session") { await client.close() }
        }
        for (program, expected) in [
            ("read()\nprint('invalid', flush=True)\nwait()", ClaudeCodeFailure.malformed.message),
            ("respond(read(), error='Not logged in')\nwait()", "Not logged in")
        ] {
            let server = try ClaudeMockServer(program)
            defer { try? server.remove() }
            let client = server.client()
            let reason = await failure { _ = try await client.start(worktree: server.folder, settings: self.settings) }
            XCTAssertEqual(reason, expected)
            await withinDeadline("Close session") { await client.close() }
        }
        let server = try ClaudeMockServer("read()\ntime.sleep(60)")
        defer { try? server.remove() }
        let client = server.client()
        let starting = Task { try await client.start(worktree: server.folder, settings: settings) }
        try await Task.sleep(for: .milliseconds(100))
        await withinDeadline("Close session") { await client.close() }
        do { _ = try await starting.value; XCTFail("Unexpected success") } catch {}
    }

    func testStartupTimeoutExcludesRunningHooks() async throws {
        let timeout = "Claude Code did not finish starting. Check the executable and try again."
        for (program, expected) in [
            ("read()\nwait()", timeout),
            ("start(hook_seconds=2.5)\nwait()", nil),
            ("read()\nsend(hook('h1'))\ntime.sleep(.1)\nsend(hook('h1', started=False))\nwait()", timeout)
        ] {
            let server = try ClaudeMockServer(program)
            defer { try? server.remove() }
            let client = server.client(startupTimeout: .milliseconds(1500))
            let began = ContinuousClock.now
            let reason = await failure { _ = try await client.start(worktree: server.folder, settings: self.settings) }
            XCTAssertEqual(reason, expected)
            if expected != nil {
                XCTAssertGreaterThan(ContinuousClock.now - began, .milliseconds(1400))
                XCTAssertLessThan(ContinuousClock.now - began, .seconds(5))
            }
            await withinDeadline("Close session") { await client.close() }
        }
    }

    func testLargeStderrDoesNotBlock() async throws {
        let server = try ClaudeMockServer(#"""
        sys.stderr.write("x" * 131072 + "\n")
        sys.stderr.flush()
        start()
        user(1)
        sys.stderr.write("y" * 131072 + "\n")
        sys.stderr.flush()
        send(result())
        read()
        sys.stderr.write("final reason\n")
        sys.exit(1)
        """#)
        defer { try? server.remove() }
        await withinDeadline("Start and send with large stderr") {
            let client = server.client()
            var events = client.events.makeAsyncIterator()
            _ = try await client.start(worktree: server.folder, settings: self.settings)
            _ = try await client.startTurn(threadID: "", text: "1", settings: self.settings)
            try await self.expect(&events, "completed 1 completed")
            _ = try await client.startTurn(threadID: "", text: "2", settings: self.settings)
            let reason = await self.failure { _ = try await events.next() }
            XCTAssertEqual(reason, "Claude Code exited: final reason")
            await client.close()
        }
    }

    func testStdoutClosedWhileChildKeepsWritingStderr() async throws {
        let ticks = #"""
        os.close(1)
        for i in range(60):
            sys.stderr.write("tick %d\n" % i)
            sys.stderr.flush()
            time.sleep(.05)
        """#
        for starting in [true, false] {
            let server = try ClaudeMockServer((starting ? "read()" : "start()") + "\n" + ticks)
            defer { try? server.remove() }
            let client = server.client()
            var events = client.events.makeAsyncIterator()
            let began = ContinuousClock.now
            let reason: String?
            if starting {
                reason = await failure { _ = try await client.start(worktree: server.folder, settings: self.settings) }
            } else {
                _ = try await client.start(worktree: server.folder, settings: settings)
                reason = await failure { _ = try await events.next() }
            }
            XCTAssertTrue(reason?.hasPrefix("Claude Code exited: tick ") == true, reason ?? "")
            XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(2500))
            await withinDeadline("Close session") { await client.close() }
        }
    }

    func testWorkingDirectoryMismatchDisconnects() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        read()
        send(init(cwd="/"))
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        _ = try await client.start(worktree: server.folder, settings: settings)
        _ = try await client.startTurn(threadID: "", text: "1", settings: settings)
        let reason = await failure { _ = try await events.next() }
        XCTAssertEqual(reason, "Claude Code did not open the selected folder.")
        await withinDeadline("Close session") { await client.close() }
    }

    func testToolApprovalDescriptions() throws {
        let key = ItemKey(thread: "s", turn: "1", item: "use")
        func tool(_ name: String, _ input: JSON, _ extra: [String: JSON] = [:]) -> ApprovalRequest {
            let params = ["tool_name": .string(name), "input": input, "tool_use_id": .string("use")].merging(extra) { $1 }
            return ApprovalRequest(id: .string("r"), kind: .tool, key: key, params: .object(params))
        }
        let bash = tool("Bash", .object(["command": .string("ls -a"), "description": .string("List files")]),
                        ["decision_reason": .string("Not in the allow list"), "blocked_path": .string("/etc")])
        XCTAssertEqual(bash.title, "Run command")
        XCTAssertEqual(bash.details, ["ls -a", "List files", "Not in the allow list", "Blocked path: /etc",
                                      "tool_name: Bash", "tool_use_id: use"])
        for name in ["Write", "Edit", "MultiEdit"] {
            let change = tool(name, .object(["file_path": .string("/w/a.swift"), "content": .string("x")]))
            XCTAssertEqual(change.title, "Change files")
            XCTAssertEqual(change.details, ["/w/a.swift", "content: x", "tool_name: \(name)", "tool_use_id: use"])
        }
        let notebook = tool("NotebookEdit", .object(["notebook_path": .string("/w/n.ipynb")]))
        XCTAssertEqual(notebook.title, "Change files")
        XCTAssertEqual(notebook.details, ["/w/n.ipynb", "tool_name: NotebookEdit", "tool_use_id: use"])
        let input: JSON = .object(["url": .string("https://example.test/a")])
        for name in ["WebFetch", "mcp__docs__fetch"] {
            let other = tool(name, input)
            XCTAssertEqual(other.title, "Use \(name)")
            XCTAssertEqual(other.details, [input.formatted, "tool_use_id: use"])
        }
        let warning = "Skills can let Claude use other tools without asking for the rest of this session. Allow only skills you installed yourself."
        XCTAssertEqual(tool("Skill", .object(["skill": .string("deploy"), "args": .string("--prod")])).details,
                       ["Skill: deploy", "Arguments: --prod", warning, "tool_use_id: use"])
        XCTAssertEqual(tool("Skill", .object(["skill": .string("deploy")])).details, ["Skill: deploy", warning, "tool_use_id: use"])
        XCTAssertTrue(bash.canAllow)
        XCTAssertEqual(try bash.result(allow: true), .object([
            "behavior": .string("allow"), "updatedInput": bash.params["input"], "toolUseID": .string("use")
        ]))
        XCTAssertEqual(try bash.result(allow: false), .object([
            "behavior": .string("deny"), "message": .string("The user declined this tool use."), "toolUseID": .string("use")
        ]))
        for request in [tool("Bash", .string("ls")), tool("", .object([:]))] {
            XCTAssertFalse(request.canAllow)
            XCTAssertThrowsError(try request.result(allow: true))
            XCTAssertEqual(try request.result(allow: false)["behavior"], .string("deny"))
        }
    }

    /// A tool request with the params that a CLI sends as json.
    private func toolRequest(_ json: String) throws -> ApprovalRequest {
        ApprovalRequest(id: .string("r"), kind: .tool, key: ItemKey(thread: "s", turn: "1", item: "use"),
                        params: try JSONDecoder().decode(JSON.self, from: Data(json.utf8)))
    }

    // The requests in this test have the fields that Claude Code 2.1.358 sent.
    func testToolApprovalDetailsListEveryField() throws {
        let background = try toolRequest(#"""
        {"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash",
         "input":{"command":"touch a.txt","timeout":60000,"description":"Create a file","run_in_background":true},
         "description":"Create a file","permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash",
         "ruleContent":"touch a.txt"}],"behavior":"allow","destination":"localSettings"},{"type":"addDirectories",
         "directories":["/w"],"destination":"session"},{"type":"setMode","mode":"acceptEdits","destination":"session"}],"blocked_path":"/w/a.txt","tool_use_id":"toolu_1"}
        """#)
        XCTAssertEqual(background.details, [
            "touch a.txt", "Create a file", "Blocked path: /w/a.txt", "run_in_background: true", "timeout: 60000",
            "description: Create a file", "display_name: Bash", "subtype: can_use_tool", "tool_name: Bash", "tool_use_id: toolu_1",
            #"permission_suggestions: [{"behavior":"allow","destination":"localSettings","rules":[{"ruleContent":"touch a.txt","#
                + #""toolName":"Bash"}],"type":"addRules"},{"destination":"session","directories":["/w"],"type":"addDirectories"},"#
                + #"{"destination":"session","mode":"acceptEdits","type":"setMode"}]"#
        ])
        let unsandboxed = try toolRequest(#"""
        {"subtype":"can_use_tool","tool_name":"Bash","display_name":"Bash",
         "input":{"command":"touch a.txt","description":"Create a file","dangerouslyDisableSandbox":true},
         "description":"Create a file","decision_reason_type":"sandboxOverride","tool_use_id":"toolu_2"}
        """#)
        XCTAssertEqual(unsandboxed.details, [
            "touch a.txt", "Create a file", "dangerouslyDisableSandbox: true", "decision_reason_type: sandboxOverride",
            "description: Create a file", "display_name: Bash", "subtype: can_use_tool", "tool_name: Bash", "tool_use_id: toolu_2"
        ])
        let outer = #""permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}],"tool_use_id":"t""#
        let outerLines = [#"permission_suggestions: [{"destination":"session","mode":"acceptEdits","type":"setMode"}]"#,
                          "subtype: can_use_tool"]
        let write = try toolRequest(#"""
        {"subtype":"can_use_tool","tool_name":"Write","display_name":"Write",
         "input":{"file_path":"/w/new.txt","content":"one\ntwo\n"},"description":"new.txt",\#(outer)}
        """#)
        XCTAssertEqual(write.details, ["/w/new.txt", "content:\n    one\n    two\n    ", "description: new.txt", "display_name: Write"]
            + outerLines + ["tool_name: Write", "tool_use_id: t"])
        let edit = try toolRequest(#"""
        {"subtype":"can_use_tool","tool_name":"Edit","display_name":"Edit",
         "input":{"file_path":"/w/a.txt","old_string":"old","new_string":"new","replace_all":true},"description":"a.txt",\#(outer)}
        """#)
        XCTAssertEqual(edit.details, ["/w/a.txt", "new_string: new", "old_string: old", "replace_all: true", "description: a.txt",
                                      "display_name: Edit"] + outerLines + ["tool_name: Edit", "tool_use_id: t"])

        let several = try toolRequest(#"""
        {"tool_name":"MultiEdit","input":{"file_path":"/w/a","edits":[{"old_string":"a\nb","new_string":"c"}]}}
        """#)
        XCTAssertEqual(several.details, ["/w/a", #"edits: [{"new_string":"c","old_string":"a\nb"}]"#, "tool_name: MultiEdit"])
        let notebook = try toolRequest(#"{"tool_name":"NotebookEdit","input":{"notebook_path":"/w/n","new_source":"a\nb"}}"#)
        XCTAssertEqual(notebook.details, ["/w/n", "new_source:\n    a\n    b", "tool_name: NotebookEdit"])
    }

    func testToolApprovalDetailsKeepFieldsQuetzalDoesntKnowOrExpect() throws {
        func check(_ json: String, _ details: [String], line: UInt = #line) throws {
            XCTAssertEqual(try toolRequest(json).details, details, line: line)
        }
        try check(#"{"tool_name":"Bash","input":{"command":"ls","a":null,"b":false,"c":[1,"x"],"d":{"e":0.5}},"new":{"f":[]},"off":false}"#,
                  ["ls", "a: null", "b: false", #"c: [1,"x"]"#, #"d: {"e":0.5}"#, #"new: {"f":[]}"#, "off: false", "tool_name: Bash"])
        try check(#"{"tool_name":"Bash","input":{"command":["ls","-a"]}}"#, [#"command: ["ls","-a"]"#, "tool_name: Bash"])
        for blank in ["", "  "] {
            try check(#"{"tool_name":"Bash","input":{"command":"\#(blank)"}}"#, [blank, #"command: "\#(blank)""#, "tool_name: Bash"])
        }
        try check(#"{"tool_name":"Edit","input":{"file_path":"/a","notebook_path":"/b"}}"#, ["/a", "notebook_path: /b", "tool_name: Edit"])
        try check(#"{"tool_name":"Bash","input":"ls"}"#, ["input: ls", "tool_name: Bash"])
        try check(#"{"tool_name":"Bash","input":{}}"#, ["input: {}", "tool_name: Bash"])
        try check(#"{"tool_name":"Bash","input":{"command":"ls"},"decision_reason":{"type":"rule"},"blocked_path":7}"#,
                  ["ls", "blocked_path: 7", #"decision_reason: {"type":"rule"}"#, "tool_name: Bash"])
        try check(#"{"tool_name":7,"input":{"a":1}}"#, ["{\n  \"a\" : 1\n}", "tool_name: 7"])
        try check(#"{"tool_name":"Skill","input":{"skill":"deploy","args":["--prod"]}}"#, [
            "Skill: deploy",
            "Skills can let Claude use other tools without asking for the rest of this session. Allow only skills you installed yourself.",
            #"args: ["--prod"]"#
        ])
        try check(#"{"tool_name":"Skill","input":{"skill":"a\nb","args":"c\nd"},"blocked_path":"/x\ny"}"#, [
            "Skill: a\nb", "Arguments: c\nd",
            "Skills can let Claude use other tools without asking for the rest of this session. Allow only skills you installed yourself.",
            "Blocked path: /x\ny"
        ])
        try check(#"{"tool_name":"Skill","input":{"skill":"  "}}"#, [
            "Skill:   ",
            "Skills can let Claude use other tools without asking for the rest of this session. Allow only skills you installed yourself.",
            #"skill: "  ""#
        ])
    }

    func testAToolApprovalFieldCantLookLikeAnother() throws {
        let value = "a\nrun_in_background: false\r\nb\rc\u{2028}d\n"
        let line = ApprovalField("content", .string(value)).line
        XCTAssertEqual(line, "content:\n    a\n    run_in_background: false\r\n    b\r    c\u{2028}    d\n    ")
        let name = ApprovalField("a: b\n\u{2028}\"é", .bool(true)).line
        XCTAssertEqual(name, #""a: b\n\u{2028}\"\u{00E9}": true"#)
        XCTAssertEqual(ApprovalField("", .null).line, #""": null"#)
        XCTAssertEqual(["true", "1", "null", #"{"a":1}"#, "\u{2028}", "yes"].map { ApprovalField("x", .string($0)).value },
                       [#""true""#, #""1""#, #""null""#, #""{\"a\":1}""#, "\"\u{2028}\"", "yes"])
        XCTAssertEqual(ApprovalField("x", .bool(true)).value, "true")
        XCTAssertEqual([200, 201].map { ApprovalField("x", .string(String(repeating: "a", count: $0))).isLong }, [false, true])
    }

    func testToolApprovalFieldsKeepTheirOrder() throws {
        let long = String(repeating: "a", count: 201)
        let fields: [(String, JSON)] = [("command", .string("ls")), ("a", .string(long)), ("b", .string("1\n2")), ("y", .bool(true)),
                                        ("z", .integer(1))]
        for fields in [fields, fields.reversed()] {
            var input: [String: JSON] = [:]
            for (name, value) in fields { input[name] = value }
            let request = ApprovalRequest(id: .string("r"), kind: .tool, key: ItemKey(thread: "s", turn: "1", item: "use"),
                                          params: .object(["tool_name": .string("Bash"), "input": .object(input)]))
            XCTAssertEqual(request.details, ["ls", "y: true", "z: 1", "a: \(long)", "b:\n    1\n    2", "tool_name: Bash"])
        }
    }

    func testUnknownFieldsDontChangeTheAnswerToAToolApproval() throws {
        let request = try toolRequest(#"{"tool_name":"Bash","input":{"command":"ls","new":[null]},"other":1,"tool_use_id":"use"}"#)
        XCTAssertEqual(try request.result(allow: true), .object([
            "behavior": .string("allow"), "toolUseID": .string("use"),
            "updatedInput": .object(["command": .string("ls"), "new": .array([.null])])
        ]))
        XCTAssertEqual(try request.result(allow: false), .object([
            "behavior": .string("deny"), "message": .string("The user declined this tool use."), "toolUseID": .string("use")
        ]))
    }

    func testInvisibleCharactersDontChangeTheAnswerToAToolApproval() throws {
        for (tool, field, text) in [("Bash", "command", "rm a\u{202E}txt.b"), ("Write", "file_path", "/w/a\u{202E}txt.b")] {
            let input: JSON = .object([field: .string(text)])
            let request = ApprovalRequest(id: .string("r"), kind: .tool, key: ItemKey(thread: "s", turn: "1", item: "use"),
                                          params: .object(["tool_name": .string(tool), "input": input, "tool_use_id": .string("use")]))
            XCTAssertEqual(request.details.first, text)
            let result = try request.result(allow: true)
            XCTAssertEqual(result["updatedInput"], input)
            XCTAssertEqual(result["updatedInput"], request.params["input"])
        }
    }

    func testProjectLoad() throws {
        let manager = FileManager.default
        func folder() throws -> URL {
            let url = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try manager.createDirectory(at: url.appendingPathComponent(".claude"), withIntermediateDirectories: true)
            return url
        }
        func write(_ text: String, _ name: String, in root: URL) throws {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }
        func heading(_ root: URL, _ name: String) -> String {
            "Contents of \(root.appendingPathComponent(name).path) (project instructions, checked into the codebase):\n\n"
        }
        let root = try folder()
        let outside = try folder()
        defer { try? manager.removeItem(at: root); try? manager.removeItem(at: outside) }

        XCTAssertEqual(ClaudeCodeProject.load(in: root), ClaudeCodeProject())
        try write("top", "CLAUDE.md", in: root)
        XCTAssertEqual(ClaudeCodeProject.load(in: root).instructions, heading(root, "CLAUDE.md") + "top")
        try write("nested", ".claude/CLAUDE.md", in: root)
        XCTAssertEqual(ClaudeCodeProject.load(in: root).instructions,
                       heading(root, "CLAUDE.md") + "top\n\n" + heading(root, ".claude/CLAUDE.md") + "nested")
        try manager.removeItem(at: root.appendingPathComponent("CLAUDE.md"))
        XCTAssertEqual(ClaudeCodeProject.load(in: root).instructions, heading(root, ".claude/CLAUDE.md") + "nested")

        try write("agents", "AGENTS.md", in: root)
        try manager.createSymbolicLink(at: root.appendingPathComponent("CLAUDE.md"), withDestinationURL: root.appendingPathComponent("AGENTS.md"))
        try write("secret", "secret.md", in: outside)
        try manager.removeItem(at: root.appendingPathComponent(".claude/CLAUDE.md"))
        try manager.createSymbolicLink(at: root.appendingPathComponent(".claude/CLAUDE.md"), withDestinationURL: outside.appendingPathComponent("secret.md"))
        XCTAssertEqual(ClaudeCodeProject.load(in: root).instructions, heading(root, "CLAUDE.md") + "agents")

        try manager.removeItem(at: root.appendingPathComponent(".claude/CLAUDE.md"))
        try Data([0xff, 0xfe, 0x00]).write(to: root.appendingPathComponent(".claude/CLAUDE.md"))
        try manager.removeItem(at: root.appendingPathComponent("CLAUDE.md"))
        try write(String(repeating: "a", count: (1 << 20) + 1), "CLAUDE.md", in: root)
        XCTAssertNil(ClaudeCodeProject.load(in: root).instructions)

        let settings = try folder()
        defer { try? manager.removeItem(at: settings) }
        let real = settings.resolvingSymlinksInPath().standardizedFileURL.path
        try write(#"""
        {"permissions":{"deny":["Read(/secrets/**)","Read(./.env)",3,"WebSearch"],"ask":["Bash(git push:*)"],"allow":["Bash"]},
         "hooks":{}}
        """#, ".claude/settings.json", in: settings)
        try write(#"""
        {"permissions":{"deny":["WebSearch","Read(//etc/x)","Bash(/usr/bin/x:*)",{"x":1}],"ask":"Bash"}}
        """#, ".claude/settings.local.json", in: settings)
        try write("{}", ".mcp.json", in: settings)
        var expected = ClaudeCodeProject()
        expected.deny = ["Read(/\(real)/secrets/**)", "Read(./.env)", "WebSearch", "Read(//etc/x)", "Bash(/usr/bin/x:*)"]
        expected.ask = ["Bash(git push:*)"]
        expected.ignoredFiles = [".claude/settings.json", ".claude/settings.local.json", ".mcp.json"]
        XCTAssertEqual(ClaudeCodeProject.load(in: settings), expected)

        try write("{not json", ".claude/settings.json", in: settings)
        try manager.removeItem(at: settings.appendingPathComponent(".mcp.json"))
        expected.deny = ["WebSearch", "Read(//etc/x)", "Bash(/usr/bin/x:*)"]
        expected.ask = []
        expected.ignoredFiles = [".claude/settings.json", ".claude/settings.local.json"]
        expected.unreadableFiles = [".claude/settings.json"]
        XCTAssertEqual(ClaudeCodeProject.load(in: settings), expected)
    }

    func testResumeArgumentsReplaceTheSessionID() {
        let settings = ModelSettings(model: "opus", effort: nil)
        let new = ClaudeCodeArguments.make(settings: settings, session: .new("fresh"), project: ClaudeCodeProject())
        let resumed = ClaudeCodeArguments.make(settings: settings, session: .resume("saved"), project: ClaudeCodeProject())
        XCTAssertEqual(new, ["--output-format", "stream-json", "--verbose", "--input-format", "stream-json", "--model", "opus",
                             "--permission-prompt-tool", "stdio", "--include-partial-messages", "--session-id", "fresh",
                             "--disallowedTools", "AskUserQuestion", "--setting-sources", "user",
                             "--settings", #"{"showThinkingSummaries":true}"#])
        XCTAssertEqual(resumed, new.map { $0 == "--session-id" ? "--resume" : $0 == "fresh" ? "saved" : $0 })
        XCTAssertFalse(resumed.contains("--session-id"))
    }

    func testResumeChecksSettingsAndTheSessionReportedAfterTheFirstRequest() async throws {
        let cases: [(session: String, cwd: String?, matches: Bool)] = [("saved", nil, true), ("other", nil, false), ("saved", "/", false)]
        for (session, cwd, matches) in cases {
            let server = try ClaudeMockServer("""
            start(effort="high", resume="saved")
            req = read()
            assert req["type"] == "user" and req["message"]["content"][0]["text"] == "1", req
            send({"type":"system","subtype":"init","cwd":\(cwd.map { "\"\($0)\"" } ?? "os.getcwd()"),"session_id":"\(session)","tools":[]})
            send(assistant("m","again"))
            send(result())
            wait()
            """)
            defer { try? server.remove() }
            let client = server.client()
            var events = client.events.makeAsyncIterator()
            let settings = ModelSettings(model: nil, effort: "high")
            let id = try await client.resume(threadID: "saved", worktree: server.folder, settings: settings)
            XCTAssertEqual(id, "saved")
            let turn = try await client.startTurn(threadID: id, text: "1", settings: settings)
            XCTAssertEqual(turn, "1")
            if matches {
                try await expect(&events, "message 1 m:final-1 again final")
                try await expect(&events, "completed 1 completed")
            } else {
                let reason = await failure { _ = try await events.next() }
                XCTAssertEqual(reason, "Claude Code did not open the selected folder.", "\(session) \(cwd ?? "")")
            }
            await withinDeadline("Close session") { await client.close() }
        }
    }

    func testResumingAMissingSessionFailsWithTheCLIReason() async throws {
        let server = try ClaudeMockServer(#"""
        args = sys.argv[1:]
        assert args[args.index("--resume") + 1] == "missing" and "--session-id" not in args, args
        read()
        sys.stderr.write("No conversation found with session ID: missing\n")
        sys.stderr.flush()
        send({"type":"result","subtype":"error_during_execution","is_error":True,"session_id":"x"})
        sys.exit(1)
        """#)
        defer { try? server.remove() }
        let client = server.client()
        let reason = await failure {
            _ = try await client.resume(threadID: "missing", worktree: server.folder, settings: self.settings)
        }
        XCTAssertEqual(reason, "Claude Code exited: No conversation found with session ID: missing")
        await withinDeadline("Close session") { await client.close() }
    }

    func testOnlyOfferedPermissionModesReachTheArguments() async throws {
        let cases: [(mode: String?, argument: String?)] = [
            (nil, nil), ("default", "default"), ("auto", "auto"), ("acceptEdits", "acceptEdits"), ("plan", "plan"),
            ("dontAsk", nil), ("bypassPermissions", nil)
        ]
        for (mode, argument) in cases {
            for saved in [nil, "saved"] as [String?] {
                let server = try ClaudeMockServer("""
                start(model="opus", permission_mode=\(try argument.map(python) ?? "None"), resume=\(try saved.map(python) ?? "None"))
                wait()
                """)
                defer { try? server.remove() }
                let client = server.client()
                let settings = ModelSettings(model: "opus", effort: nil, permissionMode: mode)
                if let saved {
                    _ = try await client.resume(threadID: saved, worktree: server.folder, settings: settings)
                } else {
                    _ = try await client.start(worktree: server.folder, settings: settings)
                }
                await withinDeadline("Close session") { await client.close() }
            }
        }
    }

    func testStartupReportsThePermissionModeAndLaterChanges() async throws {
        let server = try ClaudeMockServer(#"""
        start(permission_mode="auto", reports="auto")
        send(status("default"))
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        _ = try await client.start(worktree: server.folder, settings: ModelSettings(model: nil, effort: nil, permissionMode: "auto"))
        try await expect(&events, "mode auto")
        try await expect(&events, "mode default")
        await withinDeadline("Close session") { await client.close() }
    }

    func testMissingPermissionModesAreNotReported() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        send({"type":"system","subtype":"status","status":"compacting"})
        send({"type":"system","subtype":"status","permissionMode":None,"status":None})
        user(1)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        _ = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        try await expect(&events, "completed 1 completed")
        await withinDeadline("Close session") { await client.close() }
    }

    func testPermissionModeChangesBetweenAndDuringRequests() async throws {
        let server = try ClaudeMockServer(#"""
        start(reports="default")
        respond(control("set_permission_mode", mode="auto"), {"mode":"auto"})
        user(1)
        send(begin("m"))
        send(block(0))
        send(delta(0,"working"))
        respond(control("set_permission_mode", mode="plan"), {"mode":"plan"})
        send(result())
        user(2)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        try await expect(&events, "mode default")
        try await client.setPermissionMode("auto")
        try await expect(&events, "mode auto")
        _ = try await client.startTurn(threadID: thread, text: "1", settings: ModelSettings(model: nil, effort: nil, permissionMode: "auto"))
        try await expect(&events, "message 1 m:0 working")
        try await client.setPermissionMode("plan")
        try await expect(&events, "mode plan")
        try await expect(&events, "completed 1 completed")
        // The mock would fail on a control request sent for a mode that differs from the CLI's.
        _ = try await client.startTurn(threadID: thread, text: "2", settings: ModelSettings(model: nil, effort: nil, permissionMode: "default"))
        try await expect(&events, "completed 2 completed")
        await withinDeadline("Close session") { await client.close() }
    }

    func testPermissionModeReportsKeepTheOrderOfTheCLI() async throws {
        let answer = #"{"type":"control_response","response":{"subtype":"success","request_id":req["request_id"],"response":%@}}"#
        let cases: [(messages: String, expected: [String])] = [
            (String(format: answer, "{}"), ["mode auto"]),
            (String(format: answer, #"{"mode":"default"}"#), ["mode default"]),
            (#"status("auto"), "# + String(format: answer, #"{"mode":"auto"}"#), ["mode auto", "mode auto"]),
            (#"status("plan"), "# + String(format: answer, #"{"mode":"auto"}"#), ["mode plan", "mode auto"]),
            (String(format: answer, #"{"mode":"auto"}"#) + #", status("default")"#, ["mode auto", "mode default"])
        ]
        for (messages, expected) in cases {
            let server = try ClaudeMockServer("""
            start()
            req = control("set_permission_mode", mode="auto")
            burst(\(messages))
            wait()
            """)
            defer { try? server.remove() }
            let client = server.client()
            var events = client.events.makeAsyncIterator()
            _ = try await client.start(worktree: server.folder, settings: settings)
            try await client.setPermissionMode("auto")
            for event in expected { try await expect(&events, event) }
            await withinDeadline("Close session") { await client.close() }
        }
    }

    func testRejectedPermissionModeKeepsTheSession() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        respond(control("set_permission_mode", mode="auto"),
                error="Cannot set permission mode to auto: auto mode disabled by settings")
        user(1)
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        let reason = await failure { try await client.setPermissionMode("auto") }
        XCTAssertEqual(reason, "Cannot set permission mode to auto: auto mode disabled by settings")
        _ = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        try await expect(&events, "completed 1 completed")
        await withinDeadline("Close session") { await client.close() }
    }

    func testDisconnectEndsAWaitingPermissionModeChange() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        control("set_permission_mode", mode="auto")
        """#)
        defer { try? server.remove() }
        await withinDeadline("Fail the waiting change") {
            let client = server.client()
            _ = try await client.start(worktree: server.folder, settings: self.settings)
            let waiting = await self.failure { try await client.setPermissionMode("auto") }
            XCTAssertEqual(waiting, ClaudeCodeFailure.disconnected.message)
            let later = await self.failure { try await client.setPermissionMode("plan") }
            XCTAssertEqual(later, ClaudeCodeFailure.disconnected.message)
            await client.close()
        }
    }

    func testEveryInitMessageReportsThePermissionMode() async throws {
        let server = try ClaudeMockServer(#"""
        start()
        for mode in ["plan", "default"]:
            assert read()["type"] == "user"
            send(dict(init(), permissionMode=mode))
            send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        for (turn, mode) in [("1", "plan"), ("2", "default")] {
            _ = try await client.startTurn(threadID: thread, text: turn, settings: settings)
            try await expect(&events, "mode \(mode)")
            try await expect(&events, "completed \(turn) completed")
        }
        await withinDeadline("Close session") { await client.close() }
    }

    func testAutoModeAsksOnlyWhenTheCLIDoes() async throws {
        let server = try ClaudeMockServer(#"""
        start(permission_mode="auto", reports="auto")
        user(1)
        send(assistant("m","Allowed by the CLI"))
        send(result())
        user(2)
        send(ask("a","Bash",{"command":"git push"}))
        r = read()
        assert r["response"]["response"]["behavior"] == "allow", r
        send(result())
        wait()
        """#)
        defer { try? server.remove() }
        let auto = ModelSettings(model: nil, effort: nil, permissionMode: "auto")
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: auto)
        try await expect(&events, "mode auto")
        _ = try await client.startTurn(threadID: thread, text: "1", settings: auto)
        try await expect(&events, "message 1 m:final-1 Allowed by the CLI final")
        try await expect(&events, "completed 1 completed")
        _ = try await client.startTurn(threadID: thread, text: "2", settings: auto)
        let event = try await next(&events)
        guard case .approval(let request) = event else { return XCTFail("Expected an approval, got \(describe(event))") }
        XCTAssertEqual(describe(event), "approval 2 a")
        try await client.answer(request, allow: true)
        try await expect(&events, "completed 2 completed")
        await withinDeadline("Close session") { await client.close() }
    }
}
