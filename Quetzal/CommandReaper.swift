import Darwin
import Dispatch
import Synchronization

/// Ends a command's shell and the processes it started. Finds them by session, because an interactive shell gives each
/// command a process group of its own, and by parent, because a child can start a session of its own.
nonisolated final class CommandReaper: Sendable {
    private struct Target: Hashable {
        let pid: pid_t
        /// Tells the process from a later one with the same ID. nil when it can't be read.
        let start: UInt64?
    }

    private struct State {
        var isReaped = false
        var targets: Set<Target> = []
    }

    private let shell: pid_t
    private let signal: @Sendable (pid_t, Int32) -> Int32
    private let state = Mutex(State())

    /// signal is kill(2); tests pass a recorder.
    init(shell: pid_t, signal: @escaping @Sendable (pid_t, Int32) -> Int32 = { kill($0, $1) }) {
        self.shell = shell
        self.signal = signal
    }

    /// Records the processes to end, then hangs up the shell first and the others after it, so the shell doesn't go on
    /// to the script's next line when its command ends.
    func hangUp() {
        state.withLock { state in
            guard !state.isReaped else { return }
            let targets = findTargets(&state)
            _ = signal(shell, SIGHUP)
            for target in targets {
                send(SIGHUP, to: target)
                send(SIGCONT, to: target)
            }
        }
    }

    /// Returns once all ended, after at most about 4 seconds. Kills what is left after 2 seconds. A shell that didn't end
    /// is still reaped when it exits later.
    func waitForExit() async {
        // Goes on when the caller is cancelled, and scans the processes off the main actor.
        await Task.detached { [self] in await endTargets() }.value
    }

    private func endTargets() async {
        let start = ContinuousClock.now
        while true {
            // Checked first: a shell that still runs can start another process after the scan.
            let shellEnded = hasShellEnded()
            let targets = state.withLock { findTargets(&$0) }
            let elapsed = ContinuousClock.now - start
            if shellEnded, targets.isEmpty || elapsed >= .seconds(4) { return reap() }
            if elapsed >= .seconds(4) { break }
            if elapsed >= .seconds(2) {
                if !shellEnded { _ = signal(shell, SIGKILL) }
                for target in targets { send(SIGKILL, to: target) }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        DispatchQueue.global().async { [self] in
            // Waits without reaping, so the pid stays the shell's until it is reaped under the lock.
            var info = siginfo_t()
            while waitid(P_PID, id_t(shell), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
            reap()
        }
    }

    private func hasShellEnded() -> Bool {
        var info = siginfo_t()
        let result = waitid(P_PID, id_t(shell), &info, WEXITED | WNOWAIT | WNOHANG)
        return result == 0 ? info.si_pid == shell : errno == ECHILD
    }

    private func reap() {
        state.withLock { state in
            var status: Int32 = 0
            while waitpid(shell, &status, 0) == -1, errno == EINTR {}
            state.isReaped = true
        }
    }

    /// The shell's ID stays its session's until the shell is reaped, so only a process outside the session needs its start
    /// time compared.
    private func send(_ number: Int32, to target: Target) {
        guard getsid(target.pid) == shell || isRunning(target) else { return }
        _ = signal(target.pid, number)
    }

    private func isRunning(_ target: Target) -> Bool {
        target.start != nil && Self.info(target.pid)?.start == target.start
    }

    /// The processes to end that still run, without the shell. Those found before stay targets after their parent ended or
    /// they left the session.
    private func findTargets(_ state: inout State) -> Set<Target> {
        let processes = Self.processes()
        var found = state.targets.filter(isRunning)
        var pids = Set(found.map(\.pid))
        for process in processes where process.pid != shell && getsid(process.pid) == shell && pids.insert(process.pid).inserted {
            found.insert(Target(pid: process.pid, start: process.info?.start))
        }
        pids.insert(shell)
        var isGrowing = true
        while isGrowing {
            isGrowing = false
            for process in processes {
                guard let info = process.info, pids.contains(info.parent), pids.insert(process.pid).inserted else { continue }
                found.insert(Target(pid: process.pid, start: info.start))
                isGrowing = true
            }
        }
        state.targets = found
        return found
    }

    private typealias Info = (parent: pid_t, start: UInt64)

    private static func processes() -> [(pid: pid_t, info: Info?)] {
        // Leaves room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(max(proc_listallpids(nil, 0), 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return pids.prefix(Int(max(count, 0))).filter { $0 > 0 }.map { ($0, info($0)) }
    }

    /// nil for a process that ended, even when its parent hasn't reaped it yet.
    private static func info(_ pid: pid_t) -> Info? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return (pid_t(info.pbi_ppid), info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }
}
