import XCTest
@testable import Quetzal

final class ClaudeTranscriptTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func lines(_ objects: [Any]) throws -> Data {
        var data = Data()
        for object in objects {
            data += try JSONSerialization.data(withJSONObject: object)
            data.append(10)
        }
        return data
    }

    private func user(_ content: Any, _ extra: [String: Any] = [:]) -> [String: Any] {
        ["type": "user", "uuid": UUID().uuidString, "message": ["role": "user", "content": content]]
            .merging(extra) { $1 }
    }

    private func assistant(_ id: String, _ block: [String: Any], index: Int? = nil, model: String = "claude-test",
                           _ extra: [String: Any] = [:]) -> [String: Any] {
        var line: [String: Any] = ["type": "assistant", "uuid": UUID().uuidString,
                                   "message": ["id": id, "role": "assistant", "model": model, "content": [block]]]
        line["apiBlockIndex"] = index
        return line.merging(extra) { $1 }
    }

    private func assistant(_ id: String, content: Any) -> [String: Any] {
        ["type": "assistant", "uuid": UUID().uuidString,
         "message": ["id": id, "role": "assistant", "model": "claude-test", "content": content]]
    }

    private func text(_ text: String) -> [String: Any] { ["type": "text", "text": text] }

    private let toolUse: [String: Any] = ["type": "tool_use", "id": "t", "name": "Bash", "input": [String: Any]()]

    private func write(_ data: Data, folder: String, session: String) throws {
        let directory = home.appendingPathComponent("projects/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(session).jsonl"))
    }

    func testProjectDirectoryNameReplacesEverythingButLettersAndDigits() throws {
        let worktree = home.appendingPathComponent("c.work_dir/.worktrees/a b", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        let real = String(cString: try XCTUnwrap(realpath(worktree.path, nil)))
        XCTAssertTrue(ClaudeTranscript.projectDirectoryName(for: worktree).hasSuffix("-c-work-dir--worktrees-a-b"))
        XCTAssertEqual(ClaudeTranscript.projectDirectoryName(for: worktree),
                       real.replacingOccurrences(of: "[^A-Za-z0-9]", with: "-", options: .regularExpression))
        XCTAssertEqual(ClaudeTranscript.projectDirectoryName(for: URL(fileURLWithPath: "/nonexistent/a@b+c")),
                       "-nonexistent-a-b-c")
    }

    func testReadsFromTheConfigDirectoryProjectFolder() async throws {
        let worktree = home.appendingPathComponent("work tree", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        try write(lines([user("hello")]), folder: ClaudeTranscript.projectDirectoryName(for: worktree), session: "s1")
        try write(lines([user("elsewhere")]), folder: "-other", session: "s1")
        let history = try await ClaudeTranscript.read(sessionID: "s1", worktree: worktree,
                                                      environment: ["CLAUDE_CONFIG_DIR": home.path])
        XCTAssertEqual(history, [.user("hello")])
    }

    func testLongProjectNamesMatchTheirFirst200Characters() throws {
        let worktree = URL(fileURLWithPath: "/" + String(repeating: "a", count: 230), isDirectory: true)
        let name = ClaudeTranscript.projectDirectoryName(for: worktree)
        XCTAssertGreaterThan(name.count, 200)
        try write(lines([user("long")]), folder: String(name.prefix(200)) + "-1a2b3c", session: "s2")
        let file = ClaudeTranscript.find(sessionID: "s2", worktree: worktree, environment: ["CLAUDE_CONFIG_DIR": home.path])
        XCTAssertEqual(file?.deletingLastPathComponent().lastPathComponent, String(name.prefix(200)) + "-1a2b3c")
    }

    func testFallsBackToAnyProjectFolder() async throws {
        try write(lines([user("moved")]), folder: "-somewhere-else", session: "s3")
        let history = try await ClaudeTranscript.read(sessionID: "s3", worktree: URL(fileURLWithPath: "/nowhere"),
                                                      environment: ["CLAUDE_CONFIG_DIR": home.path])
        XCTAssertEqual(history, [.user("moved")])
    }

    func testConfigDirectoryDefaultsToTheClaudeFolderInTheHomeDirectory() {
        XCTAssertEqual(ClaudeTranscript.configDirectory(environment: [:]),
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true))
        XCTAssertEqual(ClaudeTranscript.configDirectory(environment: ["CLAUDE_CONFIG_DIR": home.path]).path, home.path)
    }

    func testMissingFileFails() async {
        do {
            _ = try await ClaudeTranscript.read(sessionID: "missing", worktree: home, environment: ["CLAUDE_CONFIG_DIR": home.path])
            XCTFail("Unexpected success")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Couldn't find the session file.")
        }
    }

    func testUserTextFromStringsAndTextBlocks() throws {
        let history = try ClaudeTranscript.parse(lines([
            user("plain"),
            user([text("first"), ["type": "image"], text("second")])
        ]))
        XCTAssertEqual(history, [.user("plain"), .user("first\nsecond")])
    }

    func testResponseLinesJoinByMessageIDInBlockOrder() throws {
        let history = try ClaudeTranscript.parse(lines([
            user("question"),
            assistant("m1", ["type": "thinking", "thinking": "hidden", "signature": "s"], index: 0),
            assistant("m1", text("second part"), index: 2),
            user([["type": "tool_result", "tool_use_id": "t", "content": "ok"]]),
            assistant("m1", text("first part"), index: 1),
            assistant("m2", ["type": "tool_use", "id": "t", "name": "Bash", "input": [:]], index: 0),
            assistant("m3", text("done"), index: 0)
        ]))
        XCTAssertEqual(history, [.user("question"), .agent("first part\n\nsecond part"), .agent("done")])
    }

    func testSkipsSidechainsMetaToolResultsSyntheticAndOtherLines() throws {
        let history = try ClaudeTranscript.parse(lines([
            ["type": "session-owner"],
            ["type": "api-request-blob", "message": ["role": "user", "content": "<system-reminder>"]],
            ["type": "api-request-blob", "message": ["role": "system", "content": "environment"]],
            user("caveat", ["isMeta": true]),
            user("subagent prompt", ["isSidechain": true]),
            user("real"),
            assistant("s", text("subagent answer"), ["isSidechain": true]),
            assistant("e", text("API error"), model: "<synthetic>"),
            assistant("a", text("answer")),
            user([["type": "tool_result", "tool_use_id": "t", "content": "ok"]]),
            ["type": "last-prompt"]
        ]))
        XCTAssertEqual(history, [.user("real"), .agent("answer")])
    }

    func testUnparsableLinesAreSkippedButAFileWithoutMessagesFails() throws {
        var data = try lines([user("kept")])
        data += Data("{\"type\":\"assistant\",\"message\":{\"id\":\"cut".utf8)
        XCTAssertEqual(try ClaudeTranscript.parse(data), [.user("kept")])
        XCTAssertThrowsError(try ClaudeTranscript.parse(lines([["type": "queue-operation"]]))) {
            XCTAssertEqual($0.localizedDescription, "Couldn't read the session file.")
        }
        XCTAssertThrowsError(try ClaudeTranscript.parse(Data("not json\n".utf8)))
    }

    func testResponsesWithOnlyKnownTextlessBlocksShowTheUserMessages() throws {
        let thinking: [String: Any] = ["type": "thinking", "thinking": "hidden", "signature": "s"]
        let cases: [(name: String, responses: [[String: Any]])] = [
            ("tool use", [assistant("m", toolUse)]),
            ("thinking", [assistant("m", thinking)]),
            ("redacted thinking", [assistant("m", ["type": "redacted_thinking", "data": "d"])]),
            ("thinking and tool use", [assistant("m", thinking, index: 0), assistant("m", toolUse, index: 1)])
        ]
        for (name, responses) in cases {
            XCTAssertEqual(try ClaudeTranscript.parse(lines([user("question")] + responses)), [.user("question")], name)
        }
    }

    func testResponsesInAnUnknownFormatFail() throws {
        let unknown: [String: Any] = ["type": "unknown", "text": "answer"]
        let cases: [(name: String, responses: [[String: Any]])] = [
            ("string content", [assistant("m", content: "answer")]),
            ("null content", [assistant("m", content: NSNull())]),
            ("empty content", [assistant("m", content: [Any]())]),
            ("block without a type", [assistant("m", ["text": "answer"])]),
            ("string block", [assistant("m", content: ["answer"])]),
            ("unknown type", [assistant("m", unknown)]),
            ("text that isn't a string", [assistant("m", ["type": "text", "text": ["value": "answer"]])]),
            ("tool use and unknown type in one line", [assistant("m", content: [toolUse, unknown])]),
            ("tool use and unknown type in two lines", [assistant("m", toolUse), assistant("m", unknown)])
        ]
        for (name, responses) in cases {
            XCTAssertThrowsError(try ClaudeTranscript.parse(lines([user("question")] + responses)), name) {
                XCTAssertEqual($0.localizedDescription, ClaudeTranscript.unreadableResponses, name)
            }
        }
    }

    func testAConversationWithoutResponsesReads() throws {
        XCTAssertEqual(try ClaudeTranscript.parse(lines([user("only a question")])), [.user("only a question")])
    }

    func testAnUnknownBlockBesideTextKeepsTheConversation() throws {
        let history = try ClaudeTranscript.parse(lines([
            user("question"),
            assistant("m1", text("answer")),
            assistant("m2", ["type": "unknown"])
        ]))
        XCTAssertEqual(history, [.user("question"), .agent("answer")])
    }
}
