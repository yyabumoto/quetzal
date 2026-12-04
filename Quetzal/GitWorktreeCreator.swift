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

nonisolated enum NewWorktreeError: LocalizedError, Equatable {
    case unsupported(NewWorktreeSupport)
    case mainUnavailable
    case noDefaultBranch
    case noStartPoint(branch: String, fetchError: String?)
    case namesTaken(branch: String)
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

    /// Checks the start point, ignores `.worktrees/` in `.gitignore` when needed, runs `git worktree add`,
    /// and validates the new worktree in the list read again.
    func create(_ names: WorkNames, from base: NewWorktreeBase, in repository: RepositoryWorktrees,
                fetchError: String?) async throws -> CreatedWorktree {
        let startPoint = try await GitCommand.run(
            ["rev-parse", "--verify", "--quiet", "refs/remotes/\(base.startPoint)^{commit}"], in: base.main)
        guard startPoint.status == 0 else {
            throw NewWorktreeError.noStartPoint(branch: base.defaultBranch, fetchError: fetchError)
        }

        let ignored = try await GitCommand.run(["check-ignore", "-q", "--no-index", ".worktrees/"], in: base.main)
        switch ignored.status {
        case 0: break
        case 1: try ignoreWorktrees(in: base.main)
        default: throw NewWorktreeError.git(ignored.errorLine ?? "git check-ignore exited with status \(ignored.status).")
        }

        let destination = base.folder.appendingPathComponent(names.worktree, isDirectory: true)
        try await git(["worktree", "add", "--no-track", "-b", names.branch, destination.path, base.startPoint],
                      in: base.main)

        let reloaded = try await catalog.list(in: repository.openedFolder)
        guard reloaded.identity == repository.identity else { throw NewWorktreeError.mainUnavailable }
        let expected = destination.resolvingSymlinksInPath().standardizedFileURL
        let worktree = reloaded.entries.first { $0.resolvedDirectory == expected }
            ?? GitWorktree(directory: destination, isPrunable: false)
        let directory = try await catalog.validate(worktree, in: reloaded)
        return CreatedWorktree(directory: directory, selection: WorktreeSelection(worktree: worktree, repository: reloaded))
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
