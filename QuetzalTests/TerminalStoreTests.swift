import XCTest
@testable import Quetzal

@MainActor
final class TerminalStoreTests: XCTestCase {
    private final class FakeConnection: TerminalConnection {
        var startError: TerminalStartError?
        var hasRunningCommand = false
        /// Keeps close from returning until release is called.
        var holdsClose = false
        private(set) var directory: URL?
        private(set) var isClosed = false
        private(set) var sent: [UInt8] = []
        private var output: ((ArraySlice<UInt8>) -> Void)?
        private var exit: ((ShellExit) -> Void)?
        private var held: CheckedContinuation<Void, Never>?

        func start(in directory: URL, size: TerminalSize, output: @escaping (ArraySlice<UInt8>) -> Void,
                   exit: @escaping (ShellExit) -> Void) throws(TerminalStartError) {
            self.directory = directory
            if let startError { throw startError }
            self.output = output
            self.exit = exit
        }

        func write(_ text: String) { output?(ArraySlice(Data(text.utf8))) }
        func end(_ result: ShellExit) { exit?(result) }
        func send(_ data: ArraySlice<UInt8>) { sent += data }
        func resize(_ size: TerminalSize) {}

        func close() async {
            if holdsClose { await withCheckedContinuation { held = $0 } }
            isClosed = true
        }

        func release() {
            held?.resume()
            held = nil
        }
    }

    private let repository = RepositoryID()
    private let first = UUID(), second = UUID()
    private let a = GitWorktree(directory: URL(fileURLWithPath: "/tmp/quetzal-tests/a", isDirectory: true), isPrunable: false)
    private let b = GitWorktree(directory: URL(fileURLWithPath: "/tmp/quetzal-tests/b", isDirectory: true), isPrunable: false)
    private var connections: [FakeConnection] = []
    private var startError: TerminalStartError?
    private lazy var store = TerminalStore { [unowned self] in
        let connection = FakeConnection()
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
