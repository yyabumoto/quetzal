import XCTest
@testable import Quetzal

@MainActor
final class NewWorktreeFolderWarningTests: XCTestCase {
    private var suiteName = ""
    private var store: UserDefaults!
    private var root: URL!

    override func setUp() async throws {
        suiteName = "NewWorktreeFolderWarningTests-\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
        root = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        store.removePersistentDomain(forName: suiteName)
        try FileManager.default.removeItem(at: root)
    }

    /// Creates the folder at path in the temporary folder.
    @discardableResult
    private func folder(_ path: String) throws -> URL {
        let folder = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func repository(opened: URL, _ worktrees: [GitWorktree],
                            mainLocation: MainWorktreeLocation = .confirmed) -> RepositoryWorktrees {
        let common = opened.appendingPathComponent(".git", isDirectory: true)
        return RepositoryWorktrees(openedFolder: opened,
                                   identity: .repository(GitRepositoryIdentity(commonDirectory: common, device: 1, inode: 1)),
                                   entries: worktrees, mainLocation: mainLocation, newWorktree: .noOrigin)
    }

    private func repository(_ worktrees: URL..., mainLocation: MainWorktreeLocation = .confirmed) -> RepositoryWorktrees {
        repository(opened: worktrees[0], worktrees.map { GitWorktree(directory: $0, isPrunable: false) },
                   mainLocation: mainLocation)
    }

    /// A list that has loaded repositories, in order.
    private func loaded(_ repositories: RepositoryWorktrees...) async throws -> RepositoryList {
        let list = RepositoryList(store: store) { folder in
            guard let repository = repositories.first(where: { $0.openedFolder == folder }) else {
                throw CodexFailure("Unexpected folder \(folder.path)")
            }
            return repository
        }
        for repository in repositories {
            let id = await list.open(repository.openedFolder).value
            XCTAssertNotNil(id)
        }
        XCTAssertEqual(list.entries.count, repositories.count)
        return list
    }

    // MARK: - One repository

    func testFolderInsideLinkedWorktree() async throws {
        let main = try folder("quetzal"), linked = try folder("fix-login"), inside = try folder("fix-login/a/worktrees")
        let list = try await loaded(repository(main, linked))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: inside), .insideLinkedWorktree(worktree: "fix-login"))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: linked), .insideLinkedWorktree(worktree: "fix-login"))
    }

    func testMainWorktreeIsNamedAfterTheSidebarSection() async throws {
        let main = try folder("quetzal"), linked = try folder("fix-login")
        let direct = try await loaded(repository(main, linked))
        XCTAssertEqual(direct.newWorktreeFolderWarning(for: main), .mainWorktree(repository: "quetzal"))

        store.removePersistentDomain(forName: suiteName)
        let worktrees = [main, linked].map { GitWorktree(directory: $0, isPrunable: false) }
        let fromLinked = try await loaded(repository(opened: linked, worktrees))
        XCTAssertEqual(fromLinked.newWorktreeFolderWarning(for: main), .mainWorktree(repository: "fix-login"))
    }

    func testOtherFoldersNeedNoConfirmation() async throws {
        let main = try folder("projects/fix"), linked = try folder("projects/login")
        let list = try await loaded(repository(main, linked))
        for path in ["projects/fix/worktrees", "projects", "elsewhere", "projects/fix-login", "projects/login-2"] {
            XCTAssertNil(list.newWorktreeFolderWarning(for: try folder(path)), path)
        }
    }

    func testLinkedWorktreeInsideTheMainWorktree() async throws {
        let main = try folder("quetzal"), linked = try folder("quetzal/.worktrees/fix-login")
        let list = try await loaded(repository(main, linked))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: try folder("quetzal/.worktrees/fix-login/worktrees")),
                       .insideLinkedWorktree(worktree: "fix-login"))
        XCTAssertNil(list.newWorktreeFolderWarning(for: try folder("quetzal/.worktrees")))
    }

    func testInnermostLinkedWorktreeIsNamed() async throws {
        let main = try folder("quetzal"), outer = try folder("outer"), inner = try folder("outer/inner")
        let inside = try folder("outer/inner/worktrees")
        for worktrees in [repository(main, outer, inner), repository(main, inner, outer)] {
            store.removePersistentDomain(forName: suiteName)
            let list = try await loaded(worktrees)
            XCTAssertEqual(list.newWorktreeFolderWarning(for: inside), .insideLinkedWorktree(worktree: "inner"))
            XCTAssertEqual(list.newWorktreeFolderWarning(for: outer), .insideLinkedWorktree(worktree: "outer"))
        }
    }

    func testFolderChosenThroughASymbolicLink() async throws {
        let main = try folder("quetzal"), linked = try folder("fix-login"), inside = try folder("fix-login/worktrees")
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inside)
        let list = try await loaded(repository(main, linked))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: link), .insideLinkedWorktree(worktree: "fix-login"))
    }

    func testEveryWorktreeIsLinkedWithoutAMainWorktree() async throws {
        let first = try folder("first"), second = try folder("second")
        for location in [MainWorktreeLocation.bare, .unavailable] {
            store.removePersistentDomain(forName: suiteName)
            let list = try await loaded(repository(first, second, mainLocation: location))
            XCTAssertEqual(list.newWorktreeFolderWarning(for: first), .insideLinkedWorktree(worktree: "first"), "\(location)")
            XCTAssertEqual(list.newWorktreeFolderWarning(for: second), .insideLinkedWorktree(worktree: "second"), "\(location)")
        }
    }

    func testMissingWorktreeIsSkipped() async throws {
        let main = try folder("quetzal"), linked = try folder("fix-login")
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        let list = try await loaded(repository(opened: main, [
            GitWorktree(directory: main, isPrunable: false), GitWorktree(directory: missing, isPrunable: true),
            GitWorktree(directory: linked, isPrunable: false)
        ]))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: linked), .insideLinkedWorktree(worktree: "fix-login"))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: main), .mainWorktree(repository: "quetzal"))
        XCTAssertNil(list.newWorktreeFolderWarning(for: try folder("elsewhere")))
    }

    func testFolderOutsideGitNeedsNoConfirmation() async throws {
        let notes = try folder("notes"), inside = try folder("notes/worktrees")
        let list = try await loaded(RepositoryWorktrees(folderOutsideGit: notes))
        XCTAssertNil(list.newWorktreeFolderWarning(for: notes))
        XCTAssertNil(list.newWorktreeFolderWarning(for: inside))
    }

    // MARK: - Several repositories

    func testLinkedWorktreeComesBeforeAnotherRepositorysMainWorktree() async throws {
        let main = try folder("quetzal"), linked = try folder("fix-login"), nested = try folder("fix-login/dotfiles")
        let list = try await loaded(repository(nested), repository(main, linked))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: nested), .insideLinkedWorktree(worktree: "fix-login"))
    }

    func testEveryLoadedRepositoryIsChecked() async throws {
        let first = try folder("quetzal"), second = try folder("dotfiles"), linked = try folder("dotfiles-shell")
        let list = try await loaded(repository(first), repository(second, linked))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: second), .mainWorktree(repository: "dotfiles"))
        XCTAssertEqual(list.newWorktreeFolderWarning(for: linked), .insideLinkedWorktree(worktree: "dotfiles-shell"))
    }

    func testLoadingAndFailedRepositoriesAreSkipped() async throws {
        let loading = try folder("loading"), failed = try folder("failed")
        let list = RepositoryList(store: store) { folder in
            if folder == loading { try await Task.sleep(for: .seconds(3600)) }
            throw CodexFailure("The folder can't be read.")
        }
        list.open(loading)
        let id = await list.open(failed).value
        XCTAssertNil(id)
        XCTAssertEqual(list.entries.count, 2)
        for folder in [loading, failed] { XCTAssertNil(list.newWorktreeFolderWarning(for: folder)) }
        for entry in list.entries { list.remove(entry.id) }
    }

    // MARK: - Text

    func testText() {
        let linked = NewWorktreeFolderWarning.insideLinkedWorktree(worktree: "fix-login")
        XCTAssertEqual(linked.title, "Use a folder inside the worktree “fix-login”?")
        XCTAssertEqual(linked.message, "Removing “fix-login” can also delete the worktrees created in this folder, "
                       + "including uncommitted changes.")
        let main = NewWorktreeFolderWarning.mainWorktree(repository: "quetzal")
        XCTAssertEqual(main.title, "Use the main worktree of “quetzal”?")
        XCTAssertEqual(main.message, "New worktrees will be created next to the repository's files and appear as "
                       + "untracked folders in Git.")
    }
}
