import Foundation
import Observation

nonisolated struct WorktreeSelection: Identifiable, Sendable {
    let id = UUID()
    let worktree: GitWorktree
    let repository: RepositoryWorktrees
}

nonisolated enum WorkTarget: Sendable {
    case existing(WorktreeSelection, RepositoryID)
    case newWorktree(RepositoryWorktrees, RepositoryID)

    var item: WorktreeListItem {
        switch self {
        case .existing(let selection, let id): .worktree(id, selection.worktree.id)
        case .newWorktree(_, let id): .newWorktree(id)
        }
    }

    var repository: RepositoryWorktrees {
        switch self {
        case .existing(let selection, _): selection.repository
        case .newWorktree(let repository, _): repository
        }
    }

    var repositoryID: RepositoryID {
        switch self {
        case .existing(_, let id), .newWorktree(_, let id): id
        }
    }

    // WorktreeSelection.id は選ぶたびに変わるので、項目とリポジトリで比べる。
    fileprivate func isSame(as other: WorkTarget) -> Bool {
        item == other.item && repository.identity == other.repository.identity
    }
}

nonisolated extension RepositoryWorktrees {
    func target(for item: WorktreeListItem, in id: RepositoryID) -> WorkTarget? {
        guard item.repository == id else { return nil }
        switch item {
        case .worktree(_, let directory):
            return entries.first { $0.id == directory && !$0.isPrunable }
                .map { .existing(WorktreeSelection(worktree: $0, repository: self), id) }
        case .newWorktree:
            return .newWorktree(self, id)
        }
    }
}

nonisolated struct SessionLaunch: Sendable {
    let provider: Provider
    let settings: ModelSettings
}

/// How the setup screen resolved the CLI executable right after Send.
enum ExecutableChoice {
    case found(URL)
    /// The file panel was canceled.
    case canceled
    /// The chosen file isn't executable.
    case notExecutable
}

nonisolated struct WorktreeStartServices: Sendable {
    var base: @Sendable (RepositoryWorktrees) async throws -> NewWorktreeBase
    var fetch: @Sendable (NewWorktreeBase) async throws -> String?
    var takenNames: @Sendable (NewWorktreeBase, RepositoryWorktrees) async throws -> TakenNames
    var createBranch: @Sendable (WorkNames, NewWorktreeBase, String?) async throws -> NewBranch
    var addWorktree: @Sendable (NewBranch, RepositoryWorktrees) async throws -> CreatedWorktree
    var remove: @Sendable (NewBranch) async -> WorktreeRemoval
    var list: @Sendable (RepositoryWorktrees) async throws -> RepositoryWorktrees
    var validate: @Sendable (WorktreeSelection) async throws -> URL

    static let live: WorktreeStartServices = {
        let creator = GitWorktreeCreator()
        return WorktreeStartServices(
            base: { try await creator.base(for: $0) },
            fetch: { try await creator.fetch($0) },
            takenNames: { try await creator.takenNames($0, in: $1) },
            createBranch: { try await creator.createBranch($0, from: $1, fetchError: $2) },
            addWorktree: { try await creator.addWorktree($0, in: $1) },
            remove: { await creator.remove($0) },
            list: { try await creator.list($0) },
            validate: { try await GitWorktreeCatalog().validate($0.worktree, in: $0.repository) }
        )
    }()
}

/// The worktree selection on the setup screen, and starting a session from its first message.
@MainActor @Observable
final class WorktreeSessionStart {
    enum Step: Equatable {
        case naming
        case creating(branch: String)
        case starting(Provider)
        /// Removing what a failed or canceled startup created. Can't be canceled.
        case removing(branch: String)

        var label: String {
            switch self {
            case .naming: "Naming the worktree…"
            case .creating(let branch): "Creating \(branch)…"
            case .starting(let provider): "Starting \(provider.rawValue)…"
            case .removing(let branch): "Removing \(branch)…"
            }
        }

