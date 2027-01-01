import XCTest
@testable import Quetzal

/// Runs /bin/sh on a real pseudo-terminal, so these tests fail with launchFailed inside a sandbox that denies one.
@MainActor
final class ShellConnectionTests: XCTestCase {
    @MainActor
    private final class Shell {
        let connection = ShellConnection(environment: ["PATH": "/usr/bin:/bin", "PS1": "$ ", "HOME": "/var/empty"],
                                         shell: { ShellCommand(executable: URL(fileURLWithPath: "/bin/sh"), argv0: "sh") })
        private(set) var text = ""
        private(set) var exits: [ShellExit] = []

        func start(in directory: URL) throws {
            try connection.start(in: directory, size: TerminalSize(columns: 200, rows: 25, pixelWidth: 0, pixelHeight: 0),
                                 output: { self.text += String(decoding: $0, as: UTF8.self) },
                                 exit: { self.exits.append($0) })
        }

        func run(_ command: String) {
            connection.send(ArraySlice(Data((command + "\n").utf8)))
        }

        /// The number printed as name=number. The echoed command doesn't match, because it has no digits there.
        func number(_ name: String) -> pid_t? {
            text.firstMatch(of: try! Regex("\(name)=([0-9]+)\\s", as: (Substring, Substring).self)).flatMap { pid_t($0.1) }
        }
    }

    private var folder: URL!
    private var shells: [Shell] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for shell in shells { await shell.connection.close() }
        shells = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func started() throws -> Shell {
        let shell = Shell()
        try shell.start(in: folder)
        shells.append(shell)
        return shell
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for \(what).") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func pid(of shell: Shell) throws -> pid_t {
        try XCTUnwrap(shell.connection.shellPid)
    }

    private func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    /// Waits until the shell runs commands, which is after its exec closed the close-on-exec descriptors.
    private func waitUntilReady(_ shell: Shell) async throws {
        shell.run("echo ready=$((40 + 2))")
        try await waitFor("the shell") { shell.number("ready") == 42 }
    }

    /// Checks what each descriptor is, not its number, because the shell can reopen its terminal on any number. A pipe
    /// or socket isn't a file, and the primary side of a pseudo-terminal is /dev/ptmx.
    private func assertHoldsOnlyTheTerminal(_ pid: pid_t, line: UInt = #line) {
        let descriptors = DescriptorHygiene.openDescriptors(of: pid)
        XCTAssertTrue(Set(descriptors).isSuperset(of: [0, 1, 2]), "\(descriptors)", line: line)
        for descriptor in descriptors {
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            XCTAssertEqual(proc_pidfdinfo(pid, descriptor, PROC_PIDFDVNODEPATHINFO, &info, size), size,
                           "Descriptor \(descriptor) isn't a file.", line: line)
            let path = withUnsafeBytes(of: info.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            XCTAssertTrue(path.hasPrefix("/dev/tty"), "Descriptor \(descriptor) is \(path).", line: line)
        }
    }

    func testStartsInTheWorktree() async throws {
        let shell = try started()
        shell.run("pwd")
        try await waitFor("pwd") { shell.text.contains(self.folder.path) }
    }

    func testReportsTheExitStatusOnce() async throws {
        let shell = try started()
        shell.run("exit 3")
        try await waitFor("the exit") { !shell.exits.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(shell.exits, [.status(3)])
        XCTAssertFalse(shell.connection.hasRunningCommand)
    }

    func testReportsTheExitStatusWhenTheExitIsAnnouncedEarly() async throws {
        let shell = try started()
        try await waitUntilReady(shell)
        shell.run("sleep 0.3; exit 3")
        let process = try XCTUnwrap(shell.connection.process)
        shell.connection.processTerminated(process, exitCode: 0)
        XCTAssertEqual(shell.exits, [.status(3)])
        XCTAssertTrue(isGone(process.shellPid))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(shell.exits.count, 1)
    }

    func testResizesThePseudoTerminal() async throws {
        let shell = try started()
        shell.connection.resize(TerminalSize(columns: 91, rows: 17, pixelWidth: 0, pixelHeight: 0))
        shell.run("stty size")
        try await waitFor("the size") { shell.text.contains("17 91") }
    }

    func testRunningCommandIsTheForegroundGroup() async throws {
        let shell = try started()
        try await waitUntilReady(shell)
        try await waitFor("the prompt") { !shell.connection.hasRunningCommand }
        shell.run("sleep 30")
        try await waitFor("sleep") { shell.connection.hasRunningCommand }
        shell.connection.send([3])
        try await waitFor("the prompt") { !shell.connection.hasRunningCommand }
    }

    func testCloseEndsTheShellAndItsCommand() async throws {
        let shell = try started()
        shell.run("sh -c 'echo child=$$; exec sleep 30'")
        try await waitFor("the command") { shell.number("child") != nil && shell.connection.hasRunningCommand }
        let child = try XCTUnwrap(shell.number("child")), shellPid = try pid(of: shell)
        let start = ContinuousClock.now
        await shell.connection.close()
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(1500), "The hang-up alone must end the shell.")
        XCTAssertTrue(isGone(shellPid))
        // launchd reaps the command when the shell ends before it does.
        try await waitFor("the command to end") { self.isGone(child) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(shell.exits, [])
    }

    func testCloseKillsAShellThatIgnoresSignals() async throws {
        let shell = try started()
        shell.run("trap '' HUP TERM; echo trapped=$((40 + 2))")
        try await waitFor("the trap") { shell.number("trapped") == 42 }
        let shellPid = try pid(of: shell), start = ContinuousClock.now
        await shell.connection.close()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(1500))
        XCTAssertLessThan(elapsed, .seconds(5))
        XCTAssertTrue(isGone(shellPid))
    }

    func testMissingWorktree() {
        let missing = folder.appendingPathComponent("gone", isDirectory: true)
        XCTAssertThrowsError(try Shell().start(in: missing)) {
            XCTAssertEqual($0 as? TerminalStartError, .worktreeMissing(path: missing.path))
        }
    }

    func testNoShell() {
        let connection = ShellConnection(environment: [:], shell: { nil })
        XCTAssertThrowsError(try connection.start(in: folder, size: TerminalSize(columns: 80, rows: 25, pixelWidth: 0, pixelHeight: 0),
                                                  output: { _ in }, exit: { _ in })) {
            XCTAssertEqual($0 as? TerminalStartError, .noShell)
        }
    }

    func testShellInheritsOnlyTheTerminal() async throws {
        let pipe = Pipe()
        for descriptor in [pipe.fileHandleForReading.fileDescriptor, pipe.fileHandleForWriting.fileDescriptor] {
            XCTAssertEqual(fcntl(descriptor, F_GETFD) & FD_CLOEXEC, 0, "Pipe must leave its descriptors inheritable.")
        }
        let shell = try started()
        try await waitUntilReady(shell)
        assertHoldsOnlyTheTerminal(try pid(of: shell))
        withExtendedLifetime(pipe) {}
    }

    func testTerminalsDontShareTheirPrimarySides() async throws {
        let first = try started()
        let primary = try XCTUnwrap(first.connection.primaryDescriptor)
        XCTAssertEqual(fcntl(primary, F_GETFD) & FD_CLOEXEC, FD_CLOEXEC)
        let second = try started()
        try await waitUntilReady(second)
        assertHoldsOnlyTheTerminal(try pid(of: second))
        await first.connection.close()
        second.run("echo alive=$((40 + 3))")
        try await waitFor("the second shell") { second.number("alive") == 43 }
        XCTAssertEqual(second.exits, [])
    }
}
