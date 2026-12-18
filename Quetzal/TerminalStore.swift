import AppKit
import Observation
import SwiftTerm

nonisolated enum TerminalState: Equatable, Sendable {
    case running
    case exited(ShellExit)
    case failed(TerminalStartError)
}

/// A worktree's shell, or a command from the chat, and the view that shows it.
@MainActor @Observable
final class WorktreeTerminal: TerminalViewDelegate {
    /// GitWorktree.directory.
    let worktree: URL
    /// The repository it was opened from. nil for a command, which belongs to its session.
    let repository: RepositoryID?
    private(set) var state = TerminalState.running
    /// The window showing view. nil when none. Set only by TerminalStore.
    fileprivate(set) var host: UUID?
    /// A request to make view the first responder once, set to a new ID by show, restart, and showHere. Cleared when
    /// the host window did so, and when it stops showing the terminal before that, so returning to the worktree never
    /// takes focus.
    fileprivate(set) var pendingFocus: UUID?
    @ObservationIgnored let view = QuetzalTerminalView()
    @ObservationIgnored private let connection: any TerminalConnection

    /// onOutput is called after view took the output, and onExit after state changed.
    init(worktree: URL, repository: RepositoryID?, connection: any TerminalConnection,
         onOutput: @escaping () -> Void = {}, onExit: @escaping (ShellExit) -> Void = { _ in }) {
        self.worktree = worktree
        self.repository = repository
        self.connection = connection
        view.terminalDelegate = self
        do {
            try connection.start(in: worktree, size: view.size,
                                 output: { [weak self] in
                                     self?.view.feed(byteArray: $0)
                                     onOutput()
                                 },
                                 exit: { [weak self] in
                                     self?.state = .exited($0)
                                     onExit($0)
                                 })
        } catch {
            state = .failed(error)
        }
    }

    var hasRunningCommand: Bool { connection.hasRunningCommand }

    func close() async {
        await connection.close()
    }

