import Darwin
import Foundation
import SwiftTerm
import Synchronization

nonisolated struct TerminalSize: Equatable, Sendable {
    var columns: Int
    var rows: Int
    var pixelWidth: Int
    var pixelHeight: Int

    var windowSize: winsize {
        winsize(ws_row: UInt16(clamping: rows), ws_col: UInt16(clamping: columns),
                ws_xpixel: UInt16(clamping: pixelWidth), ws_ypixel: UInt16(clamping: pixelHeight))
    }
}

/// How a shell ended, decoded from a wait status.
nonisolated enum ShellExit: Equatable, Sendable {
    case status(Int32)
    case signal(Int32)

    init(waitStatus: Int32) {
        // WIFSIGNALED, WTERMSIG, and WEXITSTATUS are C macros that Swift doesn't import.
        let signal = waitStatus & 0x7f
        self = signal == 0 ? .status((waitStatus >> 8) & 0xff) : .signal(signal)
    }

    var message: String {
        switch self {
        case .status(0): "The shell exited."
        case .status(let status): "The shell exited with status \(status)."
        case .signal(let signal): "The shell was stopped by signal \(signal)."
        }
    }
}

nonisolated enum TerminalStartError: Error, Equatable, Sendable {
    /// No login shell, SHELL, or /bin/zsh is executable.
    case noShell
    /// The worktree folder isn't a directory any more.
    case worktreeMissing(path: String)
    /// forkpty failed.
    case launchFailed(shell: String)

    var message: String {
        let reason = switch self {
        case .noShell: "Quetzal couldn't find an executable login shell, SHELL, or /bin/zsh."
        case .worktreeMissing(let path): "The folder \(path) no longer exists."
        case .launchFailed(let shell): "Quetzal couldn't open a pseudo-terminal for \(shell)."
        }
        return "Couldn't start the shell: \(reason)"
    }
}

/// The child side of a terminal. A shell on a pseudo-terminal in the app, canned output in UI fixtures.
/// Every member runs on the main actor, and output and exit are called on it.
protocol TerminalConnection: AnyObject {
    /// output can still be called after exit, with what the shell wrote before it ended.
    func start(in directory: URL, size: TerminalSize,
               output: @escaping (ArraySlice<UInt8>) -> Void,
               exit: @escaping (ShellExit) -> Void) throws(TerminalStartError)
    func send(_ data: ArraySlice<UInt8>)
    func resize(_ size: TerminalSize)
    /// Whether a process group other than the shell's owns the terminal's foreground.
    var hasRunningCommand: Bool { get }
    /// Ends the shell and returns once it has been reaped, or after at most about 4 seconds when it can't be ended.
    /// exit isn't called afterwards.
    func close() async
}

/// The executable and argv[0] of a login shell.
nonisolated struct ShellCommand: Equatable, Sendable {
    let executable: URL
    let argv0: String

    /// accountShell is the passwd entry's shell. Returns nil when no candidate is executable.
    static func login(accountShell: String?, environment: [String: String],
                      isExecutable: (URL) -> Bool = ChildProcess.isExecutable) -> ShellCommand? {
        [accountShell, environment["SHELL"], "/bin/zsh"].lazy
            .compactMap { $0 }
            .filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: $0) }
            .first(where: isExecutable)
            // A leading "-" in argv[0] makes any shell a login shell, unlike -l, which not every shell accepts.
            .map { ShellCommand(executable: $0, argv0: "-" + $0.lastPathComponent) }
    }

    /// getpwuid(getuid())->pw_shell.
    static func accountShell() -> String? {
        guard let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell else { return nil }
        return String(cString: shell)
    }
}

nonisolated enum TerminalEnvironment {
    /// The child's environment as NAME=value strings.
    static func make(from base: [String: String], directory: URL, version: String?) -> [String] {
        var environment = base
        for name in ["OLDPWD", "SHLVL", "TERM_SESSION_ID"] { environment[name] = nil }
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "Quetzal"
        environment["TERM_PROGRAM_VERSION"] = version
        // Lets the shell show the path as the sidebar does when it contains symbolic links.
        environment["PWD"] = directory.path
        if ["LANG", "LC_ALL", "LC_CTYPE"].allSatisfy({ environment[$0] == nil }) {
            environment["LANG"] = "en_US.UTF-8"
        }
        return environment.map { "\($0.key)=\($0.value)" }.sorted()
    }
}

