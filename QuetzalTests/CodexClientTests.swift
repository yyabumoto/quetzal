import XCTest
@testable import Quetzal

struct MockServer {
    let folder: URL
    let executable: URL

    init(_ program: String) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        executable = folder.appendingPathComponent("codex")
        let source = """
        #!/usr/bin/python3
        import json, os, signal, sys, time
        signal.alarm(15)
        def read(): return json.loads(sys.stdin.readline())
        def send(message):
            print(json.dumps(message, ensure_ascii=False), flush=True)
        def response(request, result): send({"id":request["id"], "result":result})
        def notify(method, params): send({"method":method, "params":params})
        def handshake():
            assert sys.argv[1:] == ["app-server", "--stdio"]
            with open("pid.tmp", "w") as marker: marker.write(str(os.getpid()))
            os.rename("pid.tmp", "pid")
            req = read()
            assert req["method"] == "initialize" and req["params"]["clientInfo"]["name"]
            response(req, {})
            assert read()["method"] == "initialized"
        asks = False
        def config(summary=None, error=None, answers=True):
            global asks
            req = read()
            assert req["method"] == "config/read" and os.path.samefile(req["params"].pop("cwd"), os.getcwd()), req
            assert req["params"] == {}, req
            if not answers: return req
            if error is None: response(req, {"config":{"model":"test","model_reasoning_summary":summary},"origins":{}})
            else: send({"id":req["id"],"error":{"code":-32600,"message":error}})
            asks = error is None and summary is None
        def start(expected=None, **options):
            handshake()
            req = read()
            assert req["method"] == "thread/start" and os.path.samefile(req["params"]["cwd"], os.getcwd())
            assert set(req["params"]) <= {"cwd","model","config"}
            if expected is not None: assert req["params"] == dict(expected, cwd=req["params"]["cwd"])
            response(req, {"thread":{"id":"t"},"cwd":os.getcwd()})
            return config(**options)
        def turn(number, model=None, effort="high"):
            req = read()
            assert req["method"] == "turn/start"
            expected = {"threadId":"t","input":[{"type":"text","text":str(number)}]}
            if model is not None: expected["model"] = model
            if effort is not None: expected["effort"] = effort
            if asks: expected["summary"] = "auto"
            assert req["params"] == expected, req
            return req
        def resumed(expected, cwd=None, **options):
            handshake()
            req = read()
            assert req["method"] == "thread/resume" and os.path.samefile(req["params"]["cwd"], os.getcwd()), req
            assert req["params"] == dict(expected, cwd=req["params"]["cwd"]), req
            response(req, {"thread":{"id":"t"},"cwd":cwd or os.getcwd(),"model":"test"})
            if cwd is None: config(**options)
        def completed(number, status="completed"):
            notify("turn/completed", {"threadId":"t","turn":{"id":str(number),"status":status}})
        """ + "\n" + program
        try Data(source.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func remove() throws { try FileManager.default.removeItem(at: folder) }
    func client() -> CodexClient { CodexClient(executable: executable) }

    /// Whether the server process that wrote its ID has exited and been reaped.
    func hasExited() throws -> Bool {
        let pid = try XCTUnwrap(Int32(String(contentsOf: folder.appendingPathComponent("pid"), encoding: .utf8)))
        return kill(pid, 0) == -1 && errno == ESRCH
    }
}

final class CodexClientTests: XCTestCase {
    let settings = ModelSettings(model: "test", effort: "high")

