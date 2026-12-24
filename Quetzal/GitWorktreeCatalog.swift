import Foundation

nonisolated struct GitRepositoryIdentity: Equatable, Sendable {
    let commonDirectory: URL
    let device: UInt64
    let inode: UInt64
}

/// What an opened folder belongs to.
nonisolated enum OpenedFolderIdentity: Equatable, Sendable {
    case repository(GitRepositoryIdentity)
    /// A folder outside Git: its path with symbolic links resolved, standardized, as in SessionRecord.worktree.
    case folder(String)
}

/// What the sidebar lists for an opened folder: the worktrees of its repository or, outside Git, the folder alone.
nonisolated struct RepositoryWorktrees: Sendable {
    let openedFolder: URL
    let identity: OpenedFolderIdentity
    let entries: [GitWorktree]
    let mainLocation: MainWorktreeLocation
    let newWorktree: NewWorktreeSupport

    /// false for a folder outside Git.
    var isRepository: Bool {
        if case .repository = identity { return true }
        return false
    }

    /// entries[0] when mainLocation is .confirmed or .gitCandidate.
    var mainWorktree: GitWorktree? {
        switch mainLocation {
        case .confirmed, .gitCandidate: entries.first
        case .bare, .unavailable, .notGit: nil
        }
    }
}

nonisolated extension RepositoryWorktrees {
    /// A folder outside Git. Its only entry is the folder.
    init(folderOutsideGit folder: URL) {
        let entry = GitWorktree(directory: folder, isPrunable: false)
        self.init(openedFolder: folder, identity: .folder(entry.resolvedDirectory.path), entries: [entry],
                  mainLocation: .notGit, newWorktree: .notGit)
    }
}

nonisolated enum NewWorktreeSupport: Equatable, Sendable {
    /// defaultBranch is what refs/remotes/origin/HEAD points to after "origin/", for example "main". nil when it isn't set.
    /// repositoryPath is the repository's folder in the default location, for example "github.com/yyabumoto/quetzal".
    case available(defaultBranch: String?, repositoryPath: String)
    case bare
    case mainUnknown
    case noOrigin
    case notGit

    /// Why New Worktree can't start a session, shown on the setup screen and as the help of Send. nil when available.
    var unavailableReason: String? {
        switch self {
        case .available:
            nil
        case .bare:
            "Quetzal can't create worktrees in a bare repository. Select an existing worktree."
        case .mainUnknown:
            "Git could not locate the main worktree, so Quetzal can't create a worktree. "
                + "Open the main worktree's folder directly, or select an existing worktree."
        case .noOrigin:
            "This repository has no origin remote, so Quetzal can't create a worktree. Select an existing worktree."
        case .notGit:
            "This folder isn't in a Git repository, so Quetzal can't create a worktree."
        }
    }
}

nonisolated enum MainWorktreeLocation: Equatable, Sendable {
    case bare, confirmed, gitCandidate, unavailable, notGit
}

nonisolated struct GitWorktree: Identifiable, Sendable {
    let directory: URL
    let resolvedDirectory: URL
    let isPrunable: Bool
    var id: URL { directory }

    init(directory: URL, isPrunable: Bool) {
        self.directory = directory
        resolvedDirectory = directory.resolvingSymlinksInPath().standardizedFileURL
        self.isPrunable = isPrunable
    }
}

