import AppKit
import SwiftUI
import XCTest
@testable import Quetzal

@MainActor
final class ChatViewTests: XCTestCase {
    private let none = NSRange(location: NSNotFound, length: 0)
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for the chat.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Puts view in a window that isn't on screen.
    private func host(_ view: some View) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 600), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: 700, height: 600))
        self.window = window
    }

    private func views<View: NSView>(_ type: View.Type, in view: NSView?) -> [View] {
        guard let view else { return [] }
        return (view as? View).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    func testSendingAResultKeepsFocusAndTheTextBeingConverted() async throws {
        let client = ControlledAgentClient(), connection = FakeTerminalConnection()
        let session = ChatSession(namer: .fallbackOnly, connect: { _, _ in client }, makeCommand: { _ in connection })
        let starting = Task {
            await session.start(worktree: URL(fileURLWithPath: "/temporary/work"), settings: ModelSettings(model: nil, effort: nil),
                                executable: URL(fileURLWithPath: "/usr/bin/false"), title: "Name")
        }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        client.emit(.message(ItemKey(thread: "thread", turn: "t", item: "i"), text: "```sh\nls\n```", final: true))
        client.emit(.completed(thread: "thread", turn: "t", status: "completed", error: nil))
        try await waitFor { session.phase == .ready && session.messages.count == 1 }
        guard case .command(let block)? = session.messages[0].content?.segments.first else { return XCTFail("No command") }

        host(ChatView(session: session))
        try await waitFor { self.views(NSTextField.self, in: self.window?.contentView).contains(where: \.isEditable) }
        let field = try XCTUnwrap(views(NSTextField.self, in: window?.contentView).first(where: \.isEditable))
        window?.makeFirstResponder(field)
        let editor = try XCTUnwrap(window?.firstResponder as? NSTextView)
        editor.insertText("typed ", replacementRange: none)
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        func check(_ text: String, line: UInt = #line) async throws {
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertTrue(window?.firstResponder === editor, "The composer must keep focus.", line: line)
            XCTAssertTrue(editor.hasMarkedText(), line: line)
            XCTAssertEqual(editor.string, text, line: line)
        }
        session.run(block)
        try await check("typed にほん")
        connection.end(.status(1))
        _ = await client.waitForTurn()
        XCTAssertEqual(session.phase, .sending)
        try await check("typed にほん")
        editor.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0), replacementRange: none)
        await client.resumeTurn(.failure(CodexFailure("Busy")))
        try await waitFor { session.notice == "Busy" }
        try await check("typed にほんご")
        editor.insertText("日本語", replacementRange: none)
        try await waitFor { session.draft == "typed 日本語" }
        await session.close()
    }

    func testOutputIsAtMostTwelveLinesHighAndStaysAtItsEnd() async throws {
        let connection = FakeTerminalConnection()
        let block = CommandBlock(id: CommandBlock.ID(message: UUID(), script: "ls", occurrence: 0))
        let run = CommandRun(block: block, worktree: URL(fileURLWithPath: "/temporary/work"), connection: connection, onEnd: { _ in })
        host(VStack {
            CommandBlockView(block: block, run: run, onRun: {}, onOpen: { _ in })
            Spacer()
        })
        func scroll() -> NSScrollView? { views(NSScrollView.self, in: window?.contentView).first }
        func height() -> CGFloat { scroll()?.contentView.bounds.height ?? 0 }
        func isAtEnd() -> Bool {
            guard let scroll = scroll(), let document = scroll.documentView else { return false }
            return abs(scroll.contentView.bounds.maxY - document.frame.height) < 2
        }
        connection.write((1...2).map { "\($0)\r\n" }.joined())
        try await waitFor { height() > 10 }
        let two = height()
        connection.write((3...12).map { "\($0)\r\n" }.joined())
        try await waitFor { abs(height() - two * 6) < 6 }
        let twelve = height()
        for lines in [13...40, 41...60] {
            connection.write(lines.map { "\($0)\r\n" }.joined())
            try await waitFor { run.output.text.hasSuffix("\n\(lines.upperBound)") }
            try await waitFor { isAtEnd() }
            XCTAssertEqual(height(), twelve, accuracy: 1)
        }
        connection.write("61")
        connection.end(.status(0))
        XCTAssertTrue(run.output.text.hasSuffix("\n61"))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(isAtEnd())
    }

    func testCloseMessages() {
        let request = "This session is running a request or waiting for approval. Closing it stops Codex and ends that request. "
            + "The session stays in the sidebar, and sending a message resumes it."
        XCTAssertEqual(ContentView.closeMessage(provider: "Codex", runsRequest: true, runsCommand: false), request)
        XCTAssertEqual(ContentView.closeMessage(provider: "Codex", runsRequest: true, runsCommand: true),
                       request + " Closing it also stops the command running in this session.")
        XCTAssertEqual(ContentView.closeMessage(provider: "Codex", runsRequest: false, runsCommand: true),
                       "A command is running in this session. Closing it stops the command, and its result isn't sent. "
                       + "The session stays in the sidebar, and sending a message resumes it.")
    }

    func testRemoveMessages() {
        func message(session: Bool, sessionCommand: Bool = false, terminals: Bool = false, terminalCommand: Bool = false) -> String {
            ContentView.removeMessage(hasSession: session, sessionRunsCommand: sessionCommand, hasTerminals: terminals,
                                      terminalRunsCommand: terminalCommand)
        }
        let session = "A session is running or starting in this repository. Removing it stops those sessions. They return with "
            + "their history when you open the repository again. The folder isn't changed, except that a startup that is "
            + "stopped removes the branch and worktree it created."
        let commands = " Commands running in those sessions are stopped too."
        XCTAssertEqual(message(session: true), session)
        XCTAssertEqual(message(session: true, terminals: true), session + " Removing it also closes its terminals.")
        XCTAssertEqual(message(session: true, sessionCommand: true), session + commands)
        XCTAssertEqual(message(session: true, sessionCommand: true, terminals: true, terminalCommand: true),
                       session + commands + " Removing it also closes its terminals and ends the commands running in them.")
        XCTAssertEqual(message(session: false, terminals: true, terminalCommand: true),
                       "A command is running in a terminal of this repository. Removing it closes its terminals and ends those "
                       + "commands. The folder isn't changed.")
    }
}
