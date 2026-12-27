import AppKit
import SwiftUI
import XCTest
@testable import Quetzal

/// A window that can be ordered in where no screen shows it. macOS would move another one back onto a screen.
private final class OffScreenWindow: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@MainActor
final class ChatViewTests: XCTestCase {
    private let none = NSRange(location: NSNotFound, length: 0)
    private let suite = UUID().uuidString
    private lazy var store = UserDefaults(suiteName: suite)!
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        store.removePersistentDomain(forName: suite)
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for the chat.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Puts view in a window that isn't on screen, with settings of its own.
    private func host(_ view: some View, width: CGFloat = 700) {
        let window = OffScreenWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 600), styleMask: [.titled],
                                     backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view.frame(width: width, height: 600).defaultAppStorage(store))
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
        /// Moves the visible part as dragging the scroller's knob does. A scroll wheel event would only scroll in the next
        /// frame, which may not come while the display is off.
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

        try await drag(to: offset() - 60)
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

    // MARK: Composer

    private struct ComposerView: View {
        var canSend = true
        var onSend: () -> Void = {}
        @State private var text = ""

        var body: some View {
            VStack {
                MessageInput(provider: .codex, text: $text, isEditable: true,
                             action: .send(enabled: canSend, help: "Send", perform: onSend))
                Spacer()
            }
        }
    }

    private var composerField: NSTextField? {
        views(NSTextField.self, in: window?.contentView).first(where: \.isEditable)
    }

    /// Focuses the composer in the window and types text in it.
    private func editComposer(typing text: String = "") async throws -> NSTextView {
        try await waitFor { self.composerField != nil }
        window?.makeFirstResponder(composerField)
        let editor = try XCTUnwrap(window?.firstResponder as? NSTextView)
        if !text.isEmpty { editor.insertText(text, replacementRange: none) }
        try await settle()
        return editor
    }

    private func returnKey(_ modifiers: NSEvent.ModifierFlags = [], isKeypad: Bool = false) throws -> NSEvent {
        let characters = isKeypad ? "\u{3}" : "\r"
        return try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: isKeypad ? modifiers.union(.numericPad) : modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: try XCTUnwrap(window).windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: isKeypad ? 76 : 36))
    }

    func testReturnInsertsANewlineInTheChat() async throws {
        let (session, _, _) = try await showConversation(exchanges: 1, on: FakeTerminalConnection())
        let phase = session.phase, messages = session.messages.count
        let editor = try await editComposer(typing: "hello")
        XCTAssertTrue(session.canSend)
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        window?.sendEvent(try returnKey())
        try await settle()
        XCTAssertEqual(editor.string, "he\nllo")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0))
        XCTAssertEqual(session.draft, "he\nllo")
        XCTAssertEqual(session.messages.count, messages)
        XCTAssertEqual(session.phase, phase)
    }

    func testReturnInsertsANewlineOnTheSetupScreen() async throws {
        let state = WorktreeSessionStart(namer: .fallbackOnly)
        host(StartView(state: state, session: ChatSession(namer: .fallbackOnly),
                       repositories: UIFixture(arguments: ["--ui-fixture", "no-repository"])!.makeRepositories(),
                       onOpen: { _ in }, isInUseElsewhere: { _ in false },
                       onWorktreesChanged: { _, _ in }, onStarted: { _, _ in (nil, nil) }))
        let editor = try await editComposer(typing: "hello")
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        window?.sendEvent(try returnKey())
        try await settle()
        XCTAssertEqual(editor.string, "he\nllo")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0))
        XCTAssertEqual(state.draft, "he\nllo")
        XCTAssertFalse(state.isStarting)
    }

    func testReturnReplacesTheSelectedText() async throws {
        host(ComposerView())
        let editor = try await editComposer(typing: "hello world")
        editor.setSelectedRange(NSRange(location: 2, length: 5))
        window?.sendEvent(try returnKey())
        try await settle()
        XCTAssertEqual(editor.string, "he\norld")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0))
    }

    func testReturnWithShiftOrCapsLockAndKeypadEnterInsertANewline() async throws {
        for (name, modifiers, isKeypad) in [("Shift", NSEvent.ModifierFlags.shift, false), ("Caps Lock", .capsLock, false),
                                            ("Keypad", [], true)] {
            host(ComposerView())
            let editor = try await editComposer(typing: "ab")
            window?.sendEvent(try returnKey(modifiers, isKeypad: isKeypad))
            try await settle()
            XCTAssertEqual(editor.string, "ab\n", name)
            XCTAssertEqual(editor.selectedRange(), NSRange(location: 3, length: 0), name)
        }
    }

    func testReturnThatTheInputMethodDoesntUseInsertsANewline() async throws {
        host(ComposerView())
        let editor = try await editComposer(typing: "see you ")
        let prediction = NSAttributedString(string: "tomorrow", attributes: [NSAttributedString.Key("NSTextCompletion"): true])
        editor.setMarkedText(prediction, selectedRange: NSRange(location: 0, length: 0), replacementRange: none)
        XCTAssertTrue(editor.hasMarkedText())
        window?.sendEvent(try returnKey())
        XCTAssertFalse(editor.isFieldEditor, "The input method must get the key before a newline is inserted.")
        try await settle()
        XCTAssertEqual(editor.string, "see you \n")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 9, length: 0))
        XCTAssertTrue(editor.isFieldEditor)
        XCTAssertTrue(window?.firstResponder === editor)
    }

    func testConfirmingAConversionInsertsOnlyItsText() async throws {
        host(ComposerView())
        let editor = try await editComposer(typing: "ab")
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        // The state in which an input method that uses Return confirms the conversion.
        editor.isFieldEditor = false
        editor.insertText("日本", replacementRange: none)
        editor.isFieldEditor = true
        try await settle()
        XCTAssertEqual(editor.string, "ab日本")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 4, length: 0))
    }

    func testReturnAfterConfirmingAConversionInsertsANewline() async throws {
        host(ComposerView())
        let editor = try await editComposer(typing: "ab")
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: none)
        editor.insertText("日本", replacementRange: none)
        window?.sendEvent(try returnKey())
        try await settle()
        XCTAssertEqual(editor.string, "ab日本\n")
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 5, length: 0))
    }

    func testComposerGrowsToSixLinesAndThenScrolls() async throws {
        host(ComposerView())
        let editor = try await editComposer()
        func height(afterReturns count: Int) async throws -> CGFloat {
            for _ in 0..<count { window?.sendEvent(try returnKey()) }
            try await settle()
            return try XCTUnwrap(composerField).frame.height
        }
        let two = try await height(afterReturns: 1)
        let six = try await height(afterReturns: 4)
        XCTAssertGreaterThan(six, two)
        let ten = try await height(afterReturns: 4)
        XCTAssertEqual(ten, six, accuracy: 1)
        XCTAssertEqual(editor.string, String(repeating: "\n", count: 9))
        XCTAssertGreaterThan(editor.bounds.height, editor.visibleRect.height + 1)
        XCTAssertEqual(editor.visibleRect.maxY, editor.bounds.maxY, accuracy: 2, "The cursor at the end must be in view.")
    }

    func testOnlyCommandReturnSends() async throws {
        for canSend in [true, false] {
            var sent = 0
            host(ComposerView(canSend: canSend, onSend: { sent += 1 }))
            let editor = try await editComposer(typing: "hello")
            _ = window?.performKeyEquivalent(with: try returnKey(.command))
            try await settle()
            XCTAssertEqual(sent, canSend ? 1 : 0)
            XCTAssertEqual(editor.string, "hello")
            window?.sendEvent(try returnKey())
            try await settle()
            XCTAssertEqual(sent, canSend ? 1 : 0, "Return must not send.")
        }
    }

    // MARK: Scrolling

    /// Shows a closed session whose history has the given number of exchanges and then a response that ends with a command.
    private func showConversation(exchanges: Int, on connection: FakeTerminalConnection, width: CGFloat = 700) async throws
        -> (session: ChatSession, block: CommandBlock, client: ControlledAgentClient) {
        let client = ControlledAgentClient()
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread", worktree: "/temporary/work", name: "Name")
        let history = (0..<exchanges).flatMap { [HistoryEntry.user("Question \($0)"), .agent("Answer \($0)\nin two lines.")] }
            + [.agent("Run this:\n\n```sh\nls\n```")]
        let session = ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                                  connect: { _, _ in client }, readHistory: { _, _, _ in history },
                                  makeCommand: { _ in connection }, findExecutable: { _ in URL(fileURLWithPath: "/usr/bin/false") })
        host(ChatView(session: session), width: width)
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

    // MARK: Thinking and tool calls

    private func key(_ item: String) -> ItemKey { ItemKey(thread: "thread", turn: "turn", item: item) }

    private func call(_ command: String, _ status: ToolCall.Status = .running, result: String = "") -> ToolCall {
        var call = ToolCall(name: "Bash", arguments: .object(["command": .string(command)]), worktree: nil)
        call.status = status
        call.result = ToolText(endOf: result)
        return call
    }

    /// Shows a session that runs a turn after the given number of exchanges, whose answers differ in height.
    private func showTurn(exchanges: Int) async throws -> (session: ChatSession, client: ControlledAgentClient) {
        let client = ControlledAgentClient()
        let record = SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread", worktree: "/temporary/work", name: "Name")
        let history = (0..<exchanges).flatMap { index in
            [HistoryEntry.user("Question \(index)"),
             .agent(Array(repeating: "Answer \(index) takes a line.", count: [1, 4, 2, 9][index % 4]).joined(separator: "\n\n"))]
        }
        let session = ChatSession(restoring: record, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly,
                                  connect: { _, _ in client }, readHistory: { _, _, _ in history })
        host(ChatView(session: session))
        try await waitFor { session.history == .live && self.conversation != nil }
        let sending = Task { await session.send("more", executable: { _ in .found(URL(fileURLWithPath: "/usr/bin/false")) }) }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        try await settle()
        return (session, client)
    }

    /// Conversations that fit, that a few rows make overflow, and long ones.
    private static let lengths = [0, 1, 2, 3, 12, 13]

    /// A row is found by the progress indicator of its running tool call, which is further to the right the longer the
    /// command is. Its position is that of the title on screen, unlike the conversation's height, which is an estimate.
    private enum Title { case opened, last }

    private func frame(of title: Title) -> NSRect? {
        let range: ClosedRange<CGFloat> = title == .opened ? 150...300 : 301...600
        return views(NSProgressIndicator.self, in: conversation?.documentView).map { $0.convert($0.bounds, to: nil) }
            .first { range.contains($0.minX) }
    }

    private static func command(_ title: Title) -> String { String(repeating: "a", count: title == .opened ? 20 : 40) }

    /// Whether the row added last is in view.
    private var showsLastRow: Bool {
        guard let conversation, let frame = frame(of: .last) else { return false }
        return conversation.convert(conversation.bounds, to: nil).contains(frame)
    }

    /// Adds running tool calls one after another. The last one is the last row.
    private func addTools(_ count: Int, named name: String, to client: ControlledAgentClient) async throws {
        for index in 1...count {
            client.emit(.tool(key("\(name)\(index)"), call(index == count ? Self.command(.last) : "ls")))
            try await settle()
        }
    }

    /// Ends the last row's tool call, so that frame(of:) finds the next last row.
    private func endTools(_ count: Int, named name: String, from client: ControlledAgentClient) async throws {
        client.emit(.tool(key("\(name)\(count)"), call(Self.command(.last), .finished)))
        try await settle()
    }

    /// Clicks the disclosure triangle in the row with this title.
    private func click(_ title: Title) async throws {
        let frame = try XCTUnwrap(frame(of: title)), window = try XCTUnwrap(window)
        // SwiftUI handles clicks only in a window that is ordered in.
        window.alphaValue = 0
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderBack(nil)
        XCTAssertNil(window.screen)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: Self.padding + 4, y: frame.midY), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)))
        }
        try await Task.sleep(for: .milliseconds(500))
    }

    private func leaves(of view: NSView?) -> [NSView] {
        guard let view else { return [] }
        return view.subviews.isEmpty ? [view] : view.subviews.flatMap { leaves(of: $0) }
    }

    func testActivityStaysInViewAtTheEndOfTheConversation() async throws {
        for exchanges in Self.lengths {
            let (session, client) = try await showTurn(exchanges: exchanges)
            try await addTools(5, named: "a", to: client)
            XCTAssertTrue(showsLastRow, "Tool calls after \(exchanges) exchanges")
            try await endTools(5, named: "a", from: client)

            for count in 1...20 {
                client.emit(.thinking(key("t"), text: (1...count).map { "Thought \($0)" }.joined(separator: "\n"), final: false))
                try await Task.sleep(for: .milliseconds(20))
            }
            try await settle()
            let conversation = try XCTUnwrap(conversation), visible = conversation.convert(conversation.bounds, to: nil)
            // The thinking is the only text this high.
            let thinking = try XCTUnwrap(leaves(of: conversation.documentView).first { $0.frame.height > 200 })
            XCTAssertGreaterThanOrEqual(thinking.convert(thinking.bounds, to: nil).minY, visible.minY,
                                        "Thinking after \(exchanges) exchanges")
            client.emit(.thinking(key("t"), text: "Thought", final: true))
            try await settle()
            try await addTools(3, named: "b", to: client)
            XCTAssertTrue(showsLastRow, "Tool calls after thinking and \(exchanges) exchanges")
            await session.close()
        }
    }

    func testActivityDoesntMoveAConversationScrolledUp() async throws {
        for (exchanges, step) in [(3, 60), (12, 60), (13, 60), (3, 1), (12, 1)] as [(Int, CGFloat)] {
            let (session, client) = try await showTurn(exchanges: exchanges)
            try await addTools(5, named: "a", to: client)
            try await endTools(5, named: "a", from: client)
            let conversation = try XCTUnwrap(conversation)
            for _ in 0..<Int(60 / step) {
                conversation.contentView.scroll(to: NSPoint(x: 0, y: offset - step))
                conversation.reflectScrolledClipView(conversation.contentView)
                try await Task.sleep(for: .milliseconds(15))
            }
            try await settle()
            let before = offset
            client.emit(.thinking(key("t"), text: "One\nTwo", final: false))
            try await settle()
            client.emit(.thinking(key("t"), text: "One\nTwo\nThree", final: true))
            try await addTools(3, named: "b", to: client)
            try await endTools(3, named: "b", from: client)
            XCTAssertEqual(offset, before, accuracy: 1, "\(exchanges) exchanges, \(step) points at a time")

            client.emit(.message(key("m"), text: "Answer", final: true))
            try await settle()
            try await addTools(2, named: "c", to: client)
            XCTAssertTrue(showsLastRow, "A reply must scroll to the end after \(exchanges) exchanges.")
            await session.close()
        }
    }

    func testOpeningARowKeepsItsTitleInPlace() async throws {
        let result = (1...24).map(String.init).joined(separator: "\n")
        for exchanges in Self.lengths {
            for rowsBelow in [0, 2] {
                let message = "\(exchanges) exchanges, \(rowsBelow) rows below"
                let (session, client) = try await showTurn(exchanges: exchanges)
                var opened = call(Self.command(.opened))
                opened.result = ToolText(endOf: result)
                client.emit(.tool(key("opened"), opened))
                try await settle()
                for index in 0..<rowsBelow { client.emit(.tool(key("below\(index)"), call("ls"))) }
                try await settle()
                let title = try XCTUnwrap(frame(of: .opened))
                try await click(.opened)
                XCTAssertTrue(session.messages.contains { $0.isExpanded }, message)
                XCTAssertEqual(try XCTUnwrap(frame(of: .opened)).minY, title.minY, accuracy: 1.5, message)
                for index in 0..<3 {
                    client.emit(.tool(key("later\(index)"), call("ls")))
                    try await settle()
                }
                XCTAssertEqual(try XCTUnwrap(frame(of: .opened)).minY, title.minY, accuracy: 1.5, "Rows added: \(message)")
                await session.close()
            }
        }
    }

    func testFollowingResumesAfterReadingARow() async throws {
        let result = (1...24).map(String.init).joined(separator: "\n")
        for exchanges in Self.lengths {
            // The shortest conversation still fits with the row open, so there is nothing to scroll.
            for way in exchanges == 0 ? ["close", "reply"] : ["scroll", "close", "reply"] {
                let (session, client) = try await showTurn(exchanges: exchanges)
                var opened = call(Self.command(.opened))
                opened.result = ToolText(endOf: result)
                client.emit(.tool(key("opened"), opened))
                try await settle()
                try await click(.opened)
                XCTAssertTrue(session.messages.contains { $0.isExpanded })
                switch way {
                case "scroll":
                    try await addTools(2, named: "a", to: client)
                    try await endTools(2, named: "a", from: client)
                    try await scrollToEnd()
                case "close":
                    try await click(.opened)
                    XCTAssertFalse(session.messages.contains { $0.isExpanded })
                default:
                    client.emit(.message(key("m"), text: "Answer", final: true))
                    try await settle()
                }
                try await addTools(4, named: "b", to: client)
                XCTAssertTrue(showsLastRow, "\(way) after \(exchanges) exchanges")
                await session.close()
            }
        }
    }

    func testToolResultIsAtMostTwelveLinesHighAndStartsAtItsTop() async throws {
        var heights: [CGFloat] = []
        for lines in [12, 40] {
            let (session, client) = try await showTurn(exchanges: 0)
            client.emit(.tool(key("a"), call("ls", .finished, result: (1...lines).map(String.init).joined(separator: "\n"))))
            try await waitFor { session.messages.count == 2 }
            session.setExpanded(true, message: session.messages[1].id)
            try await settle()
            let texts = verticalScrollViews(in: conversation?.documentView)
            XCTAssertEqual(texts.count, 2, "The input and the result")
            let shown = try XCTUnwrap(texts.last).contentView.bounds
            XCTAssertEqual(shown.minY, 0, accuracy: 1)
            heights.append(shown.height)
            await session.close()
        }
        XCTAssertGreaterThan(heights[0], 100)
        XCTAssertEqual(heights[1], heights[0], accuracy: 2)
    }

    func testAProgressIndicatorIsAboveTheComposerOnlyWhileARequestRuns() async throws {
        let client = ControlledAgentClient()
        let session = ChatSession(namer: .fallbackOnly, connect: { _, _ in client })
        let starting = Task {
            await session.start(worktree: URL(fileURLWithPath: "/temporary/work"), settings: ModelSettings(model: nil, effort: nil),
                                executable: URL(fileURLWithPath: "/usr/bin/false"), title: "Name")
        }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
        host(ChatView(session: session))
        func indicators() -> Int { views(NSProgressIndicator.self, in: window?.contentView).count }
        try await settle()
        XCTAssertEqual(indicators(), 0)

        let sending = Task { await session.send("Hi") }
        _ = await client.waitForTurn()
        try await settle()
        XCTAssertEqual(session.phase, .sending)
        XCTAssertEqual(indicators(), 0)
        await client.resumeTurn(.success("turn"))
        _ = await sending.value
        try await settle()
        XCTAssertEqual(session.phase, .running)
        XCTAssertEqual(indicators(), 1)
        client.emit(.message(key("m"), text: "Answer", final: true))
        try await settle()
        XCTAssertEqual(indicators(), 1, "It stays until the request ends.")

        await session.interrupt()
        try await settle()
        XCTAssertEqual(session.phase, .interrupting)
        XCTAssertEqual(indicators(), 0)
        client.emit(.completed(thread: "thread", turn: "turn", status: "interrupted", error: nil))
        try await waitFor { session.phase == .ready }
        try await settle()
        XCTAssertEqual(indicators(), 0)
        await session.close()
    }

    // MARK: Text width

    /// Shows a conversation that ends with a command and its two lines of output, at the Full text width.
    private func showOutput(exchanges: Int, width: CGFloat) async throws -> ChatSession {
        store.set(ChatTextWidth.full.rawValue, forKey: ChatTextWidth.key)
        let connection = FakeTerminalConnection()
        let (session, block, _) = try await showConversation(exchanges: exchanges, on: connection, width: width)
        session.run(block)
        connection.write("1\r\n2")
        try await waitFor { session.commands[block.id]?.output.text == "1\n2" }
        try await settle()
        return session
    }

    private func choose(_ width: ChatTextWidth) async throws {
        store.set(width.rawValue, forKey: ChatTextWidth.key)
        try await settle()
    }

    /// The frames of the last output and the composer's text field in the window, with the end of the conversation in view.
    private func measure() async throws -> (output: NSRect, composer: NSRect) {
        try await scrollToEnd()
        let output = try XCTUnwrap(verticalScrollViews(in: conversation?.documentView).last)
        let composer = try XCTUnwrap(composerField)
        return (output.convert(output.bounds, to: nil), composer.convert(composer.bounds, to: nil))
    }

    func testConversationAndComposerLineUpInTheCenter() async throws {
        let paneWidth: CGFloat = 1400
        for exchanges in [0, 30] {
            for (style, styleName) in [(NSScroller.Style.legacy, "legacy"), (.overlay, "overlay")] {
                let session = try await showOutput(exchanges: exchanges, width: paneWidth)
                // The style of the Mac's setting would decide otherwise whether the scroll bar takes up space. The
                // conversation is only laid out for the new style once the text width changes.
                conversation?.scrollerStyle = style
                let full = try await measure()
                let inset = full.output.minX - full.composer.minX
                for width in [ChatTextWidth.narrow, .normal, .wide] {
                    let name = "\(width), \(exchanges) exchanges, \(styleName) scroll bar"
                    try await choose(width)
                    let (output, composer) = try await measure()
                    let left = (paneWidth - width.maxWidth) / 2
                    XCTAssertEqual(composer.minX, left, accuracy: 1, name)
                    XCTAssertEqual(output.minX, left + inset, accuracy: 1, name)
                    XCTAssertEqual(output.maxX, left + width.maxWidth - inset, accuracy: 1, name)
                    if exchanges > 0, style == .legacy {
                        XCTAssertLessThan(try XCTUnwrap(conversation).contentView.frame.width, paneWidth - 1,
                                          "The scroll bar must take up space: \(name)")
                    }
                }
                await session.closeKeepingRecord()
            }
        }
    }

    func testFullFillsThePane() async throws {
        for paneWidth: CGFloat in [700, 1400] {
            let session = try await showOutput(exchanges: 0, width: paneWidth)
            let (output, composer) = try await measure()
            XCTAssertEqual(composer.minX, Self.padding, accuracy: 1, "\(paneWidth)")
            XCTAssertEqual(output.minX, paneWidth - output.maxX, accuracy: 1, "\(paneWidth)")
            await session.closeKeepingRecord()
        }
    }

    func testTextWidthDoesntChangeANarrowPane() async throws {
        for exchanges in [0, 30] {
            let session = try await showOutput(exchanges: exchanges, width: 640)
            let full = try await measure()
            for width in [ChatTextWidth.narrow, .normal, .wide] {
                try await choose(width)
                let (output, composer) = try await measure()
                for (frame, expected) in [(output, full.output), (composer, full.composer)] {
                    let name = "\(width), \(exchanges) exchanges"
                    XCTAssertEqual(frame.minX, expected.minX, accuracy: 1, name)
                    XCTAssertEqual(frame.maxX, expected.maxX, accuracy: 1, name)
                    XCTAssertEqual(frame.minY, expected.minY, accuracy: 1, name)
                    XCTAssertEqual(frame.maxY, expected.maxY, accuracy: 1, name)
                }
            }
            await session.closeKeepingRecord()
        }
    }

    func testScrollViewSpansThePane() async throws {
        store.set(ChatTextWidth.narrow.rawValue, forKey: ChatTextWidth.key)
        _ = try await showConversation(exchanges: 0, on: FakeTerminalConnection(), width: 1400)
        let conversation = try XCTUnwrap(conversation)
        XCTAssertEqual(conversation.convert(conversation.bounds, to: nil).width, 1400, accuracy: 1)
    }

    func testChangingTheTextWidthKeepsTheComposersTextAndFocus() async throws {
        store.set(ChatTextWidth.full.rawValue, forKey: ChatTextWidth.key)
        let (session, _, _) = try await showConversation(exchanges: 1, on: FakeTerminalConnection(), width: 1400)
        let editor = try await editComposer(typing: "hello")
        let full = try XCTUnwrap(composerField).frame.width
        try await choose(.narrow)
        XCTAssertEqual(try XCTUnwrap(composerField).frame.width, full - (1400 - 2 * Self.padding - 640), accuracy: 1)
        XCTAssertTrue(window?.firstResponder === editor)
        XCTAssertEqual(editor.string, "hello")
        XCTAssertEqual(session.draft, "hello")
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
