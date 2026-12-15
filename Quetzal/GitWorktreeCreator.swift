import Foundation

nonisolated struct NewWorktreeBase: Equatable, Sendable {
    /// The validated root of the main worktree.
    let main: URL
    /// For example "main".
    let defaultBranch: String

    var startPoint: String { "origin/\(defaultBranch)" }
    var folder: URL { main.appendingPathComponent(".worktrees", isDirectory: true) }
}

nonisolated struct CreatedWorktree: Sendable {
    /// The validated root of the new worktree.
    let directory: URL
    /// The new worktree in the list read again after creating it.
    let selection: WorktreeSelection
}

/// The branch a startup created, and where its worktree goes. Startup removes only what this describes.
nonisolated struct NewBranch: Equatable, Sendable {
    /// The validated root of the main worktree, where Git commands run.
    let main: URL
    /// For example "feat/copy-button".
    let name: String
    /// The object ID origin/<default-branch> pointed to when the branch was created.
    let startCommit: String
    /// <main>/.worktrees/<worktree name>. The worktree may not exist.
    let destination: URL
}

/// What removing a startup's branch and worktree left behind.
nonisolated enum WorktreeRemoval: Equatable, Sendable {
    /// Both are gone, or were never there.
    case removed
    /// Something was left on purpose. The text says what and why.
    case kept(String)
    /// A Git command failed. The text says what is left and Git's reason.
    case failed(String)

    /// The text for the setup screen. nil for .removed.
    var message: String? {
        switch self {
        case .removed: nil
        case .kept(let text), .failed(let text): text
        }
    }
}

nonisolated enum NewWorktreeError: LocalizedError, Equatable {
    case unsupported(NewWorktreeSupport)
    case mainUnavailable
    case noDefaultBranch
    case noStartPoint(branch: String, fetchError: String?)
    case namesTaken(branch: String)
    /// The folder chosen for new worktrees is missing or isn't a folder.
    case folderMissing(URL)
    case ignoreFile(String)
    case git(String)

    var errorDescription: String? {
        let prefix = "Couldn't create the worktree: "
        switch self {
        case .unsupported(let support):
            return support.unavailableReason ?? prefix + "this repository doesn't support it."
        case .mainUnavailable:
            return prefix + "the main worktree is no longer available. Open the repository again."
        case .noDefaultBranch:
            return prefix + "origin's default branch is unknown. "
                + "Run `git remote set-head origin --auto` in the repository, then send again."
        case .noStartPoint(let branch, let fetchError?):
            return prefix + "origin/\(branch) doesn't exist, and fetching it failed: \(fetchError)"
        case .noStartPoint(let branch, nil):
            return prefix + "origin/\(branch) doesn't exist."
        case .namesTaken(let branch):
            return prefix + "\(branch) and its numbered variants are all taken."
        case .folderMissing(let folder):
            return prefix + "the folder \(folder.path) no longer exists. Choose another folder in Settings, then send again."
        case .ignoreFile(let reason):
            return prefix + "couldn't update .gitignore: \(reason)"
        case .git(let line):
            return prefix + line
        }
    }
}

