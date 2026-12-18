import Foundation
import XCTest
@testable import Quetzal

final class GitWorktreeCreatorTests: XCTestCase {
    private let catalog = GitWorktreeCatalog()
    private var root: URL!
    private var remote: URL!
    private var clone: URL!
    /// The default location with a root in the test's folder. Doesn't exist until a test creates a worktree.
    private var location: NewWorktreeLocation { .perRepository(root: root.appendingPathComponent("worktrees", isDirectory: true)) }
    /// The folder location gives for clone, whose origin is a local path.
    private var folder: URL { root.appendingPathComponent("worktrees/local/clone", isDirectory: true) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        root = canonical(root)
        remote = root.appendingPathComponent("remote", isDirectory: true)
        clone = root.appendingPathComponent("clone", isDirectory: true)
        try git(["init", "--quiet", "--initial-branch=main", remote.path], in: root)
        try commit(in: remote)
        try git(["clone", "--quiet", remote.path, clone.path], in: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func names(_ description: String, type: String = "feat") -> WorkNames {
        WorkNames(session: "Session", type: BranchType(rawValue: type)!, prefix: type, description: description,
                  origin: .generated)
    }

    /// Creates the branch and then its worktree, as startup does.
    private func create(_ names: WorkNames, with creator: GitWorktreeCreator, from base: NewWorktreeBase,
                        in repository: RepositoryWorktrees, fetchError: String? = nil) async throws -> CreatedWorktree {
        let branch = try await creator.createBranch(names, from: base, fetchError: fetchError)
        return try await creator.addWorktree(branch, in: repository)
    }

    func testCreatesBranchAndWorktreeFromFetchedDefaultBranch() async throws {
        try commit(in: remote)
        let latest = try output(["rev-parse", "HEAD"], in: remote)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        XCTAssertEqual(base, NewWorktreeBase(main: clone, defaultBranch: "main", location: location,
                                             repositoryPath: "local/clone"))

        let fetchError = try await creator.fetch(base)
        XCTAssertNil(fetchError)
        let branch = try await creator.createBranch(names("copy-button"), from: base, fetchError: fetchError)

        let folder = folder.appendingPathComponent("copy-button", isDirectory: true)
        XCTAssertEqual(branch, NewBranch(main: clone, name: "feat/copy-button", startCommit: latest, destination: folder))
        XCTAssertEqual(try output(["rev-parse", "refs/heads/feat/copy-button"], in: clone), latest)
        XCTAssertThrowsError(try output(["config", "branch.feat/copy-button.remote"], in: clone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))

        let created = try await creator.addWorktree(branch, in: repository)
        XCTAssertEqual(created.directory, folder)
        XCTAssertEqual(created.selection.worktree.resolvedDirectory, folder)
        XCTAssertEqual(created.selection.repository.identity, repository.identity)
        XCTAssertTrue(created.selection.repository.entries.contains { $0.resolvedDirectory == folder })
        XCTAssertEqual(try output(["rev-parse", "--abbrev-ref", "HEAD"], in: folder), "feat/copy-button")
        XCTAssertEqual(try output(["rev-parse", "HEAD"], in: folder), latest)
        XCTAssertThrowsError(try output(["config", "branch.feat/copy-button.remote"], in: clone))
        XCTAssertEqual(try output(["rev-list", "--count", "HEAD"], in: clone), "1")
    }

    func testLinkedWorktreeCreatesInTheRepositorysFolder() async throws {
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try git(["worktree", "add", "--quiet", "--detach", linked.path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: linked)
        let base = try await creator.base(for: repository, location: location)
        XCTAssertEqual(base.main, clone)

        let created = try await create(names("from-linked"), with: creator, from: base, in: repository)
        XCTAssertEqual(created.directory, folder.appendingPathComponent("from-linked", isDirectory: true))
        XCTAssertEqual(created.selection.repository.openedFolder, linked)
    }

    func testCreatingLeavesTheRepositorysFilesUnchanged() async throws {
        let creator = GitWorktreeCreator()
        let ignore = clone.appendingPathComponent(".gitignore")
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        _ = try await create(names("first"), with: creator, from: base, in: repository)
        XCTAssertFalse(exists(ignore))
        XCTAssertEqual(try output(["status", "--porcelain"], in: clone), "")

        try Data("build".utf8).write(to: ignore)
        try git(["add", ".gitignore"], in: clone)
        try commit(in: clone)
        _ = try await create(names("second"), with: creator, from: base, in: repository)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "build")
        XCTAssertEqual(try output(["status", "--porcelain"], in: clone), "")
    }

    // MARK: - Location

    func testOriginURLDecidesTheRepositorysFolder() async throws {
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let worktrees = root.appendingPathComponent("worktrees", isDirectory: true)
        for (url, path) in [("https://example.invalid/owner/repo.git", "example.invalid/owner/repo"),
                            ("git@example.invalid:owner/repo.git", "example.invalid/owner/repo"),
                            ("git@example.invalid:owner/renamed.git", "example.invalid/owner/renamed")] {
            try git(["remote", "set-url", "origin", url], in: clone)
            let base = try await creator.base(for: repository, location: location)
            XCTAssertEqual(base.folder, worktrees.appendingPathComponent(path, isDirectory: true), url)
        }
    }

    func testCreatesInAnExistingFolderThatDiffersOnlyInCase() async throws {
        try git(["remote", "set-url", "origin", "https://example.invalid/Owner/Repo.git"], in: clone)
        let existing = root.appendingPathComponent("worktrees/example.invalid/owner/repo", isDirectory: true)
        try FileManager.default.createDirectory(at: existing, withIntermediateDirectories: true)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let created = try await create(names("cased"), with: creator, from: base, in: repository)
        XCTAssertEqual(created.directory, canonical(base.folder.appendingPathComponent("cased", isDirectory: true)))
        XCTAssertTrue(exists(created.directory))
    }

    /// Creates a folder to choose for new worktrees.
    private func chosenFolder() throws -> URL {
        let chosen = root.appendingPathComponent("chosen", isDirectory: true)
        try FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: false)
        return chosen
    }

    /// Clones remote again as another repository and creates its worktree <chosen>/<description>.
    private func createFromAnotherClone(_ description: String, in chosen: URL) async throws -> CreatedWorktree {
        let other = root.appendingPathComponent("other-clone", isDirectory: true)
        try git(["clone", "--quiet", remote.path, other.path], in: root)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: other)
        let base = try await creator.base(for: repository, location: .chosen(chosen))
        return try await create(names(description), with: creator, from: base, in: repository)
    }

