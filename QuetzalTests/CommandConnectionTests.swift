import XCTest
@testable import Quetzal

/// Runs scripts in /bin/zsh and /bin/bash on a real pseudo-terminal, so these tests fail with launchFailed inside a
/// sandbox that denies one.
@MainActor
final class CommandConnectionTests: XCTestCase {
    @MainActor
    private final class Command {
        let connection: ShellConnection
        private(set) var text = ""
        private(set) var exits: [ShellExit] = []
        /// The output received before exit was called.
        private(set) var textAtExit: String?

        init(_ script: String, shell: String, home: URL) {
            let executable = URL(fileURLWithPath: shell)
            connection = ShellConnection(environment: ["PATH": "/usr/bin:/bin", "HOME": home.path, "ZDOTDIR": home.path],
                                         shell: { ShellCommand(executable: executable, argv0: "-" + executable.lastPathComponent) },
                                         script: script)
        }

        func start(in directory: URL) throws {
            try connection.start(in: directory, size: TerminalSize(columns: 200, rows: 25, pixelWidth: 0, pixelHeight: 0),
                                 output: { self.text += String(decoding: $0, as: UTF8.self) },
                                 exit: {
                                     self.exits.append($0)
                                     self.textAtExit = self.text
                                 })
        }

        var lines: [String] { text.components(separatedBy: "\r\n") }
    }