    // TerminalView calls its delegate on the main thread.

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        MainActor.assumeIsolated { connection.send(data) }
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { connection.resize(view.size) }
    }

    /// Opens web links only, because any output, such as a file's contents, can contain a link.
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        MainActor.assumeIsolated { _ = NSWorkspace.shared.open(url) }
    }

    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        guard let text = String(data: content, encoding: .utf8) else { return }
        MainActor.assumeIsolated {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    /// Denied, so output can't read what the user copied elsewhere.
    nonisolated func clipboardRead(source: TerminalView) -> Data? { nil }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

/// A command from the chat that the panel shows in place of the worktree's shell.
struct OpenCommand {
    let run: CommandRun
    /// Kept here because the run lets go of it when the command ends.
    let terminal: WorktreeTerminal
    /// The repository whose worktree it was opened in.
    let repository: RepositoryID
}

/// Every terminal of the app, one per worktree, shared by all windows, and the commands shown in their place.
@MainActor @Observable
final class TerminalStore {
    private var terminals: [String: WorktreeTerminal] = [:]
    /// The command each worktree's panel shows. Its session owns the process.
    private var commands: [String: OpenCommand] = [:]
    /// Worktree folders whose panel is shown, shared by all windows and not saved. Each has a terminal or a command.
    private var shown: Set<String> = []
    /// The worktree folder whose panel each window shows.
    @ObservationIgnored private var displayed: [UUID: String] = [:]
    /// Terminals already removed from the store whose shells haven't ended yet.
    @ObservationIgnored private var closing: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private let makeConnection: () -> any TerminalConnection

    init(makeConnection: @escaping () -> any TerminalConnection) {
        self.makeConnection = makeConnection
    }

    func terminal(for worktree: GitWorktree) -> WorktreeTerminal? {
        terminals[Self.folder(worktree)]
    }

    func command(for worktree: GitWorktree) -> OpenCommand? {
        commands[Self.folder(worktree)]
    }

    /// What the panel shows: the open command, or the worktree's shell.
    func panelTerminal(for worktree: GitWorktree) -> WorktreeTerminal? {
        command(for: worktree)?.terminal ?? terminal(for: worktree)
    }

    func isShown(_ worktree: GitWorktree) -> Bool {
        shown.contains(Self.folder(worktree))
    }

    /// Starts a shell when the worktree has none, shows it, and asks for keyboard focus. When no window shows the
    /// terminal, window does from now on.
    func show(_ worktree: GitWorktree, from repository: RepositoryID, window: UUID) {
        let folder = Self.folder(worktree)
        let terminal = terminals[folder]
            ?? WorktreeTerminal(worktree: worktree.directory, repository: repository, connection: makeConnection())
        terminals[folder] = terminal
        dropCommand(folder)
        shown.insert(folder)
        // display comes only after the panel appears, so the host is set here.
        if terminal.host == nil { terminal.host = window }
        terminal.pendingFocus = UUID()
    }

    /// Shows a running command in window with its output so far, in place of the shell, and asks for focus. Does nothing
    /// after the command ended.
    func showCommand(_ run: CommandRun, in worktree: GitWorktree, from repository: RepositoryID, window: UUID) {
        guard let terminal = run.terminal else { return }
        let folder = Self.folder(worktree)
        if commands[folder]?.terminal !== terminal { dropCommand(folder) }
        commands[folder] = OpenCommand(run: run, terminal: terminal, repository: repository)
        shown.insert(folder)
        terminals[folder]?.pendingFocus = nil
        terminal.host = window
        terminal.pendingFocus = UUID()
    }

    /// Returns from a command to the worktree's shell in window, starting one when the worktree has none, and asks for
    /// focus.
    func showShell(_ worktree: GitWorktree, from repository: RepositoryID, window: UUID) {
        show(worktree, from: repository, window: window)
        terminal(for: worktree)?.host = window
    }

    /// Hides the panel in every window. The shell and the command keep running, and the panel shows the shell next time.
    func hide(_ worktree: GitWorktree) {
        let folder = Self.folder(worktree)
        shown.remove(folder)
        dropCommand(folder)
        terminals[folder]?.pendingFocus = nil
    }

    /// A new terminal with a new shell in place of an exited or failed one. Keeps the host and asks for focus.
    func restart(_ worktree: GitWorktree) {
        let folder = Self.folder(worktree)
        guard let ended = terminals[folder], ended.state != .running else { return }
        let terminal = WorktreeTerminal(worktree: ended.worktree, repository: ended.repository, connection: makeConnection())
        terminal.host = ended.host
        terminal.pendingFocus = UUID()
        terminals[folder] = terminal
    }

    /// Ends the shell, removes the terminal, and returns once the shell is reaped or TerminalConnection.close gave up.
    /// A command that another window opened meanwhile stays in the panel.
    func close(_ worktree: GitWorktree) async {
        await close(Self.folder(worktree))?.value
    }

    /// Whether closing asks first: while a command runs in the terminal.
    func needsConfirmationToClose(_ worktree: GitWorktree) -> Bool {
        terminal(for: worktree)?.hasRunningCommand == true
    }

    /// Records which worktree's panel window shows; nil when it shows none or closed. A terminal window stops showing
    /// moves to another window that shows the same worktree, or to none. A terminal window starts showing becomes
    /// window's when no window shows it.
    func display(_ worktree: GitWorktree?, in window: UUID) {
        let folder = worktree.map(Self.folder)
        displayed[window] = folder
        for (other, terminal) in Array(terminals) + commands.mapValues(\.terminal) where terminal.host == window && other != folder {
            terminal.pendingFocus = nil
            terminal.host = displayed.first { $0.value == other }?.key
        }
        guard let folder else { return }
        for terminal in [terminals[folder], commands[folder]?.terminal] where terminal?.host == nil { terminal?.host = window }
    }

    /// Shows what the worktree's panel shows in window even when another window does, and asks for focus.
    func showHere(_ worktree: GitWorktree, window: UUID) {
        terminal(for: worktree)?.host = window
        guard let terminal = panelTerminal(for: worktree) else { return }
        terminal.host = window
        terminal.pendingFocus = UUID()
    }

    /// Call after the host window made the terminal's view its first responder for request. A late call for an older
    /// request does nothing.
    func focusTaken(_ terminal: WorktreeTerminal, request: UUID) {
        if terminal.pendingFocus == request { terminal.pendingFocus = nil }
    }

    func hasTerminals(in repository: RepositoryID) -> Bool {
        terminals.values.contains { $0.repository == repository }
    }

    func hasRunningCommand(in repository: RepositoryID) -> Bool {
        terminals.values.contains { $0.repository == repository && $0.hasRunningCommand }
    }

    /// Ends every terminal opened from repository without waiting, including terminals hidden because their worktree
    /// left the list. Commands opened from it leave the panel, and their sessions stop them.
    func closeTerminals(in repository: RepositoryID) {
        for (folder, command) in commands where command.repository == repository {
            dropCommand(folder)
            hideIfEmpty(folder)
        }
        for (folder, terminal) in terminals where terminal.repository == repository { close(folder) }
    }

    /// Terminals with a running command, which quitting asks about.
    var busyCount: Int {
        terminals.values.filter(\.hasRunningCommand).count
    }

    /// Ends every shell and returns once each is reaped or given up on, including those still ending after an earlier
    /// close.
    func closeAll() async {
        for folder in Array(commands.keys) {
            dropCommand(folder)
            hideIfEmpty(folder)
        }
        for folder in Array(terminals.keys) { close(folder) }
        for task in Array(closing.values) { await task.value }
    }

    @discardableResult
    private func close(_ folder: String) -> Task<Void, Never>? {
        guard let terminal = terminals.removeValue(forKey: folder) else { return nil }
        hideIfEmpty(folder)
        let id = UUID()
        let task = Task {
            await terminal.close()
            closing[id] = nil
        }
        closing[id] = task
        return task
    }

    /// Takes the command out of the panel. Follow with hideIfEmpty unless a shell takes its place.
    private func dropCommand(_ folder: String) {
        guard let command = commands.removeValue(forKey: folder) else { return }
        command.terminal.host = nil
        command.terminal.pendingFocus = nil
    }

    private func hideIfEmpty(_ folder: String) {
        if terminals[folder] == nil, commands[folder] == nil { shown.remove(folder) }
    }

    private static func folder(_ worktree: GitWorktree) -> String {
        worktree.resolvedDirectory.path
    }
}
