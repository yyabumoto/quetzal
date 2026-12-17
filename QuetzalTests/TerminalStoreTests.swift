import XCTest
@testable import Quetzal

@MainActor
final class TerminalStoreTests: XCTestCase {
    private let repository = RepositoryID()
    private let first = UUID(), second = UUID()
    private let a = GitWorktree(directory: URL(fileURLWithPath: "/tmp/quetzal-tests/a", isDirectory: true), isPrunable: false)
    private let b = GitWorktree(directory: URL(fileURLWithPath: "/tmp/quetzal-tests/b", isDirectory: true), isPrunable: false)
    private var connections: [FakeTerminalConnection] = []
    private var startError: TerminalStartError?
    private lazy var store = TerminalStore { [unowned self] in
        let connection = FakeTerminalConnection()
        connection.startError = startError
        connections.append(connection)
        return connection
    }

    private func show(_ worktree: GitWorktree, window: UUID? = nil) throws -> WorktreeTerminal {
        store.show(worktree, from: repository, window: window ?? first)
        return try XCTUnwrap(store.terminal(for: worktree))
    }

    func testShowStartsOneShell() throws {
        XCTAssertFalse(store.isShown(a))
        let terminal = try show(a)
        XCTAssertEqual(connections.map(\.directory), [a.directory])
        XCTAssertEqual(terminal.state, .running)
        XCTAssertTrue(store.isShown(a))
        store.hide(a)
        XCTAssertFalse(store.isShown(a))
        XCTAssertTrue(try show(a) === terminal)
        XCTAssertEqual(connections.count, 1)
        XCTAssertFalse(connections[0].isClosed)
    }

    func testShowsAFailedStart() throws {
        startError = .noShell
        XCTAssertEqual(try show(a).state, .failed(.noShell))
        XCTAssertTrue(store.isShown(a))
        startError = nil
        store.restart(a)
        XCTAssertEqual(store.terminal(for: a)?.state, .running)
    }

    func testWorktreesKeepTheirOwnTerminals() throws {
        let terminalA = try show(a)
        XCTAssertFalse(store.isShown(b))
        let terminalB = try show(b)
        XCTAssertFalse(terminalA === terminalB)
        XCTAssertTrue(store.terminal(for: a) === terminalA)
        XCTAssertTrue(store.isShown(a))
        XCTAssertEqual(connections.map(\.isClosed), [false, false])
    }

