import Foundation
import Observation

/// The state shown at the trailing edge of a session row.
enum SessionRowState: Equatable {
    case none
    case running
    case waitingForApproval
    case disconnected
}

/// Every session of the app, shared by all windows, and the index that saves them.
@MainActor @Observable
final class SessionStore {
    /// Every session. The order of the array is each session's position.
    private(set) var records: [SessionRecord] = []
    /// Why the index couldn't be read. nil when it was read.
    private(set) var loadProblem: String?
    /// Worktree folders whose rows are collapsed, shared by all windows and not saved.
    private var collapsed: Set<String> = []

    @ObservationIgnored private let index: SessionIndex?
    @ObservationIgnored private let makeSession: (SessionRecord) -> ChatSession
    @ObservationIgnored private var sessions: [SessionID: ChatSession] = [:]
    /// The repository each session's CLI was started or resumed from. Kept in memory only.
    @ObservationIgnored private var launchRepository: [SessionID: RepositoryID] = [:]
    /// Sessions started in a folder outside Git. They stay in memory and never reach the index.
    @ObservationIgnored private var memoryOnly: Set<SessionID> = []

    /// index nil keeps the sessions in memory only. makeSession creates the session of a record read from the index.
    init(index: SessionIndex?, makeSession: @escaping (SessionRecord) -> ChatSession) {
        self.index = index
        self.makeSession = makeSession
        switch index?.load() {
        case .loaded(let records): self.records = records
        case .unreadable(let reason): loadProblem = reason
        case nil: break
        }
    }

    /// The sessions listed under worktree. An unavailable worktree lists none. Sessions started in the folder outside
    /// Git stay listed after it becomes a repository's worktree.
    func records(in worktree: GitWorktree, repositoryIdentity: OpenedFolderIdentity) -> [SessionRecord] {
        guard !worktree.isPrunable else { return [] }
        let folder = worktree.resolvedDirectory.path
        return records.filter {
            $0.worktree == folder && (memoryOnly.contains($0.id)
                || $0.repositoryIdentity.map(OpenedFolderIdentity.repository) == repositoryIdentity)
        }
    }

    func record(_ id: SessionID) -> SessionRecord? {
        records.first { $0.id == id }
    }

    /// The session of a listed record. A record read from the index gets a closed session on the first call.
    func session(_ id: SessionID) -> ChatSession? {
        if let session = sessions[id] { return session }
        guard let record = record(id) else { return nil }
        let session = makeSession(record)
        watchTitle(of: session, id: id)
        sessions[id] = session
        return session
    }

    func rowState(_ id: SessionID) -> SessionRowState {
        guard let session = sessions[id] else { return .none }
        if !session.approvals.isEmpty { return .waitingForApproval }
        if session.hasRunningCommand { return .running }
        switch session.phase {
        case .sending, .running, .interrupting, .resuming: return .running
        case .disconnected: return .disconnected
        case .setup, .connecting, .ready, .closed: return .none
        }
    }

    /// Adds a session whose first request was accepted at the bottom of its worktree, saves the index unless the
    /// session is outside Git, and returns its ID. nil when the session has no CLI session ID or worktree.
    @discardableResult
    func adopt(_ session: ChatSession, in repository: RepositoryID,
               repositoryIdentity: OpenedFolderIdentity) -> SessionID? {
        guard let cliSessionID = session.cliSessionID, let worktree = session.worktree else { return nil }
        let identity: GitRepositoryIdentity? = switch repositoryIdentity {
        case .repository(let identity): identity
        case .folder: nil
        }
        let record = SessionRecord(id: SessionID(), provider: session.provider, cliSessionID: cliSessionID,
                                   worktree: Self.folder(worktree), repositoryIdentity: identity, name: session.title)
        // Not observed, so it is set before records.
        if identity == nil { memoryOnly.insert(record.id) }
        records.append(record)
        sessions[record.id] = session
        launchRepository[record.id] = repository
        watchTitle(of: session, id: record.id)
        save(after: record.id)
        return record.id
    }

    /// A startup keeps its original repository, while the window selection follows the current catalog.
    func adoptStarted(_ session: ChatSession, at started: WorkTarget,
                      in repositories: RepositoryList) -> (target: WorkTarget?, session: SessionID?) {
        let id = adopt(session, in: started.repositoryID, repositoryIdentity: started.repository.identity)
        guard let current = repositories.target(for: started.item) else { return (nil, nil) }
        guard let id, case .existing(let selection, _) = current,
              records(in: selection.worktree, repositoryIdentity: selection.repository.identity)
                  .contains(where: { $0.id == id }) else { return (current, nil) }
        return (current, id)
    }