        var canCancel: Bool {
            if case .removing = self { return false }
            return true
        }
    }

    private enum Restoration: Equatable {
        case notBegun
        case waiting(SavedSelection)
        case ended
    }

    private struct Attempt {
        let id = UUID()
        let session: ChatSession
        /// The repository startup began in.
        let repository: RepositoryID
        /// Set once the CLI is being started, so canceling also closes the session.
        var launched = false
        /// Set right before createBranch is called. From then on, canceling leaves removal to run.
        var mayHaveCreated = false
        /// The branch name shown while removing.
        var branchName: String?
        /// The task closing the CLI, set when startup fails or is canceled after starting it, awaited before removing.
        var closing: Task<Void, Never>?
        /// The worktree folder startup uses: the selected worktree's folder from start(), or the new worktree's folder
        /// once addWorktree returns. Read by sessionPlace.
        var worktree: URL?
    }

    private(set) var target: WorkTarget?
    private(set) var pendingTarget: WorkTarget?
    /// The repository list isn't empty. Set by the window through repositoriesChanged.
    private(set) var hasRepository = false
    private(set) var error: String?
    /// What removing a failed or canceled startup's branch and worktree left. Cleared with error.
    private(set) var removal: WorktreeRemoval?
    private(set) var step: Step?
    /// The repository the CLI was last started in. Registers the session until it returns to setup.
    private var launchedRepository: RepositoryID?
    private var restoration = Restoration.notBegun
    /// The last target this window chose, for LastSelection. Changes, with a new id, only when target becomes
    /// non-nil through request, confirmSwitch, finishOpening, a restoration that selects, or a started worktree.
    /// Clearing the target, a restoration that selects nothing, and pendingTarget never change it.
    private(set) var lastChoice: SelectionChoice?
    /// The setup screen's composer. Cleared only when the first request has started.
    var draft = ""

    @ObservationIgnored private let namer: WorkNamer
    @ObservationIgnored private let services: WorktreeStartServices
    @ObservationIgnored private var attempt: Attempt?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// The repository this window last opened, whose New Worktree is selected when it loads.
    @ObservationIgnored private var opening: UUID?

    init(namer: WorkNamer, services: WorktreeStartServices = .live) {
        self.namer = namer
        self.services = services
    }

    var isStarting: Bool { step != nil }
    var selectedItem: WorktreeListItem? { (pendingTarget ?? target)?.item }

    /// Why Send is unavailable, other than a blank message. nil when it can send.
    var unavailableReason: String? {
        guard hasRepository else { return "Open a repository in the sidebar to start a session." }
        guard let target else { return "Select a worktree in the sidebar." }
        if case .newWorktree(let repository, _) = target { return repository.newWorktree.unavailableReason }
        return nil
    }