    func testChosenFolderHoldsWorktreesOfEveryRepository() async throws {
        let chosen = try chosenFolder()
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: chosen)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        for (location, name) in [(NewWorktreeLocation.chosen(chosen), "direct"), (.chosen(link), "linked")] {
            let base = try await creator.base(for: repository, location: location)
            let created = try await create(names(name), with: creator, from: base, in: repository)
            XCTAssertEqual(created.directory, chosen.appendingPathComponent(name, isDirectory: true))
        }
        let other = try await createFromAnotherClone("other", in: chosen)
        XCTAssertEqual(other.directory, chosen.appendingPathComponent("other", isDirectory: true))
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: chosen.path)), ["direct", "linked", "other"])
    }

    func testNamesOfOtherRepositoriesWorktreesInTheChosenFolderAreTaken() async throws {
        let chosen = try chosenFolder()
        _ = try await createFromAnotherClone("x", in: chosen)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: .chosen(chosen))
        let taken = try await creator.takenNames(base, in: repository)
        XCTAssertEqual(taken.worktrees, ["clone", "x"])
        XCTAssertEqual(names("x").uniqued(avoiding: taken)?.worktree, "x-2")
    }

    func testMissingChosenFolderFailsBeforeNaming() async throws {
        let missing = root.appendingPathComponent("missing", isDirectory: true), file = root.appendingPathComponent("file")
        try Data().write(to: file)
        let repository = try await catalog.list(in: clone)
        for folder in [missing, file] {
            do {
                _ = try await GitWorktreeCreator().base(for: repository, location: .chosen(folder))
                XCTFail("A chosen folder that isn't there must fail.")
            } catch let error as NewWorktreeError {
                XCTAssertEqual(error, .folderMissing(folder))
            }
        }
        XCTAssertFalse(exists(missing))
    }

    func testChosenFolderRemovedLaterCreatesNothing() async throws {
        let chosen = try chosenFolder()
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: .chosen(chosen))
        try FileManager.default.removeItem(at: chosen)
        do {
            _ = try await creator.createBranch(names("late"), from: base, fetchError: nil)
            XCTFail("A chosen folder that is gone must fail.")
        } catch let error as NewWorktreeError {
            XCTAssertEqual(error, .folderMissing(chosen))
        }
        XCTAssertThrowsError(try output(["rev-parse", "--verify", "refs/heads/feat/late"], in: clone))
        XCTAssertFalse(exists(chosen))
        let reloaded = try await catalog.list(in: clone)
        XCTAssertEqual(reloaded.entries.count, 1)
    }

    func testWorktreesInsideTheRepositoryStayListed() async throws {
        let old = clone.appendingPathComponent(".worktrees/old", isDirectory: true)
        try git(["worktree", "add", "--quiet", "-b", "feat/old", old.path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let created = try await create(names("new"), with: creator, from: base, in: repository)
        XCTAssertTrue(exists(old))
        XCTAssertEqual(Set(created.selection.repository.entries.map(\.resolvedDirectory)), [clone, old, created.directory])
    }

    func testFailedFetchContinuesFromLocalStartPoint() async throws {
        try git(["remote", "set-url", "origin", root.appendingPathComponent("missing").path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let fetchError = try await creator.fetch(base)
        XCTAssertEqual(fetchError?.hasPrefix("fatal: "), true, fetchError ?? "nil")

        let created = try await create(names("offline"), with: creator, from: base, in: repository, fetchError: fetchError)
        XCTAssertEqual(try output(["rev-parse", "HEAD"], in: created.directory),
                       try output(["rev-parse", "origin/main"], in: clone))

        try git(["update-ref", "-d", "refs/remotes/origin/main"], in: clone)
        do {
            _ = try await creator.createBranch(names("no-start"), from: base, fetchError: fetchError)
            XCTFail("A missing start point must fail.")
        } catch let error as NewWorktreeError {
            XCTAssertEqual(error, .noStartPoint(branch: "main", fetchError: fetchError))
            XCTAssertEqual(error.localizedDescription,
                           "Couldn't create the worktree: origin/main doesn't exist, and fetching it failed: \(fetchError!)")
        }
    }

    func testFetchTimesOut() async throws {
        let script = root.appendingPathComponent("slow-upload-pack")
        try Data("#!/bin/sh\nsleep 10\nexec git-upload-pack \"$@\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try git(["config", "remote.origin.uploadpack", script.path], in: clone)
        let creator = GitWorktreeCreator(fetchTimeout: .milliseconds(500))
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)

        let started = ContinuousClock.now
        let fetchError = try await creator.fetch(base)
        XCTAssertEqual(fetchError?.hasPrefix("Fetching timed out after"), true, fetchError ?? "nil")
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(5))
    }

    func testCanceledFetchThrows() async throws {
        let script = root.appendingPathComponent("slow-upload-pack")
        try Data("#!/bin/sh\nsleep 10\nexec git-upload-pack \"$@\"\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try git(["config", "remote.origin.uploadpack", script.path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)

        let task = Task { try await creator.fetch(base) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A canceled fetch must throw.")
        } catch is CancellationError {}
    }

    func testBaseRequiresOriginAndDefaultBranch() async throws {
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        try git(["remote", "set-head", "origin", "-d"], in: clone)
        do {
            _ = try await creator.base(for: repository, location: location)
            XCTFail("An unset origin/HEAD must fail.")
        } catch let error as NewWorktreeError {
            XCTAssertEqual(error, .noDefaultBranch)
            XCTAssertEqual(error.localizedDescription, "Couldn't create the worktree: origin's default branch is unknown. "
                           + "Run `git remote set-head origin --auto` in the repository, then send again.")
        }

        try git(["remote", "remove", "origin"], in: clone)
        do {
            _ = try await creator.base(for: repository, location: location)
            XCTFail("A removed origin must fail.")
        } catch let error as NewWorktreeError {
            XCTAssertEqual(error, .unsupported(.noOrigin))
        }
    }

    func testTakenNames() async throws {
        try git(["branch", "fix/local"], in: clone)
        try git(["update-ref", "refs/remotes/origin/feat/remote-only", "HEAD"], in: clone)
        try git(["remote", "add", "up/stream", remote.path], in: clone)
        try git(["update-ref", "refs/remotes/up/stream/chore/nested", "HEAD"], in: clone)
        let linked = root.appendingPathComponent("linked-folder", isDirectory: true)
        try git(["worktree", "add", "--quiet", "--detach", linked.path], in: clone)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("stray-file"))

        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let taken = try await creator.takenNames(base, in: repository)
        XCTAssertEqual(taken.branches, ["main", "fix/local", "feat/remote-only", "chore/nested"])
        XCTAssertEqual(taken.worktrees, ["clone", "linked-folder", "stray-file"])
    }

    func testExistingBranchFailsAndStaysWhereItWas() async throws {
        try git(["branch", "feat/taken"], in: clone)
        let taken = try output(["rev-parse", "feat/taken"], in: clone)
        try commit(in: remote)
        try git(["fetch", "--quiet", "origin"], in: clone)
        XCTAssertNotEqual(try output(["rev-parse", "origin/main"], in: clone), taken)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        do {
            _ = try await creator.createBranch(names("taken"), from: base, fetchError: nil)
            XCTFail("An existing branch must fail.")
        } catch let error as NewWorktreeError {
            guard case .git(let line) = error else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertTrue(line.hasPrefix("fatal: a branch named 'feat/taken' already exists"), line)
        }
        XCTAssertEqual(try output(["rev-parse", "feat/taken"], in: clone), taken)
    }

    func testBranchCreatedWhileCanceledIsReturned() async throws {
        let hooks = root.appendingPathComponent("hooks", isDirectory: true)
        let running = root.appendingPathComponent("running")
        let release = root.appendingPathComponent("release")
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: false)
        // Holds `git branch` after the branch is committed, so the test can cancel while Git still runs.
        let hook = hooks.appendingPathComponent("reference-transaction")
        try Data("""
            #!/bin/sh
            [ "$1" = committed ] || exit 0
            grep -q ' refs/heads/feat/held$' || exit 0
            touch '\(running.path)'
            i=0
            while [ ! -e '\(release.path)' ] && [ $i -lt 1000 ]; do sleep 0.01; i=$((i + 1)); done
            exit 0

            """.utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try git(["config", "core.hooksPath", hooks.path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)

        let task = Task { try await creator.createBranch(names("held"), from: base, fetchError: nil) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: running.path) {
            guard ContinuousClock.now < deadline else { return XCTFail("git branch didn't reach the hook.") }
            try await Task.sleep(for: .milliseconds(10))
        }
        task.cancel()
        try Data().write(to: release)
        let branch = try await task.value
        XCTAssertEqual(branch.name, "feat/held")
        XCTAssertEqual(try output(["rev-parse", "refs/heads/feat/held"], in: clone), branch.startCommit)
    }

    func testCanceledTaskCreatesNoBranch() async throws {
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        for location in [location, .chosen(try chosenFolder())] {
            let base = try await creator.base(for: repository, location: location)
            let task = Task {
                while !Task.isCancelled { await Task.yield() }
                return try await creator.createBranch(names("canceled"), from: base, fetchError: nil)
            }
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("A canceled task must not create a branch.")
            } catch is CancellationError {}
            XCTAssertThrowsError(try output(["rev-parse", "--verify", "refs/heads/feat/canceled"], in: clone))
        }
    }

    // MARK: - Removing

    /// Creates feat/<description> from origin/main, and its worktree unless withWorktree is false.
    private func created(_ description: String, withWorktree: Bool = true) async throws -> NewBranch {
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let branch = try await creator.createBranch(names(description), from: base, fetchError: nil)
        if withWorktree { _ = try await creator.addWorktree(branch, in: repository) }
        return branch
    }

    private func hasBranch(_ branch: NewBranch) -> Bool {
        (try? output(["rev-parse", "--verify", "--quiet", "refs/heads/\(branch.name)"], in: clone)) != nil
    }

    private func isListed(_ branch: NewBranch) throws -> Bool {
        let suffix = "/worktrees/local/clone/\(branch.destination.lastPathComponent)"
        return try output(["worktree", "list", "--porcelain"], in: clone).split(separator: "\n")
            .contains { $0.hasPrefix("worktree ") && $0.hasSuffix(suffix) }
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    /// Asserts that both the worktree and the branch are still there and that remove kept them for reason.
    private func assertKept(_ branch: NewBranch, because reason: String, file: StaticString = #filePath,
                            line: UInt = #line) async throws {
        let removal = await GitWorktreeCreator().remove(branch)
        XCTAssertEqual(removal, .kept("Kept \(branch.destination.path) and branch \(branch.name) because \(reason)"),
                       file: file, line: line)
        XCTAssertTrue(exists(branch.destination), file: file, line: line)
        XCTAssertTrue(try isListed(branch), file: file, line: line)
        XCTAssertTrue(hasBranch(branch), file: file, line: line)
    }

    func testRemovesCleanWorktreeAndBranch() async throws {
        let branch = try await created("clean")
        XCTAssertTrue(exists(branch.destination))
        let removal = await GitWorktreeCreator().remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertNil(removal.message)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertFalse(try isListed(branch))
        XCTAssertFalse(hasBranch(branch))
        XCTAssertFalse(exists(clone.appendingPathComponent(".git/logs/refs/heads/feat/clean")))
    }

    func testKeepsWorktreeWithUntrackedFile() async throws {
        let branch = try await created("untracked")
        let notes = branch.destination.appendingPathComponent("notes", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: false)
        try Data("note\n".utf8).write(to: notes.appendingPathComponent("new.txt"))
        try await assertKept(branch, because: "the worktree has changes.")
    }

    func testKeepsWorktreeWithModifiedOrStagedFile() async throws {
        try Data("a\n".utf8).write(to: remote.appendingPathComponent("tracked.txt"))
        try git(["add", "tracked.txt"], in: remote)
        try commit(in: remote)
        try git(["fetch", "--quiet", "origin"], in: clone)

        let modified = try await created("modified")
        try Data("b\n".utf8).write(to: modified.destination.appendingPathComponent("tracked.txt"))
        try await assertKept(modified, because: "the worktree has changes.")

        let staged = try await created("staged")
        try Data("new\n".utf8).write(to: staged.destination.appendingPathComponent("staged.txt"))
        try git(["add", "staged.txt"], in: staged.destination)
        try await assertKept(staged, because: "the worktree has changes.")
    }

    func testRemovesWorktreeWithOnlyIgnoredFiles() async throws {
        try Data("ignored.txt\n".utf8).write(to: clone.appendingPathComponent(".git/info/exclude"))
        let branch = try await created("ignored")
        try Data("cache\n".utf8).write(to: branch.destination.appendingPathComponent("ignored.txt"))
        let removal = await GitWorktreeCreator().remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertFalse(hasBranch(branch))
    }

    func testKeepsWorktreeWhoseBranchHasNewCommits() async throws {
        let branch = try await created("committed")
        try commit(in: branch.destination)
        try await assertKept(branch, because: "the branch has changed since it was created.")
    }

    func testKeepsWorktreeThatNoLongerHasTheBranchCheckedOut() async throws {
        let switched = try await created("switched")
        try git(["switch", "--quiet", "-c", "side"], in: switched.destination)
        try await assertKept(switched, because: "the worktree no longer has feat/switched checked out.")

        let detached = try await created("detached")
        try git(["switch", "--quiet", "--detach"], in: detached.destination)
        try await assertKept(detached, because: "the worktree no longer has feat/detached checked out.")
    }

    func testKeepsLockedWorktree() async throws {
        let branch = try await created("locked")
        try git(["worktree", "lock", branch.destination.path], in: clone)
        try await assertKept(branch, because: "the worktree is locked.")
    }

    func testRemovesWhatAFailedWorktreeAddLeft() async throws {
        let hooks = root.appendingPathComponent("hooks", isDirectory: true)
        try FileManager.default.createDirectory(at: hooks, withIntermediateDirectories: false)
        let hook = hooks.appendingPathComponent("post-checkout")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try git(["config", "core.hooksPath", hooks.path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let branch = try await creator.createBranch(names("hooked"), from: base, fetchError: nil)
        do {
            _ = try await creator.addWorktree(branch, in: repository)
            XCTFail("A failing post-checkout hook must fail.")
        } catch is NewWorktreeError {}
        XCTAssertTrue(exists(branch.destination))

        let removal = await creator.remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertFalse(try isListed(branch))
        XCTAssertFalse(hasBranch(branch))
    }

    func testKeepsAFolderThatWasAlreadyAtTheDestination() async throws {
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: location)
        let branch = try await creator.createBranch(names("occupied"), from: base, fetchError: nil)
        try FileManager.default.createDirectory(at: branch.destination, withIntermediateDirectories: true)
        let kept = branch.destination.appendingPathComponent("keep.txt")
        try Data("mine\n".utf8).write(to: kept)
        do {
            _ = try await creator.addWorktree(branch, in: repository)
            XCTFail("An existing destination must fail.")
        } catch is NewWorktreeError {}

        let removal = await creator.remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(hasBranch(branch))
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "mine\n")
    }

    func testKeepsTheChosenFolderAndOtherRepositoriesWorktrees() async throws {
        let chosen = try chosenFolder()
        let other = try await createFromAnotherClone("shared", in: chosen)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository, location: .chosen(chosen))

        let branch = try await creator.createBranch(names("mine"), from: base, fetchError: nil)
        _ = try await creator.addWorktree(branch, in: repository)
        let removal = await creator.remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertFalse(hasBranch(branch))
        XCTAssertTrue(exists(other.directory.appendingPathComponent(".git")))

        let colliding = try await creator.createBranch(names("shared"), from: base, fetchError: nil)
        XCTAssertEqual(colliding.destination, other.directory)
        do {
            _ = try await creator.addWorktree(colliding, in: repository)
            XCTFail("Another repository's worktree at the destination must fail.")
        } catch is NewWorktreeError {}
        let collidingRemoval = await creator.remove(colliding)
        XCTAssertEqual(collidingRemoval, .removed)
        XCTAssertFalse(hasBranch(colliding))
        XCTAssertEqual(try output(["rev-parse", "--abbrev-ref", "HEAD"], in: other.directory), "feat/shared")
    }

    func testKeepsBranchCheckedOutInAnotherWorktree() async throws {
        let branch = try await created("elsewhere", withWorktree: false)
        let other = root.appendingPathComponent("other", isDirectory: true)
        try git(["worktree", "add", "--quiet", other.path, branch.name], in: clone)
        let removal = await GitWorktreeCreator().remove(branch)
        guard case .kept(let message) = removal else { return XCTFail("Unexpected result: \(removal)") }
        XCTAssertTrue(message.hasPrefix("Kept branch feat/elsewhere because it is checked out in /"), message)
        XCTAssertTrue(message.hasSuffix("/other."), message)
        XCTAssertTrue(hasBranch(branch))
        XCTAssertTrue(exists(other))
    }

    func testRemovesWhenTheMainWorktreeIsOnAnUnrelatedBranch() async throws {
        let branch = try await created("unrelated")
        try git(["switch", "--quiet", "--orphan", "lonely"], in: clone)
        try commit(in: clone)
        let removal = await GitWorktreeCreator().remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertFalse(hasBranch(branch))
    }

    func testRemovesWorktreeWhoseFolderWasDeleted() async throws {
        let branch = try await created("deleted")
        try FileManager.default.removeItem(at: branch.destination)
        let removal = await GitWorktreeCreator().remove(branch)
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(try isListed(branch))
        XCTAssertFalse(hasBranch(branch))
    }

    func testNothingToRemoveIsRemoved() async throws {
        let branch = NewBranch(main: clone, name: "feat/never", startCommit: try output(["rev-parse", "HEAD"], in: clone),
                               destination: folder.appendingPathComponent("never", isDirectory: true))
        let removal = await GitWorktreeCreator().remove(branch)
        XCTAssertEqual(removal, .removed)
    }

    func testFailedWorktreeRemovalKeepsTheBranch() async throws {
        let branch = try await created("stuck")
        let folder = folder
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let removal = await GitWorktreeCreator().remove(branch)
        guard case .failed(let message) = removal else { return XCTFail("Unexpected result: \(removal)") }
        let prefix = "Couldn't remove \(branch.destination.path) and branch feat/stuck: "
        XCTAssertTrue(message.hasPrefix(prefix), message)
        XCTAssertGreaterThan(message.count, prefix.count)
        XCTAssertEqual(removal.message, message)
        XCTAssertTrue(hasBranch(branch))
    }

    func testFailedBranchDeletionAfterRemovingTheWorktree() async throws {
        let branch = try await created("held-ref")
        try Data().write(to: clone.appendingPathComponent(".git/refs/heads/feat/held-ref.lock"))
        let removal = await GitWorktreeCreator().remove(branch)
        guard case .failed(let message) = removal else { return XCTFail("Unexpected result: \(removal)") }
        XCTAssertTrue(message.hasPrefix("Removed \(branch.destination.path), but couldn't delete branch feat/held-ref: "
                                        + "error: could not delete reference"), message)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertTrue(hasBranch(branch))
    }

    func testFailedBranchDeletionWithoutWorktree() async throws {
        let branch = try await created("held-ref", withWorktree: false)
        try Data().write(to: clone.appendingPathComponent(".git/refs/heads/feat/held-ref.lock"))
        let removal = await GitWorktreeCreator().remove(branch)
        guard case .failed(let message) = removal else { return XCTFail("Unexpected result: \(removal)") }
        XCTAssertTrue(message.hasPrefix("Couldn't delete branch feat/held-ref: error: could not delete reference"), message)
        XCTAssertTrue(hasBranch(branch))
    }

    func testUnreadableRepositoryFails() async throws {
        let existing = try await created("unreadable", withWorktree: false)
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        let branch = NewBranch(main: missing, name: existing.name, startCommit: existing.startCommit,
                               destination: folder.appendingPathComponent("unreadable", isDirectory: true))
        let removal = await GitWorktreeCreator().remove(branch)
        guard case .failed(let message) = removal else { return XCTFail("Unexpected result: \(removal)") }
        XCTAssertTrue(message.hasPrefix("Couldn't remove \(branch.destination.path) and branch feat/unreadable: "
                                        + "fatal: cannot change to"), message)
        XCTAssertTrue(hasBranch(existing))
    }

    func testRemovalRunsToTheEndInACanceledTask() async throws {
        let branch = try await created("canceled-removal")
        let creator = GitWorktreeCreator()
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return await creator.remove(branch)
        }
        task.cancel()
        let removal = await task.value
        XCTAssertEqual(removal, .removed)
        XCTAssertFalse(exists(branch.destination))
        XCTAssertFalse(hasBranch(branch))
    }

    private func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func commit(in repository: URL) throws {
        try git([
            "-c", "user.name=Quetzal", "-c", "user.email=quetzal@example.invalid", "-c", "commit.gpgSign=false",
            "commit", "--quiet", "--allow-empty", "-m", "Commit"
        ], in: repository)
    }

    @discardableResult
    private func output(_ arguments: [String], in folder: URL) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Git failed: \(arguments)"])
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func git(_ arguments: [String], in folder: URL) throws {
        try output(arguments, in: folder)
    }
}
