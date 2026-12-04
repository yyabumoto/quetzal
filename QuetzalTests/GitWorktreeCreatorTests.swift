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

    func testCreatesBranchAndWorktreeFromFetchedDefaultBranch() async throws {
        try commit(in: remote)
        let latest = try output(["rev-parse", "HEAD"], in: remote)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        XCTAssertEqual(base, NewWorktreeBase(main: clone, defaultBranch: "main"))

        let fetchError = try await creator.fetch(base)
        XCTAssertNil(fetchError)
        let created = try await creator.create(names("copy-button"), from: base, in: repository, fetchError: fetchError)

        let folder = clone.appendingPathComponent(".worktrees/copy-button", isDirectory: true)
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

        let created = try await creator.create(names("from-linked"), from: base, in: repository, fetchError: nil)
        XCTAssertEqual(created.directory, clone.appendingPathComponent(".worktrees/from-linked", isDirectory: true))
        XCTAssertEqual(created.selection.repository.openedFolder, linked)
    }

    func testIgnoreEntryIsAppendedOnlyWhenNeeded() async throws {
        let creator = GitWorktreeCreator()
        let ignore = clone.appendingPathComponent(".gitignore")
        try Data("build".utf8).write(to: ignore)
        var repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        _ = try await creator.create(names("first"), from: base, in: repository, fetchError: nil)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "build\n/.worktrees/\n")

        repository = try await catalog.list(in: clone)
        _ = try await creator.create(names("second"), from: base, in: repository, fetchError: nil)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), "build\n/.worktrees/\n")
        XCTAssertEqual(try output(["rev-list", "--count", "HEAD"], in: clone), "1")
    }

    func testExistingIgnoreRulesAreKept() async throws {
        let creator = GitWorktreeCreator()
        let ignore = clone.appendingPathComponent(".gitignore")
        try Data(".worktrees\n".utf8).write(to: ignore)
        var repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        _ = try await creator.create(names("ignored"), from: base, in: repository, fetchError: nil)
        XCTAssertEqual(try String(contentsOf: ignore, encoding: .utf8), ".worktrees\n")

        try FileManager.default.removeItem(at: ignore)
        let exclude = clone.appendingPathComponent(".git/info/exclude")
        try Data("/.worktrees/\n".utf8).write(to: exclude)
        repository = try await catalog.list(in: clone)
        _ = try await creator.create(names("excluded"), from: base, in: repository, fetchError: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ignore.path))
    }

    func testFailedFetchContinuesFromLocalStartPoint() async throws {
        try git(["remote", "set-url", "origin", root.appendingPathComponent("missing").path], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        let fetchError = try await creator.fetch(base)
        XCTAssertEqual(fetchError?.hasPrefix("fatal: "), true, fetchError ?? "nil")

        let created = try await creator.create(names("offline"), from: base, in: repository, fetchError: fetchError)
        XCTAssertEqual(try output(["rev-parse", "HEAD"], in: created.directory),
                       try output(["rev-parse", "origin/main"], in: clone))

        try git(["update-ref", "-d", "refs/remotes/origin/main"], in: clone)
        do {
            _ = try await creator.create(names("no-start"), from: base, in: repository, fetchError: fetchError)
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

    func testExistingBranchFails() async throws {
        try git(["branch", "feat/taken"], in: clone)
        let creator = GitWorktreeCreator()
        let repository = try await catalog.list(in: clone)
        let base = try await creator.base(for: repository)
        do {
            _ = try await creator.create(names("taken"), from: base, in: repository, fetchError: nil)
            XCTFail("An existing branch must fail.")
        } catch let error as NewWorktreeError {
            guard case .git(let line) = error else { return XCTFail("Unexpected error: \(error)") }
            XCTAssertTrue(line.hasPrefix("fatal: a branch named 'feat/taken' already exists"), line)
        }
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