    var canSend: Bool {
        !isStarting && unavailableReason == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func request(_ next: WorkTarget, sessionActive: Bool) {
        guard !isStarting else { return }
        opening = nil
        restoration = .ended
        choose(next, sessionActive: sessionActive)
    }

    /// What the window should write to scene storage. nil while a restoration is waiting or hasn't begun,
    /// so a window never overwrites its saved selection before restoring it.
    var selectionToSave: SavedSelection? {
        restoration == .ended ? SavedSelection(target) : nil
    }

    /// Starts restoring saved, once per window. nil ends restoration right away with nothing selected.
    /// The selection is applied by repositoriesChanged when restoration(of:) gives .select or .nothing.
    func beginRestoring(_ saved: SavedSelection?, in repositories: RepositoryList) {
        guard restoration == .notBegun else { return }
        guard let saved, saved != .nothing else {
            restoration = .ended
            return
        }
        restoration = .waiting(saved)
        continueRestoring(repositories)
    }

    // アラートのボタンの処理と isPresented の setter（cancelSwitch）はどちらが先に
    // 走るか決まっていないので、pendingTarget を読まずに渡された作業先へ切り替える。
    func confirmSwitch(to next: WorkTarget) {
        pendingTarget = nil
        select(next)
    }

    func cancelSwitch() {
        pendingTarget = nil
    }

    /// Marks that this window opened a repository. A later request() or beginOpening() cancels the selection
    /// that would follow this one.
    func beginOpening() -> UUID {
        let token = UUID()
        opening = token
        restoration = .ended
        return token
    }

    /// Selects target, or asks to switch when sessionActive, unless the token is no longer current.
    /// Does nothing while starting, and the token is spent either way.
    func finishOpening(_ token: UUID, target next: WorkTarget, sessionActive: Bool) {
        guard opening == token else { return }
        opening = nil
        restoration = .ended
        guard !isStarting else { return }
        choose(next, sessionActive: sessionActive)
    }

    /// Where this window's session is, for the window registry: while starting, the repository startup began in and
    /// the worktree folder once it is known (the selected worktree, or the new worktree once added); while phase isn't
    /// .setup, the repository the session was started in and session.worktree; otherwise nil. Never reads target.
    func sessionPlace(_ session: ChatSession) -> SessionPlace? {
        if let attempt { return SessionPlace(repository: attempt.repository, worktree: attempt.worktree) }
        guard session.phase != .setup, let launchedRepository else { return nil }
        return SessionPlace(repository: launchedRepository, worktree: session.worktree)
    }

    /// Call whenever repositories.version changes. Updates hasRepository and clears target, pendingTarget, error, and
    /// removal when their repository is gone, and otherwise rebuilds them from their repository's current list unless starting.
    /// If startup began in a removed repository, cancels it. If session isn't in setup
    /// and was started in a removed repository, closes it and returns the closing task; otherwise returns nil.
    /// Then re-evaluates a waiting restoration.
    @discardableResult
    func repositoriesChanged(_ repositories: RepositoryList, session: ChatSession) -> Task<Void, Never>? {
        var closing: Task<Void, Never>?
        if let attempt, repositories.entry(attempt.repository) == nil {
            cancel()
        } else if session.phase != .setup, let launchedRepository, repositories.entry(launchedRepository) == nil {
            closing = session.closeImmediately()
        }
        hasRepository = !repositories.entries.isEmpty
        if let target, repositories.entry(target.repositoryID) == nil {
            self.target = nil
            error = nil
            removal = nil
        }
        if let pendingTarget, repositories.entry(pendingTarget.repositoryID) == nil {
            self.pendingTarget = nil
        }
        // A repository read again, by reopening it or after another window created a worktree, can change what
        // New Worktree supports and which worktrees exist, so targets follow its current list. Startup keeps the
        // target it began with.
        if !isStarting {
            if let target, let current = repositories.target(for: target.item) { self.target = current }
            if let pendingTarget, let current = repositories.target(for: pendingTarget.item) { self.pendingTarget = current }
        }
        continueRestoring(repositories)
        return closing
    }

    private func continueRestoring(_ repositories: RepositoryList) {
        guard case .waiting(let saved) = restoration else { return }
        switch repositories.restoration(of: saved) {
        case .wait:
            return
        case .select(let next):
            restoration = .ended
            guard !isStarting else { return }
            select(next)
        case .nothing:
            restoration = .ended
        }
    }

    /// Starts a session with draft as its first message. Does nothing and returns nil unless canSend.
    /// Clears the previous error and removal, then calls executable, which may show a file panel.
    /// onWorktreesChanged gets the list read again after creating a worktree, when the request has started on it,
    /// and after removing what a failed or canceled startup created.
    /// isInUseElsewhere tells whether another window has a starting or running session in a worktree folder.
    /// Startup keeps what it created when it returns true for the new worktree's folder.
    @discardableResult
    func start(_ launch: SessionLaunch, session: ChatSession, executable: () -> ExecutableChoice,
               isInUseElsewhere: @escaping (URL) -> Bool,
               onWorktreesChanged: @escaping (RepositoryID, RepositoryWorktrees) -> Void) -> Task<Void, Never>? {
        guard canSend, let target else { return nil }
        error = nil
        removal = nil
        let url: URL
        switch executable() {
        case .found(let found):
            url = found
        case .canceled:
            return nil
        case .notExecutable:
            error = "Choose a file with execute permission."
            return nil
        }
        var next = Attempt(session: session, repository: target.repositoryID)
        if case .existing(let selection, _) = target { next.worktree = selection.worktree.directory }
        attempt = next
        let message = draft
        switch target {
        case .newWorktree: step = .naming
        case .existing: step = .starting(launch.provider)
        }
        let callbacks = Callbacks(isInUseElsewhere: isInUseElsewhere, onWorktreesChanged: onWorktreesChanged)
        let running = Task {
            await run(next.id, target: target, message: message, launch: launch, executable: url,
                      session: session, callbacks: callbacks)
        }
        task = running
        return running
    }

    /// Stops startup. Keeps the message and shows no error. Returns the session to setup if the CLI was being started.
    /// When startup may have created a branch, startup goes on to remove it and step becomes .removing until done.
    /// Does nothing while removing.
    func cancel() {
        guard var current = attempt, step?.canCancel != false else { return }
        task?.cancel()
        guard current.mayHaveCreated, let branch = current.branchName else {
            task = nil
            if current.launched { current.session.closeImmediately() }
            attempt = nil
            step = nil
            return
        }
        // The run task removes what startup created once the CLI has exited, so the attempt stays until then.
        if current.launched { current.closing = current.session.closeImmediately() }
        attempt = current
        step = .removing(branch: branch)
    }

    private struct Callbacks {
        let isInUseElsewhere: (URL) -> Bool
        let onWorktreesChanged: (RepositoryID, RepositoryWorktrees) -> Void
    }

    private func run(_ id: UUID, target: WorkTarget, message: String, launch: SessionLaunch, executable: URL,
                     session: ChatSession, callbacks: Callbacks) async {
        let directory: URL
        var title: String?
        var notices: [String] = []
        var created: CreatedWorktree?
        var branch: NewBranch?
        switch target {
        case .existing(let selection, _):
            do {
                directory = try await services.validate(selection)
            } catch {
                guard isCurrent(id) else { return }
                finish()
                self.target = nil
                self.error = error.localizedDescription
                return
            }
            guard isCurrent(id) else { return }
        case .newWorktree(let repository, _):
            do {
                let base = try await services.base(repository)
                guard isCurrent(id) else { return }
                let names = try await namer.names(for: message, provider: launch.provider, executable: executable)
                guard isCurrent(id) else { return }
                var unique = try await uniqued(names, base: base, repository: repository)
                guard isCurrent(id) else { return }
                step = .creating(branch: unique.branch)
                let fetchError = try await services.fetch(base)
                guard isCurrent(id) else { return }
                // Fetching can add remote-tracking branches that the names now collide with.
                unique = try await uniqued(names, base: base, repository: repository)
                guard isCurrent(id) else { return }
                step = .creating(branch: unique.branch)
                attempt?.mayHaveCreated = true
                attempt?.branchName = unique.branch
                let newBranch = try await services.createBranch(unique, base, fetchError)
                branch = newBranch
                guard isCurrent(id) else { throw CancellationError() }
                let worktree = try await services.addWorktree(newBranch, repository)
                attempt?.worktree = worktree.directory
                guard isCurrent(id) else { throw CancellationError() }
                created = worktree
                directory = worktree.directory
                title = unique.session
                if let fetchError {
                    notices.append("Couldn't fetch \(base.startPoint), so this worktree was created from the last fetched "
                                   + "\(base.startPoint). \(fetchError)")
                }
                step = .starting(launch.provider)
            } catch {
                // Once a branch may have been created, cancel() leaves the attempt for this task to finish.
                guard attempt?.id == id else { return }
                let reason = Task.isCancelled ? nil : error.localizedDescription
                if let branch {
                    await removeCreated(branch, in: target, error: reason, callbacks: callbacks)
                } else {
                    finish()
                    self.error = reason
                }
                return
            }
        }

        attempt?.launched = true
        launchedRepository = attempt?.repository
        await session.start(worktree: directory, settings: launch.settings, executable: executable,
                            provider: launch.provider, title: title, notices: notices)
        if isCurrent(id), session.phase == .ready {
            let accepted = await session.send(message)
            if isCurrent(id), accepted {
                finish()
                draft = ""
                if let created {
                    callbacks.onWorktreesChanged(target.repositoryID, created.selection.repository)
                    self.target = .existing(created.selection, target.repositoryID)
                    record(self.target)
                }
                return
            }
        }
        guard attempt?.id == id else { return }
        let reason: String?
        if Task.isCancelled {
            // cancel() has closed the session and kept the closing task in the attempt.
            reason = nil
        } else {
            // notice is cleared by closeImmediately, so read it first.
            reason = session.notice ?? "Couldn't start \(launch.provider.rawValue)."
            attempt?.closing = session.closeImmediately()
        }
        guard let branch else {
            finish()
            error = reason
            return
        }
        await removeCreated(branch, in: target, error: reason, callbacks: callbacks)
    }

    /// Removes what startup created once the CLI has exited, then returns to setup with error and the result.
    private func removeCreated(_ branch: NewBranch, in target: WorkTarget, error reason: String?,
                               callbacks: Callbacks) async {
        step = .removing(branch: branch.name)
        await attempt?.closing?.value
        let repository = target.repository, services = services
        let result: WorktreeRemoval
        let reloaded: RepositoryWorktrees?
        // Removal and reading the list again run in tasks that don't inherit cancellation, so a canceled
        // startup still finishes them.
        if callbacks.isInUseElsewhere(branch.destination) {
            result = .kept("Kept \(branch.destination.path) and branch \(branch.name) "
                           + "because another Quetzal window is using the worktree.")
            reloaded = await Task { try? await services.list(repository) }.value
        } else {
            (result, reloaded) = await Task {
                (await services.remove(branch), try? await services.list(repository))
            }.value
        }
        finish()
        if let reloaded { callbacks.onWorktreesChanged(target.repositoryID, reloaded) }
        // The repository may have been removed from the sidebar meanwhile, which clears the target.
        guard self.target?.repositoryID == target.repositoryID else { return }
        error = reason
        removal = result == .removed ? nil : result
        if let reloaded { self.target = .newWorktree(reloaded, target.repositoryID) }
    }

    private func uniqued(_ names: WorkNames, base: NewWorktreeBase, repository: RepositoryWorktrees) async throws -> WorkNames {
        let taken = try await services.takenNames(base, repository)
        guard let unique = names.uniqued(avoiding: taken) else { throw NewWorktreeError.namesTaken(branch: names.branch) }
        return unique
    }

    private func finish() {
        attempt = nil
        task = nil
        step = nil
    }

    private func choose(_ next: WorkTarget, sessionActive: Bool) {
        if let target, target.isSame(as: next) {
            record(next)
            return
        }
        if sessionActive {
            pendingTarget = next
        } else {
            select(next)
        }
    }

    private func select(_ next: WorkTarget) {
        record(next)
        if let target, target.isSame(as: next) { return }
        target = next
        error = nil
        removal = nil
    }

    private func record(_ choice: WorkTarget?) {
        guard let choice else { return }
        lastChoice = SelectionChoice(selection: SavedSelection(choice), id: UUID())
    }

    private func isCurrent(_ id: UUID) -> Bool {
        !Task.isCancelled && attempt?.id == id
    }
}
