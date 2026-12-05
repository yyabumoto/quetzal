import Foundation
import XCTest
@testable import Quetzal

final class GitWorktreeCreatorTests: XCTestCase {
    private let catalog = GitWorktreeCatalog()
    private var root: URL!
    private var remote: URL!
    private var clone: URL!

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
        let base = try await creator.base(for: repository)
        XCTAssertEqual(base, NewWorktreeBase(main: clone, defaultBranch: "main"))

        let fetchError = try await creator.fetch(base)
        XCTAssertNil(fetchError)
        let branch = try await creator.createBranch(names("copy-button"), from: base, fetchError: fetchError)

        let folder = clone.appendingPathComponent(".worktrees/copy-button", isDirectory: true)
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
        XCTAssertEqual(try String(contentsOf: clone.appendingPathComponent(".gitignore"), encoding: .utf8), "/.worktrees/\n")
        XCTAssertEqual(try output(["rev-list", "--count", "HEAD"], in: clone), "1")
    }

    func testLinkedWorktreeCreatesInMainWorktree() async throws {
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try git(["worktree", "add", "--quiet", "--detach", linked.path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: linked)
        let base = try await creator.base(for: repository)
        XCTAssertEqual(base.main, clone)

        let created = try await create(names("from-linked"), with: creator, from: base, in: repository)
        XCTAssertEqual(created.directory, clone.appendingPathComponent(".worktrees/from-linked", isDirectory: true))
        XCTAssertEqual(created.selection.repository.openedFolder, linked)
    }

    func testIgnoreEntryIsAppendedOnlyWhenNeeded() async throws {
        let creator = GitWorktreeCreator()
        let ignore = clone.appendingPathComponent(".gitignore")
        try Data("build".utf8).write(to: ignore)
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        _ = try await creator.createBranch(names("first"), from: base, fetchError: nil)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "build\n/.worktrees/\n")

        _ = try await creator.createBranch(names("second"), from: base, fetchError: nil)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "build\n/.worktrees/\n")
        XCTAssertEqual(try output(["rev-list", "--count", "HEAD"], in: clone), "1")
    }

    func testExistingIgnoreRulesAreKept() async throws {
        let creator = GitWorktreeCreator()
        let ignore = clone.appendingPathComponent(".gitignore")
        try Data(".worktrees\n".utf8).write(to: ignore)
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        _ = try await creator.createBranch(names("ignored"), from: base, fetchError: nil)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), ".worktrees\n")

        try FileManager.default.removeItem(at: ignore)
        let exclude = clone.appendingPathComponent(".git/info/exclude")
        try Data("/.worktrees/\n".utf8).write(to: exclude)
        _ = try await creator.createBranch(names("excluded"), from: base, fetchError: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ignore.path))
    }

    func testFailedFetchContinuesFromLocalStartPoint() async throws {
        try git(["remote", "set-url", "origin", root.appendingPathComponent("missing").path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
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
        let base = try await creator.base(for: repository)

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
        let base = try await creator.base(for: repository)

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
            _ = try await creator.base(for: repository)
            XCTFail("An unset origin/HEAD must fail.")
        } catch let error as NewWorktreeError {
            XCTAssertEqual(error, .noDefaultBranch)
            XCTAssertEqual(error.localizedDescription, "Couldn't create the worktree: origin's default branch is unknown. "
                           + "Run `git remote set-head origin --auto` in the repository, then send again.")
        }

        try git(["remote", "remove", "origin"], in: clone)
        do {
            _ = try await creator.base(for: repository)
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
        let folder = clone.appendingPathComponent(".worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try Data().write(to: folder.appendingPathComponent("stray-file"))

        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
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
        let base = try await creator.base(for: repository)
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
        let base = try await creator.base(for: repository)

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
        let base = try await creator.base(for: repository)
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
