import XCTest
@testable import Quetzal

final class ToolCallTests: XCTestCase {
    private func json(_ text: String) throws -> JSON {
        try JSONDecoder().decode(JSON.self, from: Data(text.utf8))
    }

    private func call(_ arguments: String, worktree: URL? = nil) throws -> ToolCall {
        ToolCall(name: "Tool", arguments: try json(arguments), worktree: worktree)
    }

    func testSummaryUsesTheArgumentThatNamesTheTarget() throws {
        for key in ["command", "file_path", "notebook_path", "pattern", "query", "url", "skill", "description", "prompt"] {
            XCTAssertEqual(try call(#"{"a":"other","\#(key)":"value"}"#).summary, "value", key)
        }
        XCTAssertEqual(try call(#"{"command":"ls","description":"List files"}"#).summary, "ls")
        XCTAssertEqual(try call(#"{"command":" ","description":"List files"}"#).summary, "List files")
        XCTAssertEqual(try call(#"{"command":["ls"],"description":"List files"}"#).summary, "List files")
    }

    func testSummaryOfOtherArguments() throws {
        XCTAssertEqual(try call(#"{"b":[1,"a/b"],"a":true}"#).summary, #"{"a":true,"b":[1,"a/b"]}"#)
        for empty in ["{}", "null"] {
            XCTAssertEqual(try call(empty).summary, "")
            XCTAssertEqual(try call(empty).input.text, "")
        }
    }

    func testSummaryIsOneShortLine() throws {
        XCTAssertEqual(try call(#"{"command":"\n  ls\npwd"}"#).summary, "ls…")
        XCTAssertEqual(try call(#"{"command":"\#(String(repeating: "a", count: 200))"}"#).summary, String(repeating: "a", count: 200))
        XCTAssertEqual(try call(#"{"command":"\#(String(repeating: "a", count: 201))"}"#).summary, String(repeating: "a", count: 199) + "…")
    }

    func testPathsInTheWorktreeAreRelative() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let worktree = folder.appendingPathComponent("tree"), link = folder.appendingPathComponent("link")
        try manager.createDirectory(at: worktree, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        try manager.createSymbolicLink(at: link, withDestinationURL: worktree)
        let pointer = try XCTUnwrap(realpath(worktree.path, nil))
        defer { free(pointer) }
        let real = String(cString: pointer)

        func summary(_ key: String, _ path: String, in worktree: URL) throws -> String {
            try call(#"{"\#(key)":"\#(path)"}"#, worktree: worktree).summary
        }
        XCTAssertEqual(try summary("file_path", worktree.path + "/a/b.swift", in: worktree), "a/b.swift")
        XCTAssertEqual(try summary("notebook_path", worktree.path + "/a.ipynb", in: worktree), "a.ipynb")
        XCTAssertEqual(try summary("file_path", real + "/a.swift", in: link), "a.swift")
        XCTAssertEqual(try summary("file_path", worktree.path + "-other/a.swift", in: worktree), worktree.path + "-other/a.swift")
        XCTAssertEqual(try summary("file_path", "/etc/hosts", in: worktree), "/etc/hosts")
        XCTAssertEqual(try summary("command", worktree.path + "/run", in: worktree), worktree.path + "/run")
        XCTAssertEqual(try call(#"{"file_path":"\#(worktree.path)/a"}"#, worktree: worktree).input.text, "file_path: \(worktree.path)/a")
    }

    func testInputShowsEveryArgument() throws {
        XCTAssertEqual(try call(#"{"timeout":5,"command":"ls\npwd","description":"List"}"#).input.text,
                       "$ ls\npwd\ndescription: List\ntimeout: 5")
        XCTAssertEqual(try call(#"{"new":"a\nb","edits":[{"x":"/"}],"all":false}"#).input.text,
                       "all: false\nedits: [{\"x\":\"/\"}]\nnew:\na\nb")
    }

    func testResultText() throws {
        XCTAssertEqual(ToolCall.resultText(.string("text")), "text")
        XCTAssertEqual(ToolCall.resultText(try json(#"""
        [{"type":"text","text":"a"},{"type":"image","source":{"data":"AAAA"}},{"type":"resource","resource":{"text":"b"}},{"x":1}]
        """#)), "a\n[image]\nb")
        for other in ["null", "{}", "[]", "3"] { XCTAssertEqual(ToolCall.resultText(try json(other)), "") }
    }

    func testLongTextIsCut() {
        let fitting = String(repeating: "a", count: ToolText.limit)
        for text in [ToolText(startOf: fitting), ToolText(endOf: fitting)] {
            XCTAssertEqual(text.text, fitting)
            XCTAssertFalse(text.isShortened)
        }
        let input = ToolText(startOf: fitting + "b"), result = ToolText(endOf: "b" + fitting)
        XCTAssertEqual([input.text, result.text], [fitting, fitting])
        XCTAssertTrue(input.isShortened && result.isShortened)
    }
}
