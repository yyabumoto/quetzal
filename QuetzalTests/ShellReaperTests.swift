import Synchronization
import XCTest
@testable import Quetzal

/// Children are started with posix_spawn, because Process reaps its own.
final class ShellReaperTests: XCTestCase {
    private final class SignalLog: Sendable {
        private let sent = Mutex<[Int32]>([])
        var signals: [Int32] { sent.withLock { $0 } }

        /// Records the signal and delivers it, so the child ends and waitForExit can return.
        func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
            sent.withLock { $0.append(signal) }
            return kill(pid, signal)
        }
    }

    private func spawn(_ arguments: [String], stdout: Int32? = nil) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        if let stdout { posix_spawn_file_actions_adddup2(&actions, stdout, 1) }
        // The thread running the test can block signals, and the child would inherit that.
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK))
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        XCTAssertEqual(posix_spawn(&pid, arguments[0], &actions, &attributes, &argv, nil), 0)
        return try XCTUnwrap(pid > 0 ? pid : nil)
    }

    private func assertReaped(_ pid: pid_t) {
        var status: Int32 = 0
        XCTAssertEqual(waitpid(pid, &status, WNOHANG), -1)
        XCTAssertEqual(errno, ECHILD)
    }

    func testKillsAShellThatIgnoresTheHangUp() async throws {
        let output = Pipe()
        let pid = try spawn(["/bin/sh", "-c", "trap '' HUP; echo ready; exec /bin/sleep 30"],
                            stdout: output.fileHandleForWriting.fileDescriptor)
        try output.fileHandleForWriting.close()
        XCTAssertEqual(try output.fileHandleForReading.read(upToCount: 6), Data("ready\n".utf8))
        let log = SignalLog(), start = ContinuousClock.now
        let reaper = ShellReaper(pid: pid, signal: { log.send($0, $1) })
        reaper.hangUp(foreground: nil)
        await reaper.waitForExit()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(1500))
        XCTAssertLessThan(elapsed, .seconds(5))
        XCTAssertEqual(log.signals, [SIGHUP, SIGKILL])
        assertReaped(pid)
    }

    func testNeverSignalsAReapedShell() async throws {
        let pid = try spawn(["/bin/sleep", "30"])
        let log = SignalLog(), start = ContinuousClock.now
        let reaper = ShellReaper(pid: pid, signal: { log.send($0, $1) })
        reaper.hangUp(foreground: nil)
        await reaper.waitForExit()
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(1))
        assertReaped(pid)
        try await Task.sleep(for: .seconds(3))
        reaper.hangUp(foreground: nil)
        XCTAssertEqual(log.signals, [SIGHUP])
    }

    /// Signals children for as long as they exit and are reaped. A signal that finds no process would have reached
    /// whatever process got the same ID next.
    func testSignalsRacingWithTheExitFindTheShell() async throws {
        for _ in 0..<50 {
            let pid = try spawn(["/usr/bin/true"])
            let missed = Mutex(0)
            let reaper = ShellReaper(pid: pid, signal: { pid, _ in
                // Only checks for the process. An exited child that isn't reaped still counts.
                let result = kill(pid, 0)
                if result != 0 { missed.withLock { $0 += 1 } }
                return result
            })
            let isFinished = Mutex(false)
            let signaling = Task.detached {
                while !isFinished.withLock({ $0 }) { reaper.hangUp(foreground: nil) }
            }
            await reaper.waitForExit()
            isFinished.withLock { $0 = true }
            await signaling.value
            XCTAssertEqual(missed.withLock { $0 }, 0)
        }
    }

    /// Ends a child that waitForExit gave up on, and checks that the reaper still reaps it. A zombie would still be found.
    private func assertReapedLater(_ pid: pid_t) async throws {
        XCTAssertEqual(kill(pid, SIGKILL), 0, "The child must still run.")
        let deadline = ContinuousClock.now + .seconds(5)
        while kill(pid, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    func testReturnsWhenTheShellCantBeSignaled() async throws {
        let pid = try spawn(["/bin/sleep", "30"])
        let start = ContinuousClock.now
        let reaper = ShellReaper(pid: pid, signal: { _, _ in
            errno = EPERM
            return -1
        })
        reaper.hangUp(foreground: nil)
        await reaper.waitForExit()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(1500))
        XCTAssertLessThan(elapsed, .seconds(3), "A failed SIGKILL must end the wait at once.")
        try await assertReapedLater(pid)
    }

    func testReturnsWhenSIGKILLDoesntEndTheShell() async throws {
        let pid = try spawn(["/bin/sleep", "30"])
        let sent = Mutex<[Int32]>([]), start = ContinuousClock.now
        let reaper = ShellReaper(pid: pid, signal: { _, signal in
            sent.withLock { $0.append(signal) }
            return 0
        })
        reaper.hangUp(foreground: nil)
        await reaper.waitForExit()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(3500))
        XCTAssertLessThan(elapsed, .seconds(6))
        XCTAssertEqual(sent.withLock { $0 }, [SIGHUP, SIGKILL])
        try await assertReapedLater(pid)
    }
}
