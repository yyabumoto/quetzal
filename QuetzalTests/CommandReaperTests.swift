import Synchronization
import XCTest
@testable import Quetzal

/// Children are started with posix_spawn, because Process reaps its own.
final class CommandReaperTests: XCTestCase {
    private struct Sent: Equatable {
        let pid: pid_t
        let signal: Int32
    }

    private final class SignalLog: Sendable {
        private let sent = Mutex<[Sent]>([])
        var all: [Sent] { sent.withLock { $0 } }

        func send(_ pid: pid_t, _ signal: Int32) -> Int32 {
            sent.withLock { $0.append(Sent(pid: pid, signal: signal)) }
            return kill(pid, signal)
        }
    }

    /// Starts /bin/sh as the leader of a new session, and returns it with the process IDs the script printed on one line.
    private func start(_ script: String) throws -> (shell: pid_t, others: [pid_t]) {
        let output = Pipe()
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, output.fileHandleForWriting.fileDescriptor, 1)
        // The thread running the test can block signals, and the child would inherit that.
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var unblocked = sigset_t()
        sigemptyset(&unblocked)
        posix_spawnattr_setsigmask(&attributes, &unblocked)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        let arguments: [String] = ["/bin/sh", "-c", script]
        var argv = arguments.map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        XCTAssertEqual(posix_spawn(&pid, "/bin/sh", &actions, &attributes, &argv, nil), 0)
        try output.fileHandleForWriting.close()
        var line = ""
        while !line.hasSuffix("\n"), let byte = try output.fileHandleForReading.read(upToCount: 1), !byte.isEmpty {
            line += String(decoding: byte, as: UTF8.self)
        }
        return (try XCTUnwrap(pid > 0 ? pid : nil), line.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) })
    }

    private func assertReaped(_ pid: pid_t, line: UInt = #line) {
        var status: Int32 = 0
        XCTAssertEqual(waitpid(pid, &status, WNOHANG), -1, line: line)
        XCTAssertEqual(errno, ECHILD, line: line)
    }

    private func isGone(_ pid: pid_t) -> Bool {
        kill(pid, 0) == -1 && errno == ESRCH
    }

    private func waitUntilGone(_ pid: pid_t, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !isGone(pid), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(isGone(pid), line: line)
    }

    func testEndsTheShellFirstAndDoesntWaitWhenAllEnd() async throws {
        let (shell, others) = try start("/bin/sleep 30 & a=$!; /bin/sleep 30 & echo $a $!; wait")
        XCTAssertEqual(others.count, 2)
        let unrelated = try start("echo; exec /bin/sleep 30").shell
        let log = SignalLog(), start = ContinuousClock.now
        let reaper = CommandReaper(shell: shell, signal: { log.send($0, $1) })
        reaper.hangUp()
        await reaper.waitForExit()
        XCTAssertLessThan(ContinuousClock.now - start, .milliseconds(1500))
        XCTAssertEqual(log.all.first, Sent(pid: shell, signal: SIGHUP))
        XCTAssertEqual(Set(log.all.map(\.pid)), Set([shell] + others))
        XCTAssertFalse(log.all.contains { $0.signal == SIGKILL })
        assertReaped(shell)
        for pid in others { try await waitUntilGone(pid) }

        let count = log.all.count
        reaper.hangUp()
        XCTAssertEqual(log.all.count, count, "A reaped shell's ID can belong to another process.")

        XCTAssertFalse(isGone(unrelated))
        kill(unrelated, SIGKILL)
        var status: Int32 = 0
        waitpid(unrelated, &status, 0)
    }

    func testKillsWhatIgnoresTheHangUp() async throws {
        let (shell, others) = try start("""
            (trap '' HUP TERM INT; while :; do /bin/sleep 0.2; done) & a=$!
            /usr/bin/perl -e 'use POSIX; $SIG{HUP} = "IGNORE"; POSIX::setsid(); sleep 30' & b=$!
            /bin/sleep 0.5; echo $a $b; wait
            """)
        XCTAssertEqual(others.count, 2)
        let detached = try XCTUnwrap(others.last)
        XCTAssertEqual(getsid(detached), detached, "The process must have a session of its own.")
        let log = SignalLog(), start = ContinuousClock.now
        let reaper = CommandReaper(shell: shell, signal: { log.send($0, $1) })
        reaper.hangUp()
        await reaper.waitForExit()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(1900))
        XCTAssertLessThan(elapsed, .milliseconds(3500))
        for pid in others {
            XCTAssertTrue(log.all.contains(Sent(pid: pid, signal: SIGKILL)))
            try await waitUntilGone(pid)
        }
        assertReaped(shell)
    }

    func testGivesUpOnAProcessItCantSignal() async throws {
        let (shell, others) = try start("/bin/sleep 30 & echo $!; wait")
        let child = try XCTUnwrap(others.first), start = ContinuousClock.now
        let reaper = CommandReaper(shell: shell, signal: { pid, signal in
            guard pid != child else {
                errno = EPERM
                return -1
            }
            return kill(pid, signal)
        })
        reaper.hangUp()
        await reaper.waitForExit()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(3500))
        XCTAssertLessThan(elapsed, .seconds(6))
        assertReaped(shell)
        XCTAssertEqual(kill(child, SIGKILL), 0)
    }

    func testReapsAShellItGaveUpOnLater() async throws {
        let shell = try start("echo; exec /bin/sleep 30").shell
        let start = ContinuousClock.now
        let reaper = CommandReaper(shell: shell, signal: { _, _ in
            errno = EPERM
            return -1
        })
        reaper.hangUp()
        await reaper.waitForExit()
        let elapsed = ContinuousClock.now - start
        XCTAssertGreaterThan(elapsed, .milliseconds(3500))
        XCTAssertLessThan(elapsed, .seconds(6))
        XCTAssertEqual(kill(shell, SIGKILL), 0)
        // A process that ended and isn't reaped would still be found.
        try await waitUntilGone(shell)
    }
}