/// A shell on a pseudo-terminal.
final class ShellConnection: TerminalConnection, LocalProcessDelegate {
    private let environment: [String: String]
    private let shell: () -> ShellCommand?
    private var process: LocalProcess?
    private var size = TerminalSize(columns: 80, rows: 25, pixelWidth: 0, pixelHeight: 0)
    private var output: ((ArraySlice<UInt8>) -> Void)?
    private var exit: ((ShellExit) -> Void)?

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         shell: @escaping () -> ShellCommand? = {
             ShellCommand.login(accountShell: ShellCommand.accountShell(),
                                environment: ProcessInfo.processInfo.environment)
         }) {
        self.environment = environment
        self.shell = shell
    }

    /// The shell's process ID, for tests. nil before start.
    var shellPid: pid_t? { process?.shellPid }
    /// The primary side of the pseudo-terminal, for tests. nil before start.
    var primaryDescriptor: Int32? { process?.childfd }

    func start(in directory: URL, size: TerminalSize, output: @escaping (ArraySlice<UInt8>) -> Void,
               exit: @escaping (ShellExit) -> Void) throws(TerminalStartError) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw .worktreeMissing(path: directory.path)
        }
        guard let command = shell() else { throw .noShell }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let environment = TerminalEnvironment.make(from: environment, directory: directory, version: version)
        let process = LocalProcess(delegate: self)
        self.size = size
        self.output = output
        self.exit = exit
        // Nothing may come between these two calls: a descriptor another thread opens in between reaches the shell.
        DescriptorHygiene.markOpenDescriptorsCloseOnExec()
        process.startProcess(executable: command.executable.path, environment: environment, execName: command.argv0,
                             currentDirectory: directory.path)
        // startProcess reports a failed forkpty only by leaving shellPid unset.
        guard process.shellPid != 0 else {
            self.output = nil
            self.exit = nil
            throw .launchFailed(shell: command.executable.path)
        }
        // Keeps the next terminal's shell from inheriting this one's primary side.
        _ = fcntl(process.childfd, F_SETFD, FD_CLOEXEC)
        self.process = process
    }

    func send(_ data: ArraySlice<UInt8>) {
        process?.send(data: data)
    }

    func resize(_ size: TerminalSize) {
        self.size = size
        guard let process, process.running else { return }
        var windowSize = size.windowSize
        _ = PseudoTerminalHelpers.setWinSize(masterPtyDescriptor: process.childfd, windowSize: &windowSize)
    }

    var hasRunningCommand: Bool {
        guard let process, exit != nil, let foreground = foregroundGroup(of: process) else { return false }
        return foreground != process.shellPid
    }

    func close() async {
        // exit is cleared once the shell ended, so from here on its process ID isn't reaped yet.
        guard let process, exit != nil else { return }
        exit = nil
        output = nil
        let reaper = ShellReaper(pid: process.shellPid)
        reaper.hangUp(foreground: foregroundGroup(of: process))
        // Closes SwiftTerm's side and stops its exit monitoring. An interactive shell can ignore the SIGTERM it sends.
        process.terminate()
        await reaper.waitForExit()
    }

    private func foregroundGroup(of process: LocalProcess) -> pid_t? {
        let group = tcgetpgrp(process.childfd)
        return group > 0 ? group : nil
    }

    // LocalProcess calls its delegate on the main queue.

    nonisolated func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        MainActor.assumeIsolated {
            let exit = self.exit
            self.exit = nil
            exit?(ShellExit(waitStatus: exitCode ?? 0))
        }
    }

    nonisolated func dataReceived(slice: ArraySlice<UInt8>) {
        MainActor.assumeIsolated { output?(slice) }
    }

    nonisolated func getWindowSize() -> winsize {
        MainActor.assumeIsolated { size }.windowSize
    }
}

nonisolated enum DescriptorHygiene {
    /// Marks every open descriptor of this process, 3 and above, close-on-exec, so a shell started with forkpty
    /// doesn't inherit Quetzal's pipes and files.
    static func markOpenDescriptorsCloseOnExec() {
        let listed = openDescriptors(of: getpid())
        for descriptor in listed.isEmpty ? Array(0..<getdtablesize()) : listed where descriptor >= 3 {
            let flags = fcntl(descriptor, F_GETFD)
            if flags >= 0, flags & FD_CLOEXEC == 0 { _ = fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) }
        }
    }

    /// The open descriptors of pid. Empty when they can't be read.
    static func openDescriptors(of pid: pid_t) -> [Int32] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        var capacity = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / stride
        while capacity > 0 {
            var entries = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
            let size = Int32(capacity * stride)
            let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &entries, size)
            guard filled > 0 else { return [] }
            // A full buffer may have cut the list off.
            if filled < size { return entries.prefix(Int(filled) / stride).map(\.proc_fd) }
            capacity *= 2
        }
        return []
    }
}

/// Waits for a shell to exit after it was hung up, and kills it after 2 seconds. Never signals a reaped pid.
nonisolated final class ShellReaper: Sendable {
    private struct State {
        var isReaped = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let pid: pid_t
    private let signal: @Sendable (pid_t, Int32) -> Int32
    private let state = Mutex(State())

    /// signal is kill(2); tests pass a recorder.
    init(pid: pid_t, signal: @escaping @Sendable (pid_t, Int32) -> Int32 = { kill($0, $1) }) {
        self.pid = pid
        self.signal = signal
    }

    /// Sends SIGHUP to the foreground process group, unless it is the shell's, and to the shell.
    func hangUp(foreground: pid_t?) {
        state.withLock { state in
            guard !state.isReaped else { return }
            if let foreground, foreground != pid { _ = signal(-foreground, SIGHUP) }
            _ = signal(pid, SIGHUP)
        }
    }

    /// Returns once the shell is reaped. A shell that can't be killed, such as one replaced by sudo with exec, must not
    /// keep Quetzal from quitting, so this also returns when SIGKILL fails or hasn't ended the shell after 2 seconds.
    /// The shell is still reaped when it exits later.
    func waitForExit() async {
        await withCheckedContinuation { continuation in
            state.withLock { $0.waiter = continuation }
            DispatchQueue.global().async { [self] in
                // Waits without reaping, so the pid stays the shell's until it is reaped under the lock.
                var info = siginfo_t()
                while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
                state.withLock { state in
                    var status: Int32 = 0
                    while waitpid(pid, &status, 0) == -1, errno == EINTR {}
                    state.isReaped = true
                }
                resumeWaiter()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
                let isEnding = state.withLock { $0.isReaped || signal(pid, SIGKILL) == 0 }
                guard isEnding else { return resumeWaiter() }
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in resumeWaiter() }
            }
        }
    }

    private func resumeWaiter() {
        let waiter = state.withLock { state in
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}
