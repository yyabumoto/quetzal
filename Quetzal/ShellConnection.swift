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

    /// How a command's result says it, such as "Exit code 1".
    var resultText: String {
        switch self {
        case .status(let status): "Exit code \(status)"
        case .signal(let signal): "Ended by signal \(signal)"
        }
    }

    /// Whether ⌃C ended it. A shell exits with 130 when SIGINT ended its command.
    var isInterrupt: Bool {
        self == .signal(SIGINT) || self == .status(128 + SIGINT)
    }
}

nonisolated enum TerminalStartError: Error, Equatable, Sendable {
    /// No login shell, SHELL, or /bin/zsh is executable.
    case noShell
    /// The worktree folder isn't a directory any more.
    case worktreeMissing(path: String)
    /// forkpty failed.
    case launchFailed(shell: String)

    var message: String { "Couldn't start the shell: \(reason)" }

    var reason: String {
        switch self {
        case .noShell: "Quetzal couldn't find an executable login shell, SHELL, or /bin/zsh."
        case .worktreeMissing(let path): "The folder \(path) no longer exists."
        case .launchFailed(let shell): "Quetzal couldn't open a pseudo-terminal for \(shell)."
        }
    }
}

/// The child side of a terminal. A shell on a pseudo-terminal in the app, canned output in UI fixtures.
/// Every member runs on the main actor, and output and exit are called on it.
protocol TerminalConnection: AnyObject {
    /// output can still be called after exit, with what the shell wrote before it ended, unless it ran a script.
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

nonisolated extension ShellCommand {
    /// The arguments that run script in this shell as an interactive shell.
    func arguments(running script: String) -> [String] {
        ["-i", "-c", scriptPrefix + script]
    }

    /// Runs after the user's startup files, which can set PAGER. Has no line break, so the line numbers in the shell's
    /// error messages are the script's.
    ///
    /// The rest makes ⌃C end the script with status 130 instead of going on to the next line. Except in zsh, whose job
    /// control does this for most commands, set +m leaves commands in the shell's process group, so the shell gets the
    /// SIGINT too and its trap ends the script. zsh and bash 3 miss ⌃C when the first command of a pipeline ended before
    /// it, which the ERR traps cover. fish stops by itself, and csh and tcsh have no way to do this.
    private var scriptPrefix: String {
        let pager = "export PAGER=cat GIT_PAGER=cat; "
        let interrupt = "trap 'exit 130' INT; "
        return switch executable.lastPathComponent {
        // A function rather than a trap command, which would change $pipestatus for the script.
        case "zsh": interrupt + "TRAPZERR() { [[ $? == 130 ]] 2>/dev/null && exit 130 }; " + pager
        case "fish": pager
        case "bash", "sh":
            "set +m; " + interrupt
                + "case $BASH_VERSION in 3.*) trap '{ [ $? = 130 ] && exit 130; } 2>/dev/null' ERR;; esac; " + pager
        case "ksh", "dash": "set +m; " + interrupt + pager
        case "csh", "tcsh": "setenv PAGER cat; setenv GIT_PAGER cat; "
        default: ""
        }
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

/// A shell on a pseudo-terminal. With a script, the shell runs it and exits, and close also ends every process it started.
final class ShellConnection: TerminalConnection, LocalProcessDelegate {
    private let environment: [String: String]
    private let shell: () -> ShellCommand?
    private let script: String?
    private var process: LocalProcess?
    /// Set once the process is reaped, which can be before exit is called. Its ID can belong to another process then.
    private var isReaped = false
    private var receivedOutput = false
    private var size = TerminalSize(columns: 80, rows: 25, pixelWidth: 0, pixelHeight: 0)
    private var output: ((ArraySlice<UInt8>) -> Void)?
    private var exit: ((ShellExit) -> Void)?

    init(environment: [String: String] = ProcessInfo.processInfo.environment,
         shell: @escaping () -> ShellCommand? = {
             ShellCommand.login(accountShell: ShellCommand.accountShell(),
                                environment: ProcessInfo.processInfo.environment)
         }, script: String? = nil) {
        self.environment = environment
        self.shell = shell
        self.script = script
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
        // Nobody may be looking at a script's terminal to leave a pager.
        let pager = script == nil ? [:] : ["PAGER": "cat", "GIT_PAGER": "cat"]
        let environment = TerminalEnvironment.make(from: environment.merging(pager) { $1 }, directory: directory,
                                                   version: version)
        let process = LocalProcess(delegate: self)
        self.size = size
        self.output = output
        self.exit = exit
        // Nothing may come between these two calls: a descriptor another thread opens in between reaches the shell.
        DescriptorHygiene.markOpenDescriptorsCloseOnExec()
        process.startProcess(executable: command.executable.path, args: script.map(command.arguments(running:)) ?? [],
                             environment: environment, execName: command.argv0, currentDirectory: directory.path)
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
        guard let process, exit != nil, !isReaped, let foreground = foregroundGroup(of: process) else { return false }
        return foreground != process.shellPid
    }

    func close() async {
        guard let process, exit != nil else { return }
        exit = nil
        output = nil
        guard !isReaped else { return }
        if script != nil {
            let reaper = CommandReaper(shell: process.shellPid)
            reaper.hangUp()
            process.terminate()
            await reaper.waitForExit()
            return
        }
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
            isReaped = true
            let status = ShellExit(waitStatus: exitCode ?? 0)
            guard script != nil else { return reportExit(status) }
            Task {
                await waitForRemainingOutput(of: source)
                reportExit(status)
            }
        }
    }

    private func reportExit(_ status: ShellExit) {
        let exit = self.exit
        self.exit = nil
        exit?(status)
    }

    /// Returns once everything the process wrote was passed to output. SwiftTerm clears childfd when it read the end of
    /// the output, after it queued the last of it on the main queue.
    private func waitForRemainingOutput(of process: LocalProcess) async {
        let deadline = ContinuousClock.now + .seconds(1)
        while process.childfd != -1, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(10)) }
        repeat {
            receivedOutput = false
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        } while receivedOutput && process.childfd == -1
    }

    nonisolated func dataReceived(slice: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            receivedOutput = true
            output?(slice)
        }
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