    func testASymbolicLinkNamesTheSameTerminal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let real = folder.appendingPathComponent("real", isDirectory: true), link = folder.appendingPathComponent("link")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let terminal = try show(GitWorktree(directory: link, isPrunable: false))
        XCTAssertEqual(terminal.worktree, link)
        XCTAssertTrue(store.terminal(for: GitWorktree(directory: real, isPrunable: false)) === terminal)
    }

    func testOutputAndInput() throws {
        let terminal = try show(a)
        connections[0].write("one\r\n  two \u{1B}[20Gthree\r\n\r\n")
        XCTAssertEqual(terminal.view.visibleText, "one\n  two" + String(repeating: " ", count: 14) + "three")
        terminal.view.send(txt: "ls\r")
        XCTAssertEqual(connections[0].sent, Array("ls\r".utf8))
    }

    func testColorsFollowTheAppearance() throws {
        let view = try show(a).view
        func brightness(_ color: NSColor) throws -> CGFloat { try XCTUnwrap(color.usingColorSpace(.sRGB)).brightnessComponent }
        for (name, isDark) in [(NSAppearance.Name.darkAqua, true), (.aqua, false), (.darkAqua, true)] {
            view.appearance = NSAppearance(named: name)
            XCTAssertEqual(try brightness(view.nativeForegroundColor) > 0.5, isDark)
            XCTAssertEqual(try brightness(view.nativeBackgroundColor) < 0.5, isDark)
        }
    }

    func testExitKeepsTheOutputUntilRestart() throws {
        let ended = try show(a)
        connections[0].write("bye")
        connections[0].end(.status(1))
        XCTAssertEqual(ended.state, .exited(.status(1)))
        XCTAssertEqual(ended.view.visibleText, "bye")
        XCTAssertTrue(store.isShown(a))
        store.restart(a)
        let restarted = try XCTUnwrap(store.terminal(for: a))
        XCTAssertEqual(connections.count, 2)
        XCTAssertEqual(connections[1].directory, a.directory)
        XCTAssertEqual(restarted.state, .running)
        XCTAssertFalse(restarted.view === ended.view)
        XCTAssertEqual(restarted.view.visibleText, "")
        store.restart(a)
        XCTAssertTrue(store.terminal(for: a) === restarted, "A running shell isn't restarted.")
    }

    func testCloseWaitsForTheShell() async throws {
        _ = try show(a)
        await store.close(a)
        XCTAssertTrue(connections[0].isClosed)
        XCTAssertNil(store.terminal(for: a))
        XCTAssertFalse(store.isShown(a))
    }

    func testOnlyARunningCommandNeedsConfirmation() throws {
        XCTAssertFalse(store.needsConfirmationToClose(a))
        _ = try show(a)
        XCTAssertFalse(store.needsConfirmationToClose(a))
        connections[0].hasRunningCommand = true
        XCTAssertTrue(store.needsConfirmationToClose(a))
        XCTAssertEqual(store.busyCount, 1)
    }

    func testCloseTerminalsOfOneRepository() async throws {
        let other = RepositoryID()
        _ = try show(a)
        store.show(b, from: other, window: first)
        connections[1].hasRunningCommand = true
        XCTAssertTrue(store.hasTerminals(in: repository))
        XCTAssertFalse(store.hasRunningCommand(in: repository))
        XCTAssertTrue(store.hasRunningCommand(in: other))
        store.closeTerminals(in: repository)
        XCTAssertFalse(store.hasTerminals(in: repository))
        XCTAssertTrue(store.hasTerminals(in: other))
        await store.closeAll()
        XCTAssertEqual(connections.map(\.isClosed), [true, true])
        XCTAssertFalse(store.hasTerminals(in: other))
    }

    func testCloseAllWaitsForShellsClosedEarlier() async throws {
        _ = try show(a)
        connections[0].holdsClose = true
        store.closeTerminals(in: repository)
        var returned = false
        let closing = Task {
            await store.closeAll()
            returned = true
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(returned)
        connections[0].release()
        await closing.value
        XCTAssertTrue(connections[0].isClosed)
    }

    func testShowMakesTheWindowTheHost() throws {
        let terminal = try show(a, window: first)
        XCTAssertEqual(terminal.host, first)
        store.display(a, in: first)
        XCTAssertEqual(terminal.host, first)
        _ = try show(a, window: second)
        XCTAssertEqual(terminal.host, first)
        store.display(nil, in: first)
        XCTAssertNil(terminal.host)
        _ = try show(a, window: second)
        XCTAssertEqual(terminal.host, second)
    }

    func testDisplayHandsTheTerminalOver() throws {
        let terminalA = try show(a), terminalB = try show(b)
        store.display(b, in: first)
        XCTAssertNil(terminalA.host)
        XCTAssertEqual(terminalB.host, first)
        store.display(a, in: first)
        XCTAssertEqual(terminalA.host, first)
        XCTAssertNil(terminalB.host)
        store.display(a, in: second)
        XCTAssertEqual(terminalA.host, first)
        store.display(b, in: first)
        XCTAssertEqual(terminalA.host, second)
        XCTAssertEqual(terminalB.host, first)
        store.display(a, in: first)
        store.display(nil, in: second)
        XCTAssertEqual(terminalA.host, first)
    }

    func testShowHereMovesTheTerminal() throws {
        let terminal = try show(a)
        store.display(a, in: first)
        store.display(a, in: second)
        store.focusTaken(terminal, request: try XCTUnwrap(terminal.pendingFocus))
        store.showHere(a, window: second)
        XCTAssertEqual(terminal.host, second)
        XCTAssertNotNil(terminal.pendingFocus)
        store.display(nil, in: second)
        XCTAssertEqual(terminal.host, first)
        XCTAssertNil(terminal.pendingFocus)
    }

    func testRestartKeepsTheHostAndAsksForFocus() throws {
        let ended = try show(a)
        store.display(a, in: first)
        store.focusTaken(ended, request: try XCTUnwrap(ended.pendingFocus))
        connections[0].end(.status(0))
        store.restart(a)
        let restarted = try XCTUnwrap(store.terminal(for: a))
        XCTAssertEqual(restarted.host, first)
        XCTAssertNotNil(restarted.pendingFocus)
    }

    func testFocusIsTakenOncePerRequest() throws {
        let terminal = try show(a)
        let older = try XCTUnwrap(terminal.pendingFocus)
        let newer = try XCTUnwrap(try show(a).pendingFocus)
        XCTAssertNotEqual(older, newer)
        store.focusTaken(terminal, request: older)
        XCTAssertEqual(terminal.pendingFocus, newer)
        store.focusTaken(terminal, request: newer)
        XCTAssertNil(terminal.pendingFocus)
    }

    // MARK: Commands from the chat

    private func command(_ script: String = "npm init") -> (run: CommandRun, connection: FakeTerminalConnection) {
        let connection = FakeTerminalConnection()
        let block = CommandBlock(id: CommandBlock.ID(message: UUID(), script: script, occurrence: 0))
        return (CommandRun(block: block, worktree: a.directory, connection: connection, onEnd: { _ in }), connection)
    }

    func testOpeningACommandLeavesTheShellAsItWas() throws {
        let shell = try show(a)
        connections[0].write("% ")
        let (run, connection) = command()
        connection.write("package name: ")
        let terminal = try XCTUnwrap(run.terminal)
        store.showCommand(run, in: a, from: repository, window: first)
        XCTAssertTrue(store.panelTerminal(for: a) === terminal)
        XCTAssertEqual(terminal.view.visibleText, "package name:")
        XCTAssertTrue(store.command(for: a)?.run === run)
        XCTAssertEqual(terminal.host, first)
        XCTAssertNotNil(terminal.pendingFocus)
        XCTAssertNil(shell.pendingFocus)
        terminal.view.send(txt: "docs\r")
        XCTAssertEqual(connection.sent, Array("docs\r".utf8))
        XCTAssertEqual(connections.map(\.sent), [[]])

        store.showShell(a, from: repository, window: second)
        XCTAssertNil(store.command(for: a))
        XCTAssertTrue(store.panelTerminal(for: a) === shell)
        XCTAssertEqual(shell.view.visibleText, "%")
        XCTAssertEqual(shell.host, second)
        XCTAssertNotNil(shell.pendingFocus)
        XCTAssertNil(terminal.pendingFocus)
        XCTAssertEqual(connections.count, 1)
        XCTAssertFalse(connections[0].isClosed)
        XCTAssertFalse(connection.isClosed)
        XCTAssertEqual(run.state, .running)
        // Commands count in their sessions.
        XCTAssertEqual(store.busyCount, 0)
    }

    func testShowShellStartsOneWhenTheWorktreeHasNone() throws {
        let (run, _) = command()
        store.showCommand(run, in: a, from: repository, window: first)
        XCTAssertTrue(store.isShown(a))
        XCTAssertTrue(connections.isEmpty)
        XCTAssertFalse(store.hasTerminals(in: repository))
        startError = .noShell
        store.showShell(a, from: repository, window: first)
        XCTAssertEqual(store.panelTerminal(for: a)?.state, .failed(.noShell), "The panel shows why the shell can't start.")
        XCTAssertTrue(store.isShown(a))
    }

    func testHidingACommandShowsTheShellNextTime() throws {
        let (run, connection) = command()
        store.showCommand(run, in: a, from: repository, window: first)
        store.hide(a)
        XCTAssertFalse(store.isShown(a))
        XCTAssertNil(store.command(for: a))
        XCTAssertEqual(run.state, .running)
        let shell = try show(a)
        XCTAssertTrue(store.panelTerminal(for: a) === shell)
        store.showCommand(run, in: a, from: repository, window: first)
        XCTAssertTrue(store.panelTerminal(for: a) === run.terminal)
        XCTAssertFalse(connection.isClosed)
    }

    func testAnEndedCommandKeepsItsOutputInThePanel() async throws {
        for stops in [false, true] {
            let (run, connection) = command()
            store.showCommand(run, in: a, from: repository, window: first)
            connection.write("bye")
            if stops { await run.stop().value } else { connection.end(.status(0)) }
            XCTAssertNil(run.terminal)
            XCTAssertEqual(store.panelTerminal(for: a)?.view.visibleText, "bye")
            XCTAssertTrue(store.isShown(a))
            store.hide(a)
            store.showCommand(run, in: a, from: repository, window: first)
            XCTAssertFalse(store.isShown(a), "Only a running command can be opened.")
        }
    }

    func testAnotherCommandReplacesTheOpenOne() throws {
        let (old, _) = command("a"), (new, _) = command("b")
        store.showCommand(old, in: a, from: repository, window: first)
        store.showCommand(new, in: a, from: repository, window: second)
        XCTAssertTrue(store.command(for: a)?.run === new)
        XCTAssertEqual(new.terminal?.host, second)
        XCTAssertNil(old.terminal?.host)
        XCTAssertNil(old.terminal?.pendingFocus)
        XCTAssertEqual(old.state, .running)
    }

    func testClosingTheTerminalKeepsAnOpenCommand() async throws {
        _ = try show(a)
        let (run, connection) = command()
        store.showCommand(run, in: a, from: repository, window: second)
        await store.close(a)
        XCTAssertTrue(connections[0].isClosed)
        XCTAssertTrue(store.isShown(a))
        XCTAssertTrue(store.panelTerminal(for: a) === run.terminal)
        XCTAssertFalse(connection.isClosed)
    }

    func testRemovingARepositoryHidesItsCommands() throws {
        let (run, connection) = command()
        store.showCommand(run, in: a, from: repository, window: first)
        store.closeTerminals(in: RepositoryID())
        XCTAssertTrue(store.isShown(a))
        store.closeTerminals(in: repository)
        XCTAssertFalse(store.isShown(a))
        XCTAssertNil(store.panelTerminal(for: a))
        XCTAssertFalse(connection.isClosed, "The session stops the command.")

        _ = try show(a)
        store.showCommand(run, in: a, from: repository, window: first)
        store.closeTerminals(in: repository)
        XCTAssertFalse(store.isShown(a))
    }

    func testCloseAllRemovesCommands() async {
        let (run, _) = command()
        store.showCommand(run, in: a, from: repository, window: first)
        await store.closeAll()
        XCTAssertFalse(store.isShown(a))
        XCTAssertNil(store.command(for: a))
    }

    func testWindowsHandACommandOver() throws {
        let shell = try show(a, window: first)
        let (run, _) = command()
        let terminal = try XCTUnwrap(run.terminal)
        store.display(a, in: first)
        store.display(a, in: second)
        store.showCommand(run, in: a, from: repository, window: first)
        store.showHere(a, window: second)
        XCTAssertEqual(terminal.host, second)
        XCTAssertNotNil(terminal.pendingFocus)
        store.focusTaken(terminal, request: try XCTUnwrap(terminal.pendingFocus))
        XCTAssertNil(terminal.pendingFocus)
        store.display(b, in: second)
        XCTAssertEqual(terminal.host, first)
        XCTAssertEqual(shell.host, first)
        store.display(b, in: first)
        XCTAssertNil(terminal.host)
        XCTAssertNil(shell.host)
        store.display(a, in: first)
        XCTAssertEqual(terminal.host, first)
        XCTAssertNil(terminal.pendingFocus, "Returning to the worktree doesn't take focus.")
    }

    func testLeavingTheTerminalDropsTheFocusRequest() throws {
        let terminal = try show(a)
        store.display(a, in: first)
        store.display(b, in: first)
        XCTAssertNil(terminal.pendingFocus)
        store.display(a, in: first)
        XCTAssertEqual(terminal.host, first)
        XCTAssertNil(terminal.pendingFocus)
        XCTAssertNotNil(try show(a).pendingFocus)
        store.hide(a)
        XCTAssertNil(terminal.pendingFocus)
    }
}