nonisolated struct GitWorktreeCatalog: Sendable {
    func list(in folder: URL) async throws -> RepositoryWorktrees {
        try await runInBackground { try await listWorktrees(in: folder) }
    }

    func validate(_ worktree: GitWorktree, in repository: RepositoryWorktrees) async throws -> URL {
        try await runInBackground {
            let directory = worktree.resolvedDirectory
            guard repository.isRepository else {
                guard canonical(worktree.directory) == directory, isExistingFolder(directory) else {
                    throw CatalogError.folderUnavailable
                }
                return directory
            }
            guard !worktree.isPrunable, canonical(worktree.directory) == directory,
                  (try? await gitPath(["--show-toplevel"], in: directory)) == directory else {
                throw CatalogError.worktreeUnavailable
            }
            let current: RepositoryWorktrees
            do {
                current = try await listWorktrees(in: directory)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CatalogError.worktreeUnavailable
            }
            guard current.identity == repository.identity, canonical(worktree.directory) == directory,
                  current.entries.contains(where: { !$0.isPrunable && $0.resolvedDirectory == directory }) else {
                throw CatalogError.worktreeUnavailable
            }
            return directory
        }
    }

    /// Runs operation off the caller's actor. When canceled, waits for it to return and then throws CancellationError.
    func runInBackground<Value: Sendable>(
        _ operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        let worker = Task.detached(priority: .userInitiated) { try await operation() }
        return try await withTaskCancellationHandler {
            let value = try await worker.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            worker.cancel()
        }
    }

    private func listWorktrees(in folder: URL) async throws -> RepositoryWorktrees {
        guard isExistingFolder(folder) else { throw CatalogError.folderMissing(folder) }
        let identity: GitRepositoryIdentity
        do {
            identity = try await repositoryIdentity(in: folder)
        } catch CatalogError.gitFailed {
            guard try await isOutsideGit(folder) else { throw CatalogError.gitFailed }
            return RepositoryWorktrees(folderOutsideGit: folder)
        }
        let records = try Self.parse(try await git(["worktree", "list", "--porcelain", "-z"], in: folder))
        let first = records[0]
        var entries = records.dropFirst().map(\.worktree)
        var location = MainWorktreeLocation.bare

        if !first.isBare {
            let main: GitWorktree?
            (main, location) = await findMain(first.worktree, in: folder, identity: identity)
            if let main { entries.insert(main, at: 0) }
        }

        let support: NewWorktreeSupport
        if first.isBare {
            support = .bare
        } else if location == .unavailable {
            support = .mainUnknown
        } else if try await hasOrigin(in: folder) {
            support = .available(defaultBranch: try await defaultBranch(in: folder),
                                 repositoryPath: try await repositoryPath(in: folder, main: entries[0].resolvedDirectory))
        } else {
            support = .noOrigin
        }

        try Task.checkCancellation()
        guard (try? await repositoryIdentity(in: folder)) == identity else {
            throw CatalogError.repositoryChanged
        }
        return RepositoryWorktrees(openedFolder: folder, identity: .repository(identity), entries: entries,
                                   mainLocation: location, newWorktree: support)
    }

    private func isExistingFolder(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Whether folder is outside any Git repository. Git also says so about a damaged .git, so its files are looked
    /// for too.
    private func isOutsideGit(_ folder: URL) async throws -> Bool {
        let output: GitOutput
        do {
            // The message is compared, so it must not be translated.
            output = try await GitCommand.run(["rev-parse", "--git-dir"], in: folder, environment: ["LC_ALL": "C"])
        } catch is GitCommandError {
            throw CatalogError.gitUnavailable
        }
        return Self.reportsNoRepository(output) && !Self.hasRepositoryFiles(above: folder)
    }

    /// Whether Git found no repository. Other lines can come before its message, such as those of xcrun or malloc.
    static func reportsNoRepository(_ output: GitOutput) -> Bool {
        output.status == 128 && String(decoding: output.stderr, as: UTF8.self).split(whereSeparator: \.isNewline)
            .contains { $0.hasPrefix("fatal: not a git repository (or any ") }
    }

    /// Looks in folder and its parents on the same volume, as Git does. true when a folder can't be checked.
    private static func hasRepositoryFiles(above folder: URL) -> Bool {
        var directory = folder.resolvingSymlinksInPath().standardizedFileURL.path
        do {
            let device = try status(directory)?.st_dev
            while true {
                let path = directory as NSString
                func find(_ name: String) throws -> stat? { try status(path.appendingPathComponent(name)) }
                if try find(".git") != nil { return true }
                // A bare repository that lost one of HEAD, objects, and refs. A folder named Head isn't Git's HEAD.
                if let head = try find("HEAD"), head.st_mode & S_IFMT != S_IFDIR,
                   try find("objects") != nil || find("refs") != nil { return true }
                if try find("objects/pack") != nil, try find("refs/heads") != nil { return true }
                directory = path.deletingLastPathComponent
                guard directory != path as String, try status(directory)?.st_dev == device else { return false }
            }
        } catch {
            return true
        }
    }

    /// lstat of path, which also finds a broken symbolic link. nil when nothing is there.
    private static func status(_ path: String) throws -> stat? {
        var status = stat()
        if lstat(path, &status) == 0 { return status }
        if errno == ENOENT || errno == ENOTDIR { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    func hasOrigin(in folder: URL) async throws -> Bool {
        let output = try await git(["remote"], in: folder)
        return String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline).contains("origin")
    }

    /// The branch refs/remotes/origin/HEAD points to, without "origin/". nil when it isn't set or points elsewhere.
    func defaultBranch(in folder: URL) async throws -> String? {
        let output: GitOutput
        do {
            output = try await GitCommand.run(["symbolic-ref", "--quiet", "refs/remotes/origin/HEAD"], in: folder)
        } catch is GitCommandError {
            throw CatalogError.gitUnavailable
        }
        let prefix = "refs/remotes/origin/"
        guard output.status == 0,
              let reference = String(bytes: output.stdout, encoding: .utf8)?.trimmingCharacters(in: .newlines),
              reference.hasPrefix(prefix), reference.count > prefix.count else { return nil }
        return String(reference.dropFirst(prefix.count))
    }

    /// The repository's folder in the default location, from origin's URL with `url.<base>.insteadOf` applied.
    func repositoryPath(in folder: URL, main: URL) async throws -> String {
        let output: GitOutput
        do {
            output = try await GitCommand.run(["remote", "get-url", "origin"], in: folder)
        } catch is GitCommandError {
            throw CatalogError.gitUnavailable
        }
        let origin = output.status == 0 ? String(bytes: output.stdout.dropLast(), encoding: .utf8) : nil
        return NewWorktreeLocation.repositoryPath(origin: origin, main: main)
    }

    private func findMain(
        _ candidate: GitWorktree, in folder: URL, identity: GitRepositoryIdentity
    ) async -> (GitWorktree?, MainWorktreeLocation) {
        if (try? await gitPath(["--git-dir"], in: folder)) == identity.commonDirectory,
           let root = try? await gitPath(["--show-toplevel"], in: folder) {
            return (GitWorktree(directory: root, isPrunable: false), .confirmed)
        }
        if let configured = try? await configuredMain(in: folder, identity: identity),
           await isMain(configured, identity: identity) {
            return (GitWorktree(directory: configured, isPrunable: false), .confirmed)
        }
        if !candidate.isPrunable, await isMain(candidate.resolvedDirectory, identity: identity) {
            return (candidate, .gitCandidate)
        }
        return (nil, .unavailable)
    }

    private func configuredMain(in folder: URL, identity: GitRepositoryIdentity) async throws -> URL? {
        let data = try await git([
            "--git-dir=\(identity.commonDirectory.path)", "config", "--includes", "--null", "--show-scope",
            "--get", "core.worktree"
        ], in: folder)
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count == 3, fields[2].isEmpty,
              let scope = String(bytes: fields[0], encoding: .utf8),
              scope == "local" || scope == "worktree",
              let path = String(bytes: fields[1], encoding: .utf8), !path.isEmpty else { return nil }
        return canonical(URL(fileURLWithPath: path, isDirectory: true, relativeTo: identity.commonDirectory))
    }

    private func isMain(_ directory: URL, identity: GitRepositoryIdentity) async -> Bool {
        guard (try? await gitPath(["--show-toplevel"], in: directory)) == directory,
              (try? await gitPath(["--git-dir"], in: directory)) == identity.commonDirectory else { return false }
        return (try? await repositoryIdentity(in: directory)) == identity
    }

    private func repositoryIdentity(in folder: URL) async throws -> GitRepositoryIdentity {
        let directory = try await gitPath(["--git-common-dir"], in: folder)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else {
            throw CatalogError.repositoryChanged
        }
        return GitRepositoryIdentity(commonDirectory: directory, device: device.uint64Value, inode: inode.uint64Value)
    }

    private func gitPath(_ arguments: [String], in folder: URL) async throws -> URL {
        let data = try await git(["rev-parse", "--path-format=absolute"] + arguments, in: folder)
        guard data.last == 10, let path = String(bytes: data.dropLast(), encoding: .utf8), path.hasPrefix("/") else {
            throw CatalogError.unexpectedOutput
        }
        return canonical(URL(fileURLWithPath: path, isDirectory: true))
    }

    private func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func git(_ arguments: [String], in folder: URL) async throws -> Data {
        let output: GitOutput
        do {
            output = try await GitCommand.run(arguments, in: folder)
        } catch is GitCommandError {
            throw CatalogError.gitUnavailable
        }
        guard output.status == 0 else { throw CatalogError.gitFailed }
        return output.stdout
    }

    struct Record {
        let worktree: GitWorktree
        let isBare: Bool
        /// The `HEAD` line's object ID. nil for a bare entry.
        let head: String?
        /// The `branch` line, for example "refs/heads/main". nil when detached or bare.
        let branch: String?
        let isLocked: Bool
    }

    static func parse(_ output: Data) throws -> [Record] {
        let fields = output.split(separator: 0, omittingEmptySubsequences: false)
        guard fields.count >= 3, fields[fields.count - 2].isEmpty, fields[fields.count - 1].isEmpty else {
            throw CatalogError.unexpectedOutput
        }
        var records: [Record] = []
        var directory: URL?
        var isBare = false
        var isPrunable = false
        var head: String?
        var branch: String?
        var isLocked = false
        for field in fields.dropLast() {
            if field.isEmpty {
                guard let root = directory else { throw CatalogError.unexpectedOutput }
                records.append(Record(worktree: GitWorktree(directory: root, isPrunable: isPrunable), isBare: isBare,
                                      head: head, branch: branch, isLocked: isLocked))
                directory = nil
                isBare = false
                isPrunable = false
                head = nil
                branch = nil
                isLocked = false
            } else if directory == nil {
                let prefix = "worktree ".utf8
                guard field.starts(with: prefix),
                      let path = String(bytes: field.dropFirst(prefix.count), encoding: .utf8),
                      path.hasPrefix("/") else { throw CatalogError.unexpectedOutput }
                directory = URL(fileURLWithPath: path, isDirectory: true)
            } else {
                let name = field.prefix(while: { $0 != 32 })
                if name.elementsEqual("worktree".utf8) { throw CatalogError.unexpectedOutput }
                if name.elementsEqual("bare".utf8) { isBare = true }
                if name.elementsEqual("prunable".utf8) { isPrunable = true }
                if name.elementsEqual("locked".utf8) { isLocked = true }
                if name.elementsEqual("HEAD".utf8) { head = value(of: field, after: name) }
                if name.elementsEqual("branch".utf8) { branch = value(of: field, after: name) }
            }
        }
        return records
    }

    /// The text after "<name> ", or nil when there is none or it isn't UTF-8.
    private static func value(of field: Data.SubSequence, after name: Data.SubSequence) -> String? {
        guard field.count > name.count + 1 else { return nil }
        return String(bytes: field.dropFirst(name.count + 1), encoding: .utf8)
    }

    private enum CatalogError: LocalizedError {
        case gitUnavailable, gitFailed, unexpectedOutput, repositoryChanged, worktreeUnavailable, folderUnavailable
        case folderMissing(URL)

        var errorDescription: String? {
            switch self {
            case .gitUnavailable:
                "Could not run Git. Check that Command Line Tools are installed."
            case .gitFailed:
                "Git couldn't read the repository for this folder. Check the repository, then open the folder again."
            case .unexpectedOutput:
                "Git returned an unexpected worktree list."
            case .repositoryChanged:
                "The repository changed while it was open. Open it again to refresh the list."
            case .worktreeUnavailable:
                "This worktree is no longer available. Open the repository and select a worktree again."
            case .folderUnavailable:
                "This folder is no longer available. Open it again to start a session."
            case .folderMissing(let folder):
                "Couldn't open \(folder.path): the folder no longer exists."
            }
        }
    }
}