    /// Moves id to just before target, or to the bottom of its worktree when target is nil.
    /// Does nothing when target is in another worktree.
    func move(_ id: SessionID, before target: SessionID?) {
        guard id != target, let moved = record(id),
              moved.repositoryIdentity != nil || memoryOnly.contains(id) else { return }
        if let target {
            guard let destination = record(target), isListedTogether(destination, moved) else { return }
        }
        records.removeAll { $0.id == id }
        let destination: Int
        if let target {
            guard let index = records.firstIndex(where: { $0.id == target }) else { return }
            destination = index
        } else {
            destination = (records.lastIndex { isListedTogether($0, moved) }).map { $0 + 1 } ?? records.endIndex
        }
        records.insert(moved, at: destination)
        save(after: id)
    }

    /// Whether two sessions can be listed under the same row.
    private func isListedTogether(_ first: SessionRecord, _ second: SessionRecord) -> Bool {
        guard first.worktree == second.worktree else { return false }
        if memoryOnly.contains(first.id) || memoryOnly.contains(second.id) { return true }
        return first.repositoryIdentity != nil && first.repositoryIdentity == second.repositoryIdentity
    }

    /// Close Session: stops the CLI and keeps the row and the index entry.
    func close(_ id: SessionID) async {
        await sessions[id]?.closeKeepingRecord()
    }

    /// Whether the CLI or a command is running, so Close Session can stop it.
    func canClose(_ id: SessionID) -> Bool {
        sessions[id]?.isActive == true
    }

    /// Whether closing asks first: while a request or a command runs or a request waits for approval.
    func needsConfirmationToClose(_ id: SessionID) -> Bool {
        [.running, .waitingForApproval].contains(rowState(id))
    }

    /// Records the repository of the selected row right before a closed or disconnected session resumes or runs a command.
    func beginResume(_ id: SessionID, in repository: RepositoryID) {
        launchRepository[id] = repository
    }

    /// Closes every session whose CLI or commands were started from repository, including sessions hidden because their
    /// worktree left the list.
    func closeSessions(in repository: RepositoryID) {
        for (id, launched) in launchRepository where launched == repository {
            if let session = sessions[id], session.isActive { session.closeKeepingRecordImmediately() }
        }
    }

    func hasLiveSession(in repository: RepositoryID) -> Bool {
        launchRepository.contains { id, launched in
            launched == repository && sessions[id]?.isActive == true
        }
    }

    func hasRunningCommand(in repository: RepositoryID) -> Bool {
        launchRepository.contains { id, launched in
            launched == repository && sessions[id]?.hasRunningCommand == true
        }
    }

    /// Whether a session's CLI or a command is running in the worktree folder.
    func isUsing(_ worktree: URL) -> Bool {
        let folder = Self.folder(worktree)
        return sessions.values.contains { session in
            session.isActive && session.worktree.map(Self.folder) == folder
        }
    }

    /// Sessions running a request or a command or waiting for approval, which quitting asks about.
    var busyCount: Int {
        sessions.keys.filter { [.running, .waitingForApproval].contains(rowState($0)) }.count
    }

    /// Stops every running CLI and command and returns once they have exited.
    func closeAll() async {
        let closing = sessions.values.filter(\.isActive).map { $0.closeKeepingRecordImmediately() }
        await withTaskGroup(of: Void.self) { group in
            for task in closing { group.addTask { await task.value } }
        }
    }

    /// Worktree rows start expanded.
    func isExpanded(_ worktree: GitWorktree) -> Bool {
        !collapsed.contains(worktree.resolvedDirectory.path)
    }

    func setExpanded(_ worktree: GitWorktree, _ isExpanded: Bool) {
        if isExpanded {
            collapsed.remove(worktree.resolvedDirectory.path)
        } else {
            collapsed.insert(worktree.resolvedDirectory.path)
        }
    }

    private func watchTitle(of session: ChatSession, id: SessionID) {
        session.onTitleChange = { [weak self] title in
            guard let self, let title, let index = records.firstIndex(where: { $0.id == id }),
                  records[index].name != title else { return }
            records[index].name = title
            save(after: id)
        }
    }

    /// Saves the index after id was added, named, or moved. Does nothing for a session outside Git.
    /// Failures keep the index in memory, and the next change writes it again.
    private func save(after id: SessionID) {
        guard !memoryOnly.contains(id) else { return }
        try? index?.save(records.filter { !memoryOnly.contains($0.id) })
    }

    private static func folder(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }
}
