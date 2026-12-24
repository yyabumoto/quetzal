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

    private func verticalScrollViews(in view: NSView?) -> [NSScrollView] {
        views(NSScrollView.self, in: view).filter(\.hasVerticalScroller)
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
        func scroll() -> NSScrollView? { verticalScrollViews(in: window?.contentView).first }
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

    func testOutputFollowsAgainAfterTheUserScrollsBackToItsEnd() async throws {
        let connection = FakeTerminalConnection()
        let block = CommandBlock(id: CommandBlock.ID(message: UUID(), script: "ls", occurrence: 0))
        let run = CommandRun(block: block, worktree: URL(fileURLWithPath: "/temporary/work"), connection: connection, onEnd: { _ in })
        host(VStack {
            CommandBlockView(block: block, run: run, onRun: {}, onOpen: { _ in })
            Spacer()
        })
        func scroll() -> NSScrollView? { verticalScrollViews(in: window?.contentView).first }
        func offset() -> CGFloat { scroll()?.contentView.bounds.minY ?? -1 }
        func hiddenHeight() -> CGFloat {
            guard let scroll = scroll(), let document = scroll.documentView else { return .infinity }
            return document.frame.height - scroll.contentView.bounds.maxY
        }
        /// Turns the scroll wheel up by lines.
        func scrollUp(lines: Int32) async throws {
            let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines,
                                              wheel2: 0, wheel3: 0))
            try XCTUnwrap(scroll()).scrollWheel(with: try XCTUnwrap(NSEvent(cgEvent: event)))
            try await settle()
        }
        /// Moves the visible part as dragging the scroller's knob does.
        func drag(to offset: CGFloat) async throws {
            let scroll = try XCTUnwrap(scroll())
            scroll.contentView.scroll(to: NSPoint(x: 0, y: offset))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await settle()
        }
        var written = 0
        func write(_ count: Int) async throws {
            let lines = (written + 1)...(written + count)
            written += count
            connection.write(lines.map { "\($0)\r\n" }.joined())
            try await waitFor { run.output.text.hasSuffix("\n\(lines.upperBound)") }
            try await settle()
        }
        try await write(40)
        XCTAssertLessThan(hiddenHeight(), 2)

        try await scrollUp(lines: 6)
        let scrolledUp = offset()
        XCTAssertGreaterThan(hiddenHeight(), 30)
        try await write(5)
        XCTAssertEqual(offset(), scrolledUp, accuracy: 1, "Output that the user scrolled up in must stay where it is.")

        try await drag(to: offset() + hiddenHeight())
        XCTAssertLessThan(hiddenHeight(), 2)
        for _ in 0..<3 {
            try await write(5)
            XCTAssertLessThan(hiddenHeight(), 2, "Output scrolled back to its end must follow it again.")
        }

        try await drag(to: offset() - 60)
        let draggedUp = offset()
        try await write(5)
        XCTAssertEqual(offset(), draggedUp, accuracy: 1, "Output that the user dragged up in must stay where it is.")

        try await drag(to: offset() + hiddenHeight())
        connection.write("\(written + 1)")
        connection.end(.status(0))
        try await settle()
        XCTAssertLessThan(hiddenHeight(), 2)
    }

    // MARK: Scrolling

    /// Shows a closed session whose history has the given number of exchanges and then a response that ends with a command.
    private func showConversation(exchanges: Int, on connection: FakeTerminalConnection) async throws
        -> (session: ChatSession, block: CommandBlock, client: ControlledAgentClient) {
        let client = ControlledAgentClient()
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread", worktree: "/temporary/work", name: "Name")
        let history = (0..<exchanges).flatMap { [HistoryEntry.user("Question \($0)"), .agent("Answer \($0)\nin two lines.")] }
            + [.agent("Run this:\n\n```sh\nls\n```")]
        let session = ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                                  connect: { _, _ in client }, readHistory: { _, _, _ in history },
                                  makeCommand: { _ in connection }, findExecutable: { _ in URL(fileURLWithPath: "/usr/bin/false") })
        host(ChatView(session: session))
        try await waitFor { session.history == .live && self.conversation != nil }
        try await settle()
        guard case .command(let block)? = session.messages.last?.content?.segments.last else { throw CodexFailure("No command") }
        return (session, block, client)
    }

    /// The default padding below the conversation.
    private static let padding: CGFloat = 16
    /// The spacing above the status line and its height.
    private static let statusHeight: CGFloat = 24

    /// The scroll view of the conversation, which contains those of the outputs.
    private var conversation: NSScrollView? { verticalScrollViews(in: window?.contentView).first }
    private var offset: CGFloat { conversation?.contentView.bounds.minY ?? -1 }
    /// How far the end of the conversation is below the visible part.
    private var hiddenHeight: CGFloat {
        guard let conversation, let document = conversation.documentView else { return .infinity }
        return document.frame.height - conversation.contentView.bounds.maxY
    }

    /// How far the end of the last output is above the bottom of the visible part. Measured on the output itself, because
    /// the conversation's height is an estimate until its rows are laid out.
    private var roomBelowOutput: CGFloat {
        guard let conversation else { return -.infinity }
        let bottom = conversation.convert(conversation.bounds, to: nil).minY
        let outputs = verticalScrollViews(in: conversation.documentView).map { $0.convert($0.bounds, to: nil).minY }
        return (outputs.min() ?? -.infinity) - bottom
    }

    private func scroll(to offset: CGFloat) async throws {
        let conversation = try XCTUnwrap(conversation)
        conversation.contentView.scroll(to: NSPoint(x: 0, y: offset))
        conversation.reflectScrolledClipView(conversation.contentView)
        try await settle()
    }

    private func scrollToEnd() async throws {
        // Rows that weren't shown yet get their real heights on the way.
        for _ in 0..<5 where hiddenHeight > 1 { try await scroll(to: offset + hiddenHeight) }
        XCTAssertLessThan(hiddenHeight, 2)
    }

    private func settle() async throws {
        try await Task.sleep(for: .milliseconds(250))
    }

    func testOutputStaysInViewAtTheEndOfTheConversation() async throws {
        for arrives in [false, true] {
            let connection = FakeTerminalConnection()
            var (session, block, client) = try await showConversation(exchanges: 30, on: connection)
            if arrives {
                // The response that suggests the command scrolls to the end.
                let sending = Task { await session.send("more", executable: { _ in .found(URL(fileURLWithPath: "/usr/bin/false")) }) }
                _ = await client.waitForStart()
                await client.resumeStart(.success("thread"))
                _ = await client.waitForTurn()
                await client.resumeTurn(.success("turn"))
                _ = await sending.value
                client.emit(.message(ItemKey(thread: "thread", turn: "turn", item: "i"), text: "Run this:\n\n```sh\npwd\n```", final: true))
                client.emit(.completed(thread: "thread", turn: "turn", status: "completed", error: nil))
                try await waitFor { session.phase == .ready }
                try await settle()
                guard case .command(let new)? = session.messages.last?.content?.segments.last else { return XCTFail("No command") }
                block = new
            } else {
                try await scrollToEnd()
            }
            session.run(block)
            for lines in [1...3, 4...20] {
                connection.write(lines.map { "\($0)\r\n" }.joined())
                try await waitFor { session.commands[block.id]?.output.text.hasSuffix("\(lines.upperBound)") == true }
                try await settle()
                XCTAssertGreaterThan(roomBelowOutput, 0)
            }
            // Stopped, so nothing is sent and no new message moves the conversation.
            await session.commands[block.id]?.stop().value
            try await settle()
            XCTAssertGreaterThan(roomBelowOutput, Self.statusHeight, "The status below the output must be in view too.")
            await session.closeKeepingRecord()
        }
    }

    func testOutputDoesntMoveAConversationScrolledUp() async throws {
        let connection = FakeTerminalConnection()
        let (session, block, client) = try await showConversation(exchanges: 30, on: connection)
        try await scrollToEnd()
        try await scroll(to: offset - 60)
        let before = offset
        session.run(block)
        for lines in [1...3, 4...20] {
            connection.write(lines.map { "\($0)\r\n" }.joined())
            try await waitFor { session.commands[block.id]?.output.text.hasSuffix("\(lines.upperBound)") == true }
            try await settle()
            XCTAssertEqual(offset, before, accuracy: 1)
        }
        // The message for the result still moves to the end.
        connection.end(.status(1))
        _ = await client.waitForStart()
        try await settle()
        XCTAssertLessThan(hiddenHeight, Self.padding + 1)
        await session.close()
    }

    func testConversationStartsAtItsTop() async throws {
        for exchanges in [0, 30] {
            let connection = FakeTerminalConnection()
            let (session, block, _) = try await showConversation(exchanges: exchanges, on: connection)
            XCTAssertEqual(offset, 0, accuracy: 1)
            if exchanges == 0 {
                session.run(block)
                connection.write("1\r\n2")
                try await waitFor { session.commands[block.id]?.output.text == "1\n2" }
                try await settle()
                XCTAssertEqual(offset, 0, accuracy: 1)
            }
            // Reading the history again after Close Session starts at the top too, wherever the conversation was.
            session.run(block)
            try await scrollToEnd()
            await session.closeKeepingRecord()
            try await waitFor { session.history == .live && session.messages.count == exchanges * 2 + 1 }
            try await settle()
            XCTAssertEqual(offset, 0, accuracy: 1)
        }
    }

    func testOutputThatOutgrowsAShortConversationStaysInView() async throws {
        let connection = FakeTerminalConnection()
        let (session, block, _) = try await showConversation(exchanges: 2, on: connection)
        XCTAssertLessThan(hiddenHeight, 0, "The conversation must fit before the command runs.")
        session.run(block)
        connection.write((1...20).map { "\($0)\r\n" }.joined())
        try await waitFor { session.commands[block.id]?.output.text.hasSuffix("20") == true }
        try await settle()
        XCTAssertGreaterThan(offset, 1)
        XCTAssertGreaterThan(roomBelowOutput, 0)
        await session.closeKeepingRecord()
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
        func message(isRepository: Bool = true, session: Bool, sessionCommand: Bool = false, terminals: Bool = false,
                     terminalCommand: Bool = false) -> String {
            ContentView.removeMessage(isRepository: isRepository, hasSession: session, sessionRunsCommand: sessionCommand,
                                      hasTerminals: terminals, terminalRunsCommand: terminalCommand)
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

        let outside = "A session is running or starting in this folder. Removing it stops those sessions. They return with "
            + "their history when you open the folder again before quitting Quetzal. The folder isn't changed."
        XCTAssertEqual(message(isRepository: false, session: true), outside)
        XCTAssertEqual(message(isRepository: false, session: true, terminals: true),
                       outside + " Removing it also closes its terminals.")
        XCTAssertEqual(message(isRepository: false, session: true, sessionCommand: true), outside + commands)
        XCTAssertEqual(message(isRepository: false, session: true, sessionCommand: true, terminals: true, terminalCommand: true),
                       outside + commands + " Removing it also closes its terminals and ends the commands running in them.")
        XCTAssertEqual(message(isRepository: false, session: false, terminals: true, terminalCommand: true),
                       "A command is running in a terminal of this folder. Removing it closes its terminals and ends those "
                       + "commands. The folder isn't changed.")
    }
}