    func testOrderedStreamAndTwoTurns() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1, model="test")
        ctx = {"threadId":"t", "turnId":"1"}
        notify("turn/started", {"threadId":"t","turn":{"id":"1"}})
        packets = [
            {"method":"item/agentMessage/delta","params":dict(ctx,itemId="a",delta="犬")},
            {"method":"item/agentMessage/delta","params":dict(ctx,itemId="b",delta="B")},
            {"method":"item/completed","params":dict(ctx,item={"type":"agentMessage","id":"a","text":"犬!"})}]
        data = ("\n".join(json.dumps(p,ensure_ascii=False) for p in packets)+"\n").encode()
        cut = data.index("犬".encode()) + 1
        os.write(1,data[:cut])
        time.sleep(.02)
        os.write(1,data[cut:])
        completed(1)
        response(req,{"turn":{"id":"1"}})
        req = turn(2, model="test")
        response(req,{"turn":{"id":"2"}})
        interrupt = read()
        assert interrupt["method"] == "turn/interrupt" and interrupt["params"] == {"threadId":"t","turnId":"2"}
        completed(2,"interrupted")
        response(interrupt,{})
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.start(worktree: server.folder, settings: settings)
        let first = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        XCTAssertEqual(first, "1")
        guard case .started = try await events.next() else { return XCTFail() }
        for (id, expected, isFinal) in [("a","犬",false), ("b","B",false), ("a","犬!",true)] {
            guard case let .message(key, text, final) = try await events.next() else { return XCTFail() }
            XCTAssertEqual(key, ItemKey(thread: "t", turn: "1", item: id))
            XCTAssertEqual(text, expected)
            XCTAssertEqual(final, isFinal)
        }
        guard case .completed = try await events.next() else { return XCTFail() }
        let second = try await client.startTurn(threadID: thread, text: "2", settings: settings)
        try await client.interrupt(threadID: thread, turnID: second)
        guard case let .completed(_, _, status, _) = try await events.next() else { return XCTFail() }
        XCTAssertEqual(status, "interrupted")
        await withinDeadline("Close session") { await client.close() }
    }

    func testFileUpdatesAndIndependentApprovals() async throws {
        let server = try MockServer(#"""
        start()
        req = turn(1, model="test")
        response(req,{"turn":{"id":"1"}})
        p = {"threadId":"t","turnId":"1","itemId":"file"}
        send({"id":"file","method":"item/fileChange/requestApproval","params":dict(p,grantRoot="/workspace")})
        change = {"kind":{"type":"add"},"path":"first","diff":""}
        notify("item/started", dict(p,item={"type":"fileChange","id":"other","changes":[change]},itemId="other"))
        notify("item/fileChange/patchUpdated", dict(p,changes=[change]))
        change = {"kind":{"type":"update","move_path":"new"},"path":"old","diff":""}
        notify("item/fileChange/patchUpdated", dict(p,changes=[change]))
        assert read() == {"id":"file","result":{"decision":"accept"}}
        for i in [1,"1"]:
            send({"id":i,"method":"item/commandExecution/requestApproval","params":dict(p,kind="writeStdin",command=str(i),cwd="/tmp")})
        assert read() == {"id":1,"result":{"decision":"decline"}}
        notify("serverRequest/resolved", dict(threadId="t",requestId="1"))
        send({"id":"perm","method":"item/permissions/requestApproval","params":dict(p,permissions={"network":{"enabled":True}})})
        assert read() == {"id":"perm","result":{"permissions":{"network":{"enabled":True}},"scope":"turn"}}
        send({"id":44,"method":"other","params":{}})
        assert read()["error"]["code"] == -32601
        send({"id":45,"method":"mcpServer/elicitation/request","params":{}})
        assert read() == {"id":45,"result":{"action":"cancel"}}
        completed(1)
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        _ = try await client.start(worktree: server.folder, settings: settings)
        _ = try await client.startTurn(threadID: "t", text: "1", settings: settings)
        var revisions: [ApprovalRequest] = []
        var commands: [ApprovalRequest] = []
        while let event = try await events.next() {
            switch event {
            case .approval(let request) where request.kind == .file:
                revisions.append(request)
                XCTAssertTrue(request.details.contains("Write access for this session: /workspace"))
                if revisions.count == 1 { XCTAssertFalse(request.canAllow) }
                if revisions.count == 3 {
                    XCTAssertEqual(revisions[1].changes.map(\.path), ["first"])
                    XCTAssertEqual(request.changes.map(\.summary), ["Update: old → new"])
                    do {
                        try await client.answer(revisions[1], allow: true)
                        XCTFail("Accepted an outdated target")
                    } catch {}
                    try await client.answer(request, allow: true)
                    do {
                        try await client.answer(request, allow: true)
                        XCTFail("Answered twice")
                    } catch {}
                }
            case .approval(let request) where request.kind == .command:
                commands.append(request)
                if commands.count == 2 {
                    XCTAssertNotEqual(request.id, commands[0].id)
                    XCTAssertEqual(request.key, commands[0].key)
                    try await client.answer(commands[0], allow: false)
                }
            case .resolved(_, let id): XCTAssertEqual(id, .string("1"))
            case .approval(let request):
                XCTAssertTrue(request.details.contains { $0.contains("network") })
                try await client.answer(request, allow: true)
            case .completed:
                await withinDeadline("Close session") { await client.close() }
                return
            default: break
            }
        }
        XCTFail()
    }

    /// The events of a turn in which Codex sends notifications, statements in Python, before the turn ends.
    private func events(of notifications: String) async throws -> [AgentEvent] {
        let server = try MockServer(#"""
        start()
        req = turn(1, model="test")
        response(req,{"turn":{"id":"1"}})
        p = {"threadId":"t","turnId":"1"}
        def item(when, type, id="i", **fields): notify("item/" + when, dict(p,item=dict(fields,type=type,id=id)))
        def summary(index, text): notify("item/reasoning/summaryTextDelta", dict(p,itemId="r",summaryIndex=index,delta=text))
        def raw(index, text): notify("item/reasoning/textDelta", dict(p,itemId="r",contentIndex=index,delta=text))
        def reasoned(**fields): item("completed", "reasoning", "r", **fields)
        def run(when, status, id="i", **fields):
            item(when, "commandExecution", id, status=status, **dict({"command":"/bin/zsh -lc ls","cwd":"/w",
                "commandActions":[{"type":"unknown","command":"ls"}]}, **fields))

        """# + notifications + "\ncompleted(1)\ntime.sleep(60)")
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        _ = try await client.start(worktree: server.folder, settings: settings)
        _ = try await client.startTurn(threadID: "t", text: "1", settings: settings)
        var seen: [AgentEvent] = []
        while true {
            guard let event = try await events.next() else { throw CodexFailure("The event stream ended.") }
            if case .completed = event { break }
            seen.append(event)
        }
        await withinDeadline("Close session") { await client.close() }
        return seen
    }

    private func calls(of notifications: String) async throws -> [ToolCall] {
        try await events(of: notifications).compactMap { if case .tool(_, let call) = $0 { call } else { nil } }
    }

    func testSummariesAreRequestedOnlyWithoutAConfiguredValue() async throws {
        let resumed = #"resumed({"threadId":"t","model":"test","config":{"model_reasoning_effort":"high"},"excludeTurns":True}, "#
        let cases: [(options: String, asks: Bool)] = [
            ("summary=None", true), (#"summary="none""#, false), (#"summary="detailed""#, false), (#"error="Unknown method""#, false)
        ]
        for (options, asks) in cases {
            for opening in ["start(", resumed] {
                let server = try MockServer("""
                \(opening)\(options))
                for number in [1, 2]:
                    req = read()
                    assert req["method"] == "turn/start" and req["params"].get("summary") == \(asks ? "\"auto\"" : "None"), req
                    assert \(asks ? "True" : "\"summary\" not in req[\"params\"]"), req
                    response(req,{"turn":{"id":str(number)}})
                    completed(number)
                time.sleep(60)
                """)
                defer { try? server.remove() }
                let client = server.client()
                let thread = opening == "start(" ? try await client.start(worktree: server.folder, settings: settings)
                    : try await client.resume(threadID: "t", worktree: server.folder, settings: settings)
                for number in ["1", "2"] {
                    let turn = try await client.startTurn(threadID: thread, text: number, settings: settings)
                    XCTAssertEqual(turn, number, "\(opening)\(options)")
                }
                await withinDeadline("Close session") { await client.close() }
            }
        }
    }

    func testAMissingConfigurationReplyDelaysOnlyTheFirstTurn() async throws {
        let server = try MockServer(#"""
        config_request = start(answers=False)
        for number in [1, 2]:
            response(turn(number, model="test"),{"turn":{"id":str(number)}})
            completed(number)
        response(config_request, {"config":{"model_reasoning_summary":None}})
        asks = True
        response(turn(3, model="test"),{"turn":{"id":"3"}})
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let client = server.client()
        _ = try await client.start(worktree: server.folder, settings: settings)
        func send(_ text: String) async throws -> Duration {
            let start = ContinuousClock.now
            _ = try await client.startTurn(threadID: "t", text: text, settings: settings)
            return start.duration(to: .now)
        }
        let first = try await send("1"), second = try await send("2")
        XCTAssertGreaterThan(first, .milliseconds(900))
        XCTAssertLessThan(first, .seconds(3))
        XCTAssertLessThan(second, .milliseconds(900))
        try await Task.sleep(for: .milliseconds(200))
        _ = try await send("3")
        await withinDeadline("Close session") { await client.close() }
    }

    func testClosingEndsATurnThatWaitsForTheConfiguration() async throws {
        let server = try MockServer("start(answers=False)\ntime.sleep(60)")
        defer { try? server.remove() }
        let client = server.client()
        _ = try await client.start(worktree: server.folder, settings: settings)
        let sending = Task { try await client.startTurn(threadID: "t", text: "1", settings: settings) }
        try await Task.sleep(for: .milliseconds(200))
        await withinDeadline("Close session") { await client.close() }
        do { _ = try await sending.value; XCTFail("Unexpected success") } catch {
            XCTAssertEqual(error.localizedDescription, CodexFailure.disconnected.message)
        }
    }

    /// The shapes codex-cli 0.171.0 sent, with every field of its items.
    func testATurnAsCodexSendsIt() async throws {
        let seen = try await events(of: #"""
        def timed(when, item): notify("item/" + when, dict(p,item=item,startedAtMs=1,completedAtMs=None if when == "started" else 2))
        def says(id, phase, text):
            message = {"type":"agentMessage","moderation":None,"id":id,"text":"","phase":phase,"memoryCitation":None,"delivery":None,"questions":None}
            timed("started", message)
            notify("item/agentMessage/delta", dict(p,itemId=id,delta=text[:4]))
            timed("completed", dict(message,text=text))
        def shell(id, command, status, output, code):
            item = {"type":"commandExecution","id":id,"pluginId":None,"scriptPath":None,"command":"/bin/zsh -lc '" + command + "'",
                "cwd":"/work","processId":"1","source":"unifiedExecStartup","status":"inProgress",
                "commandActions":[{"type":"listFiles","command":command,"path":"design"}],"aggregatedOutput":None,"exitCode":None,"durationMs":None}
            timed("started", item)
            if status: timed("completed", dict(item,status=status,aggregatedOutput=output,exitCode=code,durationMs=0))
        def reasons(id, parts):
            timed("started", {"type":"reasoning","id":id,"summary":[],"content":[]})
            for index, part in enumerate(parts):
                notify("item/reasoning/summaryPartAdded", dict(p,itemId=id,summaryIndex=index))
                notify("item/reasoning/summaryTextDelta", dict(p,itemId=id,summaryIndex=index,delta=part))
            timed("completed", {"type":"reasoning","id":id,"summary":parts,"content":[]})
        notify("thread/tokenUsage/updated", dict(p,tokenUsage={}))
        reasons("r1", ["**Planning the check**","**Listing files**"])
        says("m1","commentary","I'll look.")
        shell("e1","ls design","completed","README.md\nupdates.md\n",0)
        reasons("r2", [])
        shell("e2","ls /nonexistent","failed","ls: /nonexistent: No such file or directory\n",1)
        says("m2","final_answer","Done.")
        shell("e3","sleep 30",None,None,None)
        """#)
        XCTAssertEqual(seen.map(describe), [
            "thinking 1 r1 Planning the check", "thinking 1 r1 Planning the check\n\nListing files",
            "thinking 1 r1 Planning the check\n\nListing files final",
            "message 1 m1 I'll", "message 1 m1 I'll look. final",
            "tool 1 e1 Shell ls design running", "tool 1 e1 Shell ls design finished: README.md\nupdates.md",
            "tool 1 e2 Shell ls /nonexistent running",
            "tool 1 e2 Shell ls /nonexistent failed: ls: /nonexistent: No such file or directory\nExit code 1",
            "message 1 m2 Done", "message 1 m2 Done. final", "tool 1 e3 Shell sleep 30 running"
        ])
        guard case .tool(_, let call)? = seen.last else { return XCTFail("No command") }
        XCTAssertEqual(call.input.text, "$ /bin/zsh -lc 'sleep 30'\ncwd: /work")
    }

    func testHeadingMarksOfASummaryNeverAppearWhileItStreams() async throws {
        let parts = ["**Plan**\n\nUse **bold** and 2*3.", "**Next step**"]
        let seen = try await events(of: #"""
        parts = \#(try python(parts))
        for index, part in enumerate(parts):
            for character in part: summary(index, character)
        reasoned(summary=parts)
        """#)
        let texts = seen.compactMap { if case .thinking(_, let text, _) = $0 { text } else { nil } }
        let expected = "Plan\n\nUse **bold** and 2*3.\n\nNext step"
        XCTAssertEqual(texts.last, expected)
        XCTAssertEqual(texts.dropLast().last, expected)
        XCTAssertEqual(texts.first, "P")
        for text in texts { XCTAssertTrue(expected.hasPrefix(text), text) }
        for (shorter, longer) in zip(texts, texts.dropFirst()) { XCTAssertTrue(longer.hasPrefix(shorter), "\(shorter) lost text") }
    }

    func testOtherMarksInReasoningStayAsReceived() async throws {
        for text in ["**Bold** at the start", "**One** and **two**", "**Not closed", "Text\n**Second line**", "*Emphasis*", "****", "*"] {
            let seen = try await events(of: "summary(0, \(try python([text]))[0])\nreasoned(summary=[])").map(describe)
            XCTAssertEqual(seen.last, "thinking 1 r \(text) final")
        }
        let raw = try await events(of: #"reasoned(content=["**Raw**"])"#).map(describe)
        XCTAssertEqual(raw, ["thinking 1 r **Raw** final"])
        let unclosed = try await events(of: #"""
        summary(0,"**Not closed")
        summary(1,"**Next**")
        """#).map(describe)
        XCTAssertEqual(unclosed, ["thinking 1 r Not closed", "thinking 1 r **Not closed\n\nNext"])
    }

    func testReasoningSummaryStreamsInParts() async throws {
        let seen = try await events(of: #"""
        item("started","reasoning","r",summary=[],content=[])
        notify("item/reasoning/summaryPartAdded", dict(p,itemId="r",summaryIndex=0))
        summary(0,"First")
        summary(0," part")
        summary(1,"Second")
        reasoned(summary=["First part.","","Second part."],content=[])
        """#).map(describe)
        XCTAssertEqual(seen, ["thinking 1 r First", "thinking 1 r First part", "thinking 1 r First part\n\nSecond",
                              "thinking 1 r First part.\n\nSecond part. final"])
    }

    func testRawReasoningShowsOnlyWithoutASummary() async throws {
        let seen = try await events(of: #"""
        raw(0,"raw")
        raw(1,"more")
        summary(0,"Summary")
        raw(1," raw")
        reasoned(summary=["Summary."],content=["raw"])
        reasoned(content=["only","raw"])
        """#).map(describe)
        XCTAssertEqual(seen, ["thinking 1 r raw", "thinking 1 r raw\n\nmore", "thinking 1 r Summary", "thinking 1 r Summary",
                              "thinking 1 r Summary. final", "thinking 1 r only\n\nraw final"])
    }

    func testReasoningWithoutTextIsLeftOut() async throws {
        let seen = try await events(of: #"""
        summary(0," ")
        reasoned(summary=[],content=[])
        reasoned()
        summary(0,"kept")
        reasoned(summary=[""])
        """#).map(describe)
        XCTAssertEqual(seen, ["thinking 1 r kept", "thinking 1 r kept final"])
    }

    func testCommands() async throws {
        let calls = try await calls(of: #"""
        run("started","inProgress")
        run("completed","completed",exitCode=0,aggregatedOutput="a\nb\n")
        run("completed","failed",exitCode=2,aggregatedOutput="no\n")
        run("completed","completed",exitCode=1,aggregatedOutput="")
        run("completed","declined",exitCode=-1,aggregatedOutput=None)
        run("started","inProgress",command="a\nb",commandActions=[])
        for text in ["streamed ","output"]: notify("item/commandExecution/outputDelta", dict(p,itemId="i",delta=text))
        run("completed","completed",exitCode=0,aggregatedOutput=None)
        """#)
        XCTAssertEqual(calls.map(\.status), [.running, .finished, .failed, .failed, .declined, .running, .finished])
        XCTAssertEqual(calls.map(\.result.text), ["", "a\nb", "no\nExit code 2", "Exit code 1", "Exit code -1", "", "streamed output"])
        XCTAssertEqual(calls[0].name, "Shell")
        XCTAssertEqual(calls[0].summary, "ls")
        XCTAssertEqual(calls[0].input.text, "$ /bin/zsh -lc ls\ncwd: /w")
        XCTAssertEqual(calls[5].summary, "a…")
    }

    func testLongStreamedOutputIsShortened() async throws {
        let calls = try await calls(of: #"""
        for _ in range(5): notify("item/commandExecution/outputDelta", dict(p,itemId="i",delta="a" * 30000))
        notify("item/commandExecution/outputDelta", dict(p,itemId="i",delta="end\n"))
        run("completed","completed",exitCode=0,aggregatedOutput=None)
        """#)
        XCTAssertEqual(calls[0].result.text, String(repeating: "a", count: ToolText.limit - 3) + "end")
        XCTAssertTrue(calls[0].result.isShortened)
    }

    func testFileChangesReachTheApprovalAndTheToolCall() async throws {
        let seen = try await events(of: #"""
        add = {"kind":{"type":"add"},"path":os.getcwd() + "/a.txt","diff":"+a"}
        move = {"kind":{"type":"update","move_path":"/c"},"path":"/b","diff":"-b\n+c"}
        notify("item/fileChange/patchUpdated", dict(p,itemId="unknown",changes=[add]))
        item("started","fileChange",changes=[add],status="inProgress")
        notify("item/fileChange/patchUpdated", dict(p,itemId="i",changes=[add,move]))
        item("completed","fileChange",changes=[add,move],status="declined")
        """#)
        var changes: [Int] = [], calls: [ToolCall] = []
        for event in seen {
            if case .changes(_, let list) = event { changes.append(list.count) }
            if case .tool(_, let call) = event { calls.append(call) }
        }
        XCTAssertEqual(changes, [1, 1, 2])
        XCTAssertEqual(calls.map(\.summary), ["a.txt", "a.txt and 1 more", "a.txt and 1 more"])
        XCTAssertEqual(calls.map(\.status), [.running, .running, .declined])
        XCTAssertTrue(calls[0].input.text.hasPrefix("Add: /") && calls[0].input.text.hasSuffix("/a.txt\n+a"), calls[0].input.text)
        XCTAssertTrue(calls[1].input.text.hasSuffix("/a.txt\n+a\nUpdate: /b → /c\n-b\n+c"), calls[1].input.text)
    }

    func testOtherTools() async throws {
        let calls = try await calls(of: #"""
        def done(type, status="completed", **fields): item("completed", type, status=status, **fields)
        done("mcpToolCall",server="docs",tool="search",arguments={"query":"swift"},result={"content":[{"type":"text","text":"found"}]})
        done("mcpToolCall",server="docs",tool="get",arguments={},result={"content":[],"structuredContent":{"a":1}})
        done("mcpToolCall","failed",server="docs",tool="get",arguments=None,error={"message":"No access"})
        done("dynamicToolCall",namespace="app",tool="open",arguments={"id":1},contentItems=[{"type":"inputText","text":"ok"},{"type":"inputImage","imageUrl":"x"}],success=True)
        done("dynamicToolCall",namespace=None,tool="open",arguments={},contentItems=None,success=False)
        item("started","webSearch",query="")
        item("completed","webSearch",query="",action={"type":"search","query":None,"queries":["first","second"]})
        item("completed","webSearch",query="",action={"type":"openPage","url":"https://example.test"},results=[1])
        item("completed","imageView",path=os.getcwd() + "/a.png")
        done("imageGeneration",revisedPrompt="A bird",savedPath="/bird.png",failure=None)
        done("imageGeneration",failure={"type":"usageLimitExceeded","limitId":"x"})
        done("collabAgentToolCall","interrupted",tool="spawnAgent",prompt="Look",agentsStates={})
        """#)
        XCTAssertEqual(calls.map { "\($0.name)|\($0.summary)|\($0.status)|\($0.result.text)" }, [
            "docs.search|swift|finished|found", "docs.get||finished|{\n  \"a\" : 1\n}", "docs.get||failed|No access",
            "app.open|{\"id\":1}|finished|ok\n[inputImage]", "open||failed|",
            "Web search||running|", "Web search|first|finished|", "Web search|https://example.test|finished|[\n  1\n]",
            "View image|a.png|finished|", "Generate image|A bird|finished|/bird.png",
            "Generate image||failed|{\n  \"limitId\" : \"x\",\n  \"type\" : \"usageLimitExceeded\"\n}",
            "spawnAgent|Look|stopped|"
        ])
    }

    func testOtherItemsAndShapesAreLeftOut() async throws {
        let seen = try await events(of: #"""
        for type in ["plan","contextCompaction","subAgentActivity","functionCallOutput","sleep","brandNew"]:
            item("started",type)
            item("completed",type,text="x",output="x")
        for method in ["item/reasoning/summaryTextDelta","item/reasoning/textDelta","item/commandExecution/outputDelta"]:
            notify(method, {})
            notify(method, p)
            notify(method, dict(p,itemId="i",delta=1))
        item("completed","commandExecution",command=1)
        item("completed","mcpToolCall",server=None)
        item("completed","reasoning",summary="x",content=[1])
        item("completed","agentMessage","a",text="still here")
        """#).map(describe)
        XCTAssertEqual(seen, ["message 1 a still here final"])
    }

    func testFailureAndCloseWhileInitializing() async throws {
        for command in ["sys.exit(0)", "print('invalid',flush=True)", "time.sleep(60)"] {
            let server = try MockServer("read()\n" + command)
            defer { try? server.remove() }
            let client = server.client()
            let starting = Task { try await client.start(worktree: server.folder, settings: settings) }
            if command.hasPrefix("time") {
                try await Task.sleep(for: .milliseconds(100))
                await withinDeadline("Close session") { await client.close() }
            }
            do { _ = try await starting.value; XCTFail("Unexpected success") } catch {}
            await withinDeadline("Close session") { await client.close() }
        }
    }

    func testApprovalDescriptionsAndDecisions() throws {
        let key = ItemKey(thread: "t", turn: "1", item: "i")
        let connection: JSON = .object(["host": .string("example.test"), "protocol": .string("https")])
        func command(_ params: [String: JSON]) -> ApprovalRequest {
            ApprovalRequest(id: .integer(7), kind: .command, key: key, params: .object(params))
        }
        for kind in [nil, "command", "writeStdin"] {
            var params: [String: JSON] = ["networkApprovalContext": connection, "cwd": .string("/tmp")]
            params["kind"] = kind.map(JSON.string)
            XCTAssertTrue(command(params).canAllow)
            params["command"] = .string("input")
            let request = command(params)
            XCTAssertTrue(request.canAllow)
            XCTAssertTrue(request.details.contains("input"))
            XCTAssertTrue(request.details.contains("Connection: https://example.test"))
            XCTAssertEqual(request.title, kind == "writeStdin" ? "Send input to terminal" : "Run command")
        }
        for params: [String: JSON] in [[:], ["reason": .string("reason")], ["kind": .string("unknown"), "command": .string("cmd")]] {
            let request = command(params)
            XCTAssertFalse(request.canAllow)
            XCTAssertThrowsError(try request.result(allow: true))
            XCTAssertEqual(try request.result(allow: false)["decision"], .string("decline"))
        }
        let legacy = ApprovalRequest(id: .integer(8), kind: .legacyCommand, key: key, params: .object(["command": .array([.string("ls")])]))
        XCTAssertEqual(try legacy.result(allow: true)["decision"], .string("approved"))
        XCTAssertNotNil(try legacy.result(allow: false)["decision"]["denied"]["rejection"].text)
        let permission = ApprovalRequest(id: .integer(9), kind: .permissions, key: key, params: .object(["permissions": .object(["network": .object(["enabled": .bool(true)])])]))
        XCTAssertEqual(try permission.result(allow: false), .object(["permissions": .object([:]), "scope": .string("turn")]))
    }

    func testInvisibleCharactersInAnApproval() throws {
        let key = ItemKey(thread: "t", turn: "1", item: "i")
        let params: JSON = .object(["command": .string("rm a\u{202E}txt.b")])
        let command = ApprovalRequest(id: .integer(7), kind: .command, key: key, params: params)
        let move = try XCTUnwrap(FileChange(path: "a\u{202E}txt.b", kind: .object(["type": .string("update"),
                                                                                   "move_path": .string("c\u{202E}txt.d")])))
        let file = ApprovalRequest(id: .integer(8), kind: .file, key: key, params: .object([:]), changes: [move])
        XCTAssertEqual(command.details, ["rm a\u{202E}txt.b"])
        XCTAssertEqual(command.params, params)
        XCTAssertEqual(file.details, ["Update: a\u{202E}txt.b → c\u{202E}txt.d"])
        XCTAssertEqual(ToolRequestText.text(of: command).string, #"rm a\u{202E}txt.b"#)
        XCTAssertEqual(ToolRequestText.text(of: file).string, #"Update: a\u{202E}txt.b → c\u{202E}txt.d"#)
        for request in [command, file] {
            XCTAssertEqual(try request.result(allow: true), .object(["decision": .string("accept")]))
        }
    }

    func testLineBreaksInAnApprovalStayInItsDetailsAndAnswers() throws {
        let fake = "\nWorking directory: /x", key = ItemKey(thread: "t", turn: "1", item: "i")
        let connection: JSON = .object(["host": .string("h" + fake), "protocol": .string("https")])
        let permissions: JSON = .object(["a": .string("b" + fake)])
        let move = try XCTUnwrap(FileChange(path: "a" + fake, kind: .object(["type": .string("update"), "move_path": .string("b" + fake)])))
        let accept: JSON = .object(["decision": .string("accept")]), decline: JSON = .object(["decision": .string("decline")])
        let approved: JSON = .object(["decision": .string("approved")])
        let denied: JSON = .object(["decision": .object(["denied": .object(["rejection": .string("Declined by user")])])])
        let cases: [(kind: ApprovalRequest.Kind, params: [String: JSON], changes: [FileChange], details: [String], allow: JSON, decline: JSON)] = [
            (.command, ["command": .string("ls" + fake), "cwd": .string("/w" + fake), "networkApprovalContext": connection,
                        "reason": .string("why" + fake)], [],
             ["ls" + fake, "Working directory: /w" + fake, "Connection: https://h" + fake, "why" + fake], accept, decline),
            (.command, ["kind": .string("writeStdin"), "command": .string("y" + fake)], [], ["y" + fake], accept, decline),
            (.file, ["grantRoot": .string("/r" + fake), "reason": .string("why" + fake)], [move],
             ["Update: a" + fake + " → b" + fake, "Write access for this session: /r" + fake, "why" + fake], accept, decline),
            (.permissions, ["permissions": permissions, "cwd": .string("/w" + fake), "reason": .string("why" + fake)], [],
             ["Working directory: /w" + fake, "{\n  \"a\" : \"b\\nWorking directory: /x\"\n}", "why" + fake],
             .object(["permissions": permissions, "scope": .string("turn")]),
             .object(["permissions": .object([:]), "scope": .string("turn")])),
            (.legacyCommand, ["command": .array([.string("ls"), .string("a" + fake)]), "cwd": .string("/w" + fake),
                              "reason": .string("why" + fake)], [],
             [#""ls" "a\nWorking directory: /x""#, "Working directory: /w" + fake, "why" + fake], approved, denied),
            (.legacyFile, ["grantRoot": .string("/r" + fake), "reason": .string("why" + fake)], [move],
             ["Update: a" + fake + " → b" + fake, "Write access for this session: /r" + fake, "why" + fake], approved, denied)
        ]
        for (kind, params, changes, details, allow, decline) in cases {
            let request = ApprovalRequest(id: .integer(7), kind: kind, key: key, params: .object(params), changes: changes)
            XCTAssertEqual(request.details, details, kind.rawValue)
            XCTAssertEqual(try request.result(allow: true), allow, kind.rawValue)
            XCTAssertEqual(try request.result(allow: false), decline, kind.rawValue)
        }
    }

    func testReadHistoryReadsTurnsAndStopsTheServer() async throws {
        let server = try MockServer(#"""
        handshake()
        req = read()
        assert req["method"] == "thread/read" and req["params"] == {"threadId":"saved","includeTurns":True}, req
        notify("deprecationNotice", {"summary":"includeTurns is deprecated"})
        text = lambda t: {"type":"text","text":t,"text_elements":[]}
        response(req, {"thread":{"id":"saved","status":{"type":"notLoaded"},"turns":[
            {"id":"1","status":"completed","items":[
                {"type":"userMessage","id":"u1","content":[text("first"),{"type":"image","url":"x"},text("line")]},
                {"type":"reasoning","id":"r","summary":[],"content":[]},
                {"type":"commandExecution","id":"c","command":"ls"},
                {"type":"agentMessage","id":"a1","text":"answer"}]},
            {"id":"2","status":"failed","error":{"message":"Sign in again"},"items":[
                {"type":"userMessage","id":"u2","content":[text("second")]}]},
            {"id":"3","status":"interrupted","items":[
                {"type":"userMessage","id":"u3","content":[text("third")]},
                {"type":"agentMessage","id":"a3","text":"partial"}]},
            {"id":"4","status":"failed","items":[{"type":"userMessage","id":"u4","content":[text("fourth")]}]},
            {"id":"5","status":"inProgress","items":[{"type":"userMessage","id":"u5","content":[text("fifth")]}]}]}})
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let history = try await server.client().readHistory(threadID: "saved", worktree: server.folder)
        XCTAssertEqual(history, [.user("first\nline"), .agent("answer"), .user("second"), .status("Sign in again"),
                                 .user("third"), .agent("partial"), .status("Turn interrupted."),
                                 .user("fourth"), .status("Turn failed."), .user("fifth")])
        XCTAssertTrue(try server.hasExited())
    }

    func testReadHistoryErrorStopsTheServer() async throws {
        let server = try MockServer(#"""
        handshake()
        req = read()
        send({"id":req["id"],"error":{"code":-32600,"message":"thread not loaded: missing"}})
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        do {
            _ = try await server.client().readHistory(threadID: "missing", worktree: server.folder)
            XCTFail("Unexpected success")
        } catch {
            XCTAssertEqual(error.localizedDescription, "thread not loaded: missing")
        }
        XCTAssertTrue(try server.hasExited())
    }

    func testResumeOpensTheThreadAndContinues() async throws {
        let server = try MockServer(#"""
        resumed({"threadId":"t","model":"test","config":{"model_reasoning_effort":"high"},"excludeTurns":True})
        req = turn(1, model="test")
        response(req,{"turn":{"id":"1"}})
        p = {"threadId":"t","turnId":"1","itemId":"cmd"}
        send({"id":7,"method":"item/commandExecution/requestApproval","params":dict(p,command="ls")})
        assert read() == {"id":7,"result":{"decision":"accept"}}
        notify("item/completed",dict(p,itemId="a",item={"type":"agentMessage","id":"a","text":"done"}))
        completed(1)
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        let client = server.client()
        var events = client.events.makeAsyncIterator()
        let thread = try await client.resume(threadID: "t", worktree: server.folder, settings: settings)
        XCTAssertEqual(thread, "t")
        let turn = try await client.startTurn(threadID: thread, text: "1", settings: settings)
        XCTAssertEqual(turn, "1")
        guard case .approval(let request) = try await events.next() else { return XCTFail() }
        try await client.answer(request, allow: true)
        guard case let .message(_, text, _) = try await events.next() else { return XCTFail() }
        XCTAssertEqual(text, "done")
        guard case let .completed(_, completed, status, _) = try await events.next() else { return XCTFail() }
        XCTAssertEqual([completed, status], ["1", "completed"])
        await withinDeadline("Close session") { await client.close() }
    }

    func testResumeInAnotherFolderFailsAndStopsTheServer() async throws {
        let server = try MockServer(#"""
        resumed({"threadId":"t","excludeTurns":True}, cwd="/")
        time.sleep(60)
        """#)
        defer { try? server.remove() }
        do {
            _ = try await server.client().resume(threadID: "t", worktree: server.folder, settings: ModelSettings(model: nil, effort: nil))
            XCTFail("Unexpected success")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Codex did not open the selected folder.")
        }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertTrue(try server.hasExited())
    }
}
