import Foundation

/// Why Settings asks before using a folder for new worktrees.
nonisolated enum NewWorktreeFolderWarning: Equatable, Sendable {
    /// worktree is the folder name of the linked worktree that contains the folder.
    case insideLinkedWorktree(worktree: String)
    /// repository is the title of the repository's sidebar section.
    case mainWorktree(repository: String)

    var title: String {
        switch self {
        case .insideLinkedWorktree(let worktree): "Use a folder inside the worktree “\(worktree)”?"
        case .mainWorktree(let repository): "Use the main worktree of “\(repository)”?"
        }
    }

    var message: String {
        switch self {
        case .insideLinkedWorktree(let worktree):
            "Removing “\(worktree)” can also delete the worktrees created in this folder, including uncommitted changes."
        case .mainWorktree:
            "New worktrees will be created next to the repository's files and appear as untracked folders in Git."
        }
    }
}

/// A folder chosen in Settings that isn't used until the user confirms it.
nonisolated struct NewWorktreeFolderChoice: Equatable, Sendable {
    let folder: URL
    let warning: NewWorktreeFolderWarning
}

extension RepositoryList {
    /// Checks folder against the worktrees of every loaded repository. nil when it needs no confirmation.
    /// A linked worktree comes before a main worktree, and the innermost linked worktree before the others.
    func newWorktreeFolderWarning(for folder: URL) -> NewWorktreeFolderWarning? {
        let folder = folder.resolvingSymlinksInPath().standardizedFileURL
        var innermost: GitWorktree?
        var mainRepository: String?
        for entry in entries {
            guard case .loaded(let repository) = entry.contents, repository.isRepository else { continue }
            let main = repository.mainWorktree
            if let main, mainRepository == nil, Self.relationship(of: main, to: folder) == .same {
                mainRepository = entry.title
            }
            for worktree in repository.entries.dropFirst(main == nil ? 0 : 1) {
                guard let relationship = Self.relationship(of: worktree, to: folder), relationship != .other else { continue }
                if let current = innermost, worktree.depth <= current.depth { continue }
                innermost = worktree
            }
        }
        if let innermost { return .insideLinkedWorktree(worktree: innermost.directory.lastPathComponent) }
        return mainRepository.map { .mainWorktree(repository: $0) }
    }

    /// nil when it can't be determined, such as when the worktree's folder is missing.
    private static func relationship(of worktree: GitWorktree, to folder: URL) -> FileManager.URLRelationship? {
        var relationship = FileManager.URLRelationship.other
        do {
            try FileManager.default.getRelationship(&relationship, ofDirectoryAt: worktree.resolvedDirectory, toItemAt: folder)
        } catch {
            return nil
        }
        return relationship
    }
}

private extension GitWorktree {
    nonisolated var depth: Int { resolvedDirectory.pathComponents.count }
}