    private static let shells = ["/bin/zsh", "/bin/bash"]
    private var folder: URL!
    private var commands: [Command] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for command in commands { await command.connection.close() }
        commands = []
        try? FileManager.default.removeItem(at: folder)
    }

    private func started(_ script: String, shell: String) throws -> Command {
        let command = Command(script, shell: shell, home: folder)
        commands.append(command)
        try command.start(in: folder)
        return command
    }

    private func waitFor(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for \(what).") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func finished(_ command: Command, _ what: String = "the exit") async throws -> ShellExit {
        try await waitFor("\(what): \(command.text)") { !command.exits.isEmpty }
        return command.exits[0]
    }

    private func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    private func write(_ text: String, to name: String, executable: Bool = false) throws {
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file)
        if executable { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
    }

    // MARK: Running

    func testRunsInTheWorktreeWithBothOutputsAndTheExitCode() async throws {
        for shell in Self.shells {
            let command = try started("pwd\necho problem >&2\necho \"$TERM $PAGER $GIT_PAGER\"\n/bin/sh -c 'exit 3'", shell: shell)
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(3), shell)
            XCTAssertEqual(command.lines, [folder.path, "problem", "xterm-256color cat cat", ""], shell)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(command.exits.count, 1, shell)
        }
    }

    func testExitBuiltin() async throws {
        // bash says "logout" when a login shell runs exit.
        for (shell, output) in ["/bin/zsh": "", "/bin/bash": "logout\r\n"] {
            let command = try started("exit 3", shell: shell)
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(3), shell)
            XCTAssertEqual(command.text, output, shell)
        }
    }

    /// The exit can be announced before the shell can be reaped. SwiftTerm then reports 0 and leaves the shell a zombie.
    func testReportsTheExitCodeWhenTheExitIsAnnouncedEarly() async throws {
        for shell in Self.shells {
            for (script, expected) in [("/bin/sleep 0.3\nexit 3", ShellExit.status(3)), ("/bin/sleep 0.3\nkill -KILL $$", .signal(SIGKILL))] {
                let command = try started(script, shell: shell)
                let process = try XCTUnwrap(command.connection.process)
                command.connection.processTerminated(process, exitCode: 0)
                XCTAssertTrue(isGone(process.shellPid), shell)
                let exit = try await finished(command)
                XCTAssertEqual(exit, expected, shell)
                // SwiftTerm's own notification still comes.
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(command.exits.count, 1, shell)
            }
        }
    }

    func testRunsAfterTheStartupFiles() async throws {
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("tools"), withIntermediateDirectories: true)
        try write("#!/bin/sh\necho found\n", to: "tools/only-in-rc", executable: true)
        let startup = "export PATH=\"$HOME/tools:$PATH\" PAGER=less GIT_PAGER=less\n"
        try write(startup, to: ".zshrc")
        try write(startup, to: ".bash_profile")
        for shell in Self.shells {
            let command = try started("only-in-rc\necho \"$PAGER $GIT_PAGER\"", shell: shell)
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(0), shell)
            XCTAssertEqual(command.lines, ["found", "cat cat", ""], shell)
        }
    }

    func testAnswersInput() async throws {
        for shell in Self.shells {
            let command = try started("printf 'name: '\nread name\necho \"hello $name\"", shell: shell)
            try await waitFor("the question") { command.text.contains("name: ") }
            command.connection.send(ArraySlice(Data("Bob\n".utf8)))
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(0), shell)
            XCTAssertEqual(command.lines, ["name: Bob", "hello Bob", ""], shell)
        }
    }

    func testReportsASignal() async throws {
        for shell in Self.shells {
            let exit = try await finished(try started("kill -KILL $$", shell: shell))
            XCTAssertEqual(exit, .signal(SIGKILL), shell)
        }
    }

    func testExitComesAfterAllOutput() async throws {
        for shell in Self.shells {
            let long = try started("/usr/bin/seq 1 200000\necho LAST", shell: shell)
            _ = try await finished(long)
            let text = try XCTUnwrap(long.textAtExit)
            XCTAssertTrue(text.hasSuffix("\r\n199999\r\n200000\r\nLAST\r\n"), "\(shell): \(text.suffix(40))")
            XCTAssertEqual(long.connection.primaryDescriptor, -1, "The end of the output must be what ended the wait.")
            for _ in 0..<20 {
                let short = try started("echo LAST", shell: shell)
                _ = try await finished(short)
                XCTAssertEqual(short.textAtExit, "LAST\r\n", shell)
                XCTAssertEqual(short.connection.primaryDescriptor, -1, shell)
            }
        }
    }

    func testExitDoesntWaitForAProcessThatKeepsTheTerminalOpen() async throws {
        for shell in Self.shells {
            let command = try started("(trap '' HUP; exec /bin/sleep 30) &\necho child=$!\n/bin/sleep 0.5\necho LAST", shell: shell)
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(0), shell)
            // zsh also warns about the job it leaves.
            XCTAssertTrue(command.textAtExit?.contains("\r\nLAST\r\n") == true, shell)
            XCTAssertEqual(command.connection.primaryDescriptor, -1, shell)
            let child = try XCTUnwrap(number("child", in: command), command.text)
            XCTAssertFalse(isGone(child), shell)
            kill(child, SIGKILL)
        }
    }

    private func number(_ name: String, in command: Command) -> pid_t? {
        command.lines.lazy.compactMap { $0.hasPrefix(name + "=") ? pid_t($0.dropFirst(name.count + 1)) : nil }.first
    }

    // MARK: Control characters

    func testControlCEndsTheRunningProgram() async throws {
        for shell in Self.shells {
            let command = try started("/bin/sh -c 'echo child=$$; exec /bin/sleep 60'", shell: shell)
            try await waitFor("the program") { self.number("child", in: command) != nil }
            let child = try XCTUnwrap(number("child", in: command))
            command.connection.send([3])
            // How the shell reports this is its own choice.
            _ = try await finished(command)
            XCTAssertTrue(isGone(child), shell)
            XCTAssertTrue(command.text.contains("^C"), "\(shell): \(command.text)")
        }
    }

    func testAProgramCanHandleControlC() async throws {
        try write("trap 'echo CAUGHT; exit 7' INT\necho READY\nwhile :; do /bin/sleep 0.1; done\n", to: "handle.sh")
        for shell in Self.shells {
            let command = try started("/bin/sh ./handle.sh", shell: shell)
            try await waitFor("READY") { command.text.contains("READY") }
            command.connection.send([3])
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(7), shell)
            XCTAssertTrue(command.text.contains("CAUGHT\r\n"), "\(shell): \(command.text)")
        }
    }

    func testControlDEndsTheInput() async throws {
        for shell in Self.shells {
            let command = try started("/bin/cat\necho DONE", shell: shell)
            command.connection.send(ArraySlice(Data("hello\n".utf8)))
            // The terminal echoes the line, and cat prints it.
            try await waitFor("cat") { command.lines.filter { $0 == "hello" }.count == 2 }
            command.connection.send([4])
            let exit = try await finished(command)
            XCTAssertEqual(exit, .status(0), shell)
            XCTAssertTrue(command.text.hasSuffix("DONE\r\n"), "\(shell): \(command.text)")
        }
    }

    // MARK: Closing

    func testCloseEndsEverythingTheScriptStarted() async throws {
        for shell in Self.shells {
            let command = try started("""
                /usr/bin/perl -e 'use POSIX; $| = 1; $SIG{HUP} = "IGNORE"; if (fork) { wait } else { POSIX::setsid(); print "detached=$$\\n"; sleep 60 }' &
                (trap '' HUP TERM INT; while :; do /bin/sleep 0.5; done) & echo stubborn=$!
                /bin/sleep 61 & echo background=$!
                /bin/sh -c 'echo foreground=$$; exec /bin/sleep 62'
                echo AFTER > after
                """, shell: shell)
            try await waitFor("the processes") { ["detached", "foreground"].allSatisfy { self.number($0, in: command) != nil } }
            try await Task.sleep(for: .milliseconds(300))
            let pids = try ["detached", "stubborn", "background", "foreground"].map {
                try XCTUnwrap(number($0, in: command), "\(shell): \(command.text)")
            }
            XCTAssertEqual(getsid(pids[0]), pids[0], "The process must have a session of its own.")
            let shellPid = try XCTUnwrap(command.connection.shellPid)
            XCTAssertNotEqual(getpgid(pids[3]), shellPid, "Job control must give the command a process group of its own.")
            let start = ContinuousClock.now
            await command.connection.close()
            let elapsed = ContinuousClock.now - start
            XCTAssertGreaterThan(elapsed, .milliseconds(1900), shell)
            XCTAssertLessThan(elapsed, .milliseconds(3500), shell)
            for pid in pids + [shellPid] { try await waitFor("\(pid) to end in \(shell)") { self.isGone(pid) } }
            try await Task.sleep(for: .milliseconds(200))
            XCTAssertEqual(command.exits, [], shell)
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("after").path), shell)
        }
    }

    func testCloseDoesntWaitWhenEverythingEnds() async throws {
        for shell in Self.shells {
            let command = try started("echo READY\n/bin/sleep 60", shell: shell)
            try await waitFor("READY") { command.text.contains("READY") }
            let shellPid = try XCTUnwrap(command.connection.shellPid), start = ContinuousClock.now
            await command.connection.close()
            XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(1500), shell)
            XCTAssertTrue(isGone(shellPid), shell)
        }
    }
}
