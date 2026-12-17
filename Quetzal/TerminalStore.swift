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

/// Every terminal of the app, one per worktree, shared by all windows.
@MainActor @Observable
final class TerminalStore {
    private var terminals: [String: WorktreeTerminal] = [:]
    /// Worktree folders whose terminal is shown, shared by all windows and not saved.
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
        shown.insert(folder)
        // display comes only after the panel appears, so the host is set here.
        if terminal.host == nil { terminal.host = window }
        terminal.pendingFocus = UUID()
    }

    /// Hides the terminal in every window. The shell keeps running.
    func hide(_ worktree: GitWorktree) {
        let folder = Self.folder(worktree)
        shown.remove(folder)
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
        for (other, terminal) in terminals where other != folder && terminal.host == window {
            terminal.pendingFocus = nil
            terminal.host = displayed.first { $0.value == other }?.key
        }
        if let folder, let terminal = terminals[folder], terminal.host == nil { terminal.host = window }
    }

    /// Shows the worktree's terminal in window even when another window does, and asks for focus.
    func showHere(_ worktree: GitWorktree, window: UUID) {
        guard let terminal = terminal(for: worktree) else { return }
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
    /// left the list.
    func closeTerminals(in repository: RepositoryID) {
        for (folder, terminal) in terminals where terminal.repository == repository { close(folder) }
    }

    /// Terminals with a running command, which quitting asks about.
    var busyCount: Int {
        terminals.values.filter(\.hasRunningCommand).count
    }

    /// Ends every shell and returns once each is reaped or given up on, including those still ending after an earlier
    /// close.
    func closeAll() async {
        for folder in Array(terminals.keys) { close(folder) }
        for task in Array(closing.values) { await task.value }
    }

    @discardableResult
    private func close(_ folder: String) -> Task<Void, Never>? {
        shown.remove(folder)
        guard let terminal = terminals.removeValue(forKey: folder) else { return nil }
        let id = UUID()
        let task = Task {
            await terminal.close()
            closing[id] = nil
        }
        closing[id] = task
        return task
    }

    private static func folder(_ worktree: GitWorktree) -> String {
        worktree.resolvedDirectory.path
    }
}