/// Creates a branch and worktree from origin's default branch in `<main worktree>/.worktrees/`.
nonisolated struct GitWorktreeCreator: Sendable {
    private let fetchTimeout: Duration
    private let catalog: GitWorktreeCatalog

    init(fetchTimeout: Duration = .seconds(30), catalog: GitWorktreeCatalog = GitWorktreeCatalog()) {
        self.fetchTimeout = fetchTimeout
        self.catalog = catalog
    }

    /// Validates the main worktree and reads origin and its default branch again.
    func base(for repository: RepositoryWorktrees) async throws -> NewWorktreeBase {
        guard case .available = repository.newWorktree else { throw NewWorktreeError.unsupported(repository.newWorktree) }
        guard let main = repository.mainWorktree else { throw NewWorktreeError.unsupported(.mainUnknown) }
        let directory: URL
        do {
            directory = try await catalog.validate(main, in: repository)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw NewWorktreeError.mainUnavailable
        }
        guard try await catalog.hasOrigin(in: directory) else { throw NewWorktreeError.unsupported(.noOrigin) }
        guard let branch = try await catalog.defaultBranch(in: directory) else { throw NewWorktreeError.noDefaultBranch }
        return NewWorktreeBase(main: directory, defaultBranch: branch)
    }

    /// Runs `git fetch origin <defaultBranch>`. Returns nil on success, or why it failed or timed out.
    /// When the task is canceled, stops Git and throws CancellationError.
    func fetch(_ base: NewWorktreeBase) async throws(CancellationError) -> String? {
        let timeout = fetchTimeout
        do {
            return try await withThrowingTaskGroup(of: String?.self) { group in
                group.addTask {
                    let output = try await GitCommand.run(["fetch", "origin", base.defaultBranch], in: base.main,
                                                          environment: ["GIT_TERMINAL_PROMPT": "0"],
                                                          cancellation: .terminate)
                    guard output.status != 0 else { return nil }
                    return output.errorLine ?? "git fetch exited with status \(output.status)."
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    return "Fetching timed out after \(timeout.formatted(.units(allowed: [.seconds], width: .wide)))."
                }
                defer { group.cancelAll() }
                return try await group.next() ?? nil
            }
        } catch {
            if Task.isCancelled { throw CancellationError() }
            return error.localizedDescription
        }
    }

    /// Local branches, remote-tracking branches without the remote name, folder names of existing worktrees,
    /// and names of entries in `.worktrees/`.
    func takenNames(_ base: NewWorktreeBase, in repository: RepositoryWorktrees) async throws -> TakenNames {
        let remotes = String(decoding: try await git(["remote"], in: base.main).stdout, as: UTF8.self)
            .split(whereSeparator: \.isNewline).map { "refs/remotes/\($0)/" }
            .sorted { $0.count > $1.count }
        let refs = try await git(["for-each-ref", "--format=%(refname)%09%(symref)", "refs/heads", "refs/remotes"],
                                 in: base.main)
        var taken = TakenNames()
        for line in String(decoding: refs.stdout, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 2, fields[1].isEmpty else { continue }
            let name = String(fields[0])
            if name.hasPrefix("refs/heads/") {
                taken.branches.insert(String(name.dropFirst("refs/heads/".count)))
            } else if let remote = remotes.first(where: { name.hasPrefix($0) }) {
                taken.branches.insert(String(name.dropFirst(remote.count)))
            }
        }
        taken.worktrees = Set(repository.entries.map(\.directory.lastPathComponent))
        if let items = try? FileManager.default.contentsOfDirectory(atPath: base.folder.path) {
            taken.worktrees.formUnion(items)
        }
        return taken
    }

    /// Checks the start point and resolves it to a commit, ignores `.worktrees/` in `.gitignore` when needed,
    /// and runs `git branch --no-track <branch> <commit>`. Once Git has created the branch, returns it even
    /// when the task is canceled; throws CancellationError only before that.
    func createBranch(_ names: WorkNames, from base: NewWorktreeBase, fetchError: String?) async throws -> NewBranch {
        let startPoint = try await GitCommand.run(
            ["rev-parse", "--verify", "--quiet", "refs/remotes/\(base.startPoint)^{commit}"], in: base.main)
        let commit = String(decoding: startPoint.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard startPoint.status == 0, !commit.isEmpty else {
            throw NewWorktreeError.noStartPoint(branch: base.defaultBranch, fetchError: fetchError)
        }

        let ignored = try await GitCommand.run(["check-ignore", "-q", "--no-index", ".worktrees/"], in: base.main)
        switch ignored.status {
        case 0: break
        case 1: try ignoreWorktrees(in: base.main)
        default: throw NewWorktreeError.git(ignored.errorLine ?? "git check-ignore exited with status \(ignored.status).")
        }

        try Task.checkCancellation()
        // Only this command's exit status shows that startup created the branch, so it runs in a task that
        // doesn't inherit cancellation, and its result is read even when startup is canceled meanwhile.
        let arguments = ["branch", "--no-track", names.branch, commit]
        _ = try await Task { try await git(arguments, in: base.main) }.value
        return NewBranch(main: base.main, name: names.branch, startCommit: commit,
                         destination: base.folder.appendingPathComponent(names.worktree, isDirectory: true))
    }

    /// Runs `git worktree add <destination> <branch>` and validates the new worktree in the list read again.
    func addWorktree(_ branch: NewBranch, in repository: RepositoryWorktrees) async throws -> CreatedWorktree {
        try await git(["worktree", "add", branch.destination.path, branch.name], in: branch.main)

        let reloaded = try await list(repository)
        let expected = branch.destination.resolvingSymlinksInPath().standardizedFileURL
        let worktree = reloaded.entries.first { $0.resolvedDirectory == expected }
            ?? GitWorktree(directory: branch.destination, isPrunable: false)
        let directory = try await catalog.validate(worktree, in: reloaded)
        return CreatedWorktree(directory: directory, selection: WorktreeSelection(worktree: worktree, repository: reloaded))
    }

    /// Reads the repository's worktrees again from its opened folder. Throws when it's no longer the same repository.
    func list(_ repository: RepositoryWorktrees) async throws -> RepositoryWorktrees {
        let reloaded = try await catalog.list(in: repository.openedFolder)
        guard reloaded.identity == repository.identity else { throw NewWorktreeError.mainUnavailable }
        return reloaded
    }

    /// Removes the worktree at branch.destination and the branch, unless they changed since startup created them
    /// or something else uses them. Never throws; runs to the end even when the task is canceled.
    func remove(_ branch: NewBranch) async -> WorktreeRemoval {
        // GitCommand.run refuses to start in a canceled task, and stopping halfway would leave a worktree
        // without its branch or the other way round.
        await Task { await removeNow(branch) }.value
    }

    private func removeNow(_ branch: NewBranch) async -> WorktreeRemoval {
        let path = branch.destination.path, name = branch.name, reference = "refs/heads/\(branch.name)"
        let both = "\(path) and branch \(name)"
        let records: [GitWorktreeCatalog.Record]
        let tip: String?
        do throws(RemovalFailure) {
            let list = try await check(["worktree", "list", "--porcelain", "-z"], in: branch.main)
            do {
                records = try GitWorktreeCatalog.parse(list.stdout)
            } catch {
                throw RemovalFailure(reason: error.localizedDescription)
            }
            tip = try await self.tip(of: reference, in: branch.main)
        } catch {
            return .failed("Couldn't remove \(both): \(error.reason)")
        }

        let destination = resolvedPath(branch.destination)
        let ours = records.first { !$0.isBare && resolvedPath($0.worktree.directory) == destination }
        if let ours {
            guard ours.branch == reference else {
                return .kept("Kept \(both) because the worktree no longer has \(name) checked out.")
            }
            guard !ours.isLocked else { return .kept("Kept \(both) because the worktree is locked.") }
            if !ours.worktree.isPrunable {
                do throws(RemovalFailure) {
                    let status = try await check(["status", "--porcelain", "-z", "--untracked-files=all"],
                                                 in: branch.destination)
                    guard status.stdout.isEmpty else { return .kept("Kept \(both) because the worktree has changes.") }
                } catch {
                    return .failed("Couldn't remove \(both): \(error.reason)")
                }
            }
            guard tip == branch.startCommit else {
                return .kept("Kept \(both) because the branch has changed since it was created.")
            }
            do throws(RemovalFailure) {
                // Without --force, Git checks again that the worktree is clean and unlocked.
                try await check(["worktree", "remove", branch.destination.path], in: branch.main)
            } catch {
                return .failed("Couldn't remove \(both): \(error.reason)")
            }
        }

        guard let tip else { return .removed }
        guard tip == branch.startCommit else {
            return .kept("Kept branch \(name) because it has changed since it was created.")
        }
        if let other = records.first(where: {
            $0.branch == reference && resolvedPath($0.worktree.directory) != destination
        }) {
            return .kept("Kept branch \(name) because it is checked out in \(other.worktree.directory.path).")
        }
        do throws(RemovalFailure) {
            // -d would compare with the main worktree's HEAD, since the branch has no upstream. The tip was checked
            // above, and -D still refuses a branch that a worktree has checked out.
            try await check(["branch", "-D", name], in: branch.main)
        } catch {
            return .failed(ours == nil ? "Couldn't delete branch \(name): \(error.reason)"
                                       : "Removed \(path), but couldn't delete branch \(name): \(error.reason)")
        }
        return .removed
    }

    /// The path with symbolic links resolved, also for a worktree whose folder was deleted.
    private func resolvedPath(_ url: URL) -> String {
        let folder = url.standardizedFileURL
        guard !FileManager.default.fileExists(atPath: folder.path) else { return folder.resolvingSymlinksInPath().path }
        return (resolvedPath(folder.deletingLastPathComponent()) as NSString).appendingPathComponent(folder.lastPathComponent)
    }

    /// The commit reference points to, or nil when it doesn't exist.
    private func tip(of reference: String, in folder: URL) async throws(RemovalFailure) -> String? {
        let arguments = ["rev-parse", "--verify", "--quiet", "\(reference)^{commit}"]
        let output: GitOutput
        do {
            output = try await GitCommand.run(arguments, in: folder)
        } catch {
            throw RemovalFailure(reason: error.localizedDescription)
        }
        if output.status == 1, output.errorLine == nil { return nil }
        guard output.status == 0 else { throw RemovalFailure(output, arguments) }
        return String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    private func check(_ arguments: [String], in folder: URL) async throws(RemovalFailure) -> GitOutput {
        let output: GitOutput
        do {
            output = try await GitCommand.run(arguments, in: folder)
        } catch {
            throw RemovalFailure(reason: error.localizedDescription)
        }
        guard output.status == 0 else { throw RemovalFailure(output, arguments) }
        return output
    }

    private struct RemovalFailure: Error {
        let reason: String

        init(reason: String) {
            self.reason = reason
        }

        init(_ output: GitOutput, _ arguments: [String]) {
            reason = output.errorLine ?? "git \(arguments[0]) exited with status \(output.status)."
        }
    }

    private func ignoreWorktrees(in main: URL) throws {
        let file = main.appendingPathComponent(".gitignore")
        do {
            guard FileManager.default.fileExists(atPath: file.path) else {
                try Data("/.worktrees/\n".utf8).write(to: file)
                return
            }
            let handle = try FileHandle(forUpdating: file)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            var addition = Data("/.worktrees/\n".utf8)
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([10]) { addition.insert(10, at: 0) }
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: addition)
        } catch {
            throw NewWorktreeError.ignoreFile(error.localizedDescription)
        }
    }

    @discardableResult
    private func git(_ arguments: [String], in folder: URL) async throws -> GitOutput {
        let output = try await GitCommand.run(arguments, in: folder)
        guard output.status == 0 else {
            throw NewWorktreeError.git(output.errorLine ?? "git \(arguments[0]) exited with status \(output.status).")
        }
        return output
    }
}
