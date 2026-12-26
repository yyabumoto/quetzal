import Foundation
import XCTest
@testable import Quetzal

final class GitWorktreeCatalogTests: XCTestCase {
    private let catalog = GitWorktreeCatalog()

    func testPorcelainPreservesPathsAndRequiresCompleteRecords() throws {
        let path = "/tmp/作業 space\n"
        let records = try GitWorktreeCatalog.parse(Data("worktree /tmp/bare\0bare\0\0worktree \(path)\0prunable missing\0\0".utf8))
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(records[0].isBare)
        XCTAssertEqual(records[1].worktree.directory.path, path)
        XCTAssertTrue(records[1].worktree.isPrunable)
        XCTAssertThrowsError(try GitWorktreeCatalog.parse(Data()))
        XCTAssertThrowsError(try GitWorktreeCatalog.parse(Data("worktree /tmp/truncated\0".utf8)))
        XCTAssertThrowsError(try GitWorktreeCatalog.parse(Data("worktree relative\0\0".utf8)))
        XCTAssertThrowsError(try GitWorktreeCatalog.parse(Data("worktree /tmp/".utf8) + Data([255, 0, 0])))
    }

    func testPorcelainReadsHeadBranchAndLock() throws {
        let head = "0123456789abcdef0123456789abcdef01234567"
        let records = try GitWorktreeCatalog.parse(Data((
            "worktree /tmp/main\0HEAD \(head)\0branch refs/heads/main\0\0"
            + "worktree /tmp/detached\0HEAD \(head)\0detached\0locked\0\0"
            + "worktree /tmp/locked\0HEAD \(head)\0branch refs/heads/feat/x\0locked in use\0prunable gone\0\0"
            + "worktree /tmp/bare\0bare\0\0"
        ).utf8))
        XCTAssertEqual(records.map(\.worktree.directory.path), ["/tmp/main", "/tmp/detached", "/tmp/locked", "/tmp/bare"])
        XCTAssertEqual(records.map(\.head), [head, head, head, nil])
        XCTAssertEqual(records.map(\.branch), ["refs/heads/main", nil, "refs/heads/feat/x", nil])
        XCTAssertEqual(records.map(\.isLocked), [false, true, true, false])
        XCTAssertEqual(records.map(\.worktree.isPrunable), [false, false, true, false])
        XCTAssertEqual(records.map(\.isBare), [false, false, false, true])
    }

    func testListsLinkedFromSubfolderAndRejectsRemovedWorktree() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let linked = root.appendingPathComponent("日本語 linked\n", isDirectory: true)
        try initialize(main, under: root)
        try git(["worktree", "add", "--detach", linked.path], in: main)
        let child = linked.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)

        let repository = try await catalog.list(in: child)
        XCTAssertEqual(repository.entries.map { canonical($0.directory) }, [canonical(main), canonical(linked)])
        XCTAssertEqual(repository.mainLocation, .gitCandidate)
        let row = try XCTUnwrap(repository.entries.last)
        let destination = try await catalog.validate(row, in: repository)
        XCTAssertEqual(destination, canonical(linked))

        try FileManager.default.removeItem(at: linked)
        do {
            _ = try await catalog.validate(row, in: repository)
            XCTFail("A removed worktree must be rejected.")
        } catch {}
        let updated = try await catalog.list(in: main)
        XCTAssertEqual(updated.entries.last?.isPrunable, true)
    }

    func testSelectedWorktreeCannotBeReplacedByLinkToAnotherWorktree() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let former = root.appendingPathComponent("former", isDirectory: true)
        let replacement = root.appendingPathComponent("replacement", isDirectory: true)
        try initialize(main, under: root)
        try git(["worktree", "add", "--detach", former.path], in: main)
        try git(["worktree", "add", "--detach", replacement.path], in: main)

        let repository = try await catalog.list(in: main)
        let selected = try XCTUnwrap(repository.entries.first { canonical($0.directory) == canonical(former) })
        try git(["worktree", "remove", former.path], in: main)
        try FileManager.default.createSymbolicLink(at: former, withDestinationURL: replacement)
        XCTAssertEqual(canonical(former), canonical(replacement))

        do {
            _ = try await catalog.validate(selected, in: repository)
            XCTFail("A link to another worktree must not change the selected destination.")
        } catch {}
    }

    func testSeparateGitDirectoryPrefersOpenedRootAndEffectiveSetting() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let admin = root.appendingPathComponent("admin", isDirectory: true)
        let metadata = admin.appendingPathComponent(".git", isDirectory: true)
        let checkout = root.appendingPathComponent("checkout", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createDirectory(at: admin, withIntermediateDirectories: false)
        try initialize(checkout, under: root, arguments: ["--separate-git-dir", metadata.path])
        try git(["worktree", "add", "--detach", linked.path], in: checkout)

        let direct = try await catalog.list(in: checkout)
        XCTAssertEqual(direct.entries.first?.directory, canonical(checkout))
        XCTAssertEqual(direct.mainLocation, .confirmed)

        let candidate = try await catalog.list(in: linked)
        XCTAssertEqual(candidate.entries.first.map { canonical($0.directory) }, canonical(admin))
        XCTAssertEqual(candidate.mainLocation, .gitCandidate)

        try git(["config", "--local", "core.worktree", ".."], in: checkout)
        try git(["config", "--local", "extensions.worktreeConfig", "true"], in: checkout)
        try git(["--git-dir=\(metadata.path)", "config", "--worktree", "core.worktree", "../../checkout"], in: checkout)
        let configured = try await catalog.list(in: linked)
        XCTAssertEqual(configured.entries.first?.directory, canonical(checkout))
        XCTAssertEqual(configured.mainLocation, .confirmed)
        let row = try XCTUnwrap(configured.entries.first)
        let valid = try await catalog.validate(row, in: configured)
        XCTAssertEqual(valid, canonical(checkout))

        try git(["--git-dir=\(metadata.path)", "config", "--local", "extensions.worktreeConfig", "false"], in: checkout)
        let shared = try await catalog.list(in: linked)
        XCTAssertEqual(shared.entries.first?.directory, canonical(admin))
        XCTAssertEqual(shared.mainLocation, .confirmed)
    }

    func testMissingFolderSaysItNoLongerExists() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("old-project", isDirectory: true)
        do {
            _ = try await catalog.list(in: missing)
            XCTFail("Listing a missing folder must fail.")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Couldn't open \(missing.path): the folder no longer exists.")
        }
    }

    @MainActor
    func testRemovingFromTheListLeavesTheFolderAndWorktrees() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try initialize(main, under: root)
        try git(["worktree", "add", "--detach", linked.path], in: main)
        let suite = "GitWorktreeCatalogTests-\(UUID().uuidString)"
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }

        let list = RepositoryList(store: store)
        let opened = await list.open(main).value
        let id = try XCTUnwrap(opened)
        list.remove(id)
        XCTAssertTrue(list.entries.isEmpty)
        let repository = try await catalog.list(in: main)
        XCTAssertEqual(repository.entries.map { canonical($0.directory) }, [canonical(main), canonical(linked)])
        XCTAssertFalse(repository.entries.contains(where: \.isPrunable))
    }

    func testReplacedRepositoryAtSamePathCannotStart() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        try initialize(main, under: root)
        let repository = try await catalog.list(in: main)
        let selected = try XCTUnwrap(repository.entries.first)
        try FileManager.default.moveItem(at: main, to: root.appendingPathComponent("old-main"))
        try initialize(main, under: root)

        do {
            _ = try await catalog.validate(selected, in: repository)
            XCTFail("A different repository at the same path must be rejected.")
        } catch {}
    }

    func testBareRepositoryListsOnlyItsLinkedWorktree() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let bare = root.appendingPathComponent("bare", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try initialize(main, under: root)
        try git(["clone", "--quiet", "--bare", main.path, bare.path], in: root)
        let empty = try await catalog.list(in: bare)
        XCTAssertTrue(empty.entries.isEmpty)
        XCTAssertEqual(empty.mainLocation, .bare)
        XCTAssertEqual(empty.newWorktree, .bare)
        XCTAssertNil(empty.mainWorktree)
        try git(["worktree", "add", "--detach", linked.path], in: bare)
        let repository = try await catalog.list(in: bare)
        XCTAssertEqual(repository.entries.map { canonical($0.directory) }, [canonical(linked)])
        let selected = try XCTUnwrap(repository.entries.first)
        let destination = try await catalog.validate(selected, in: repository)
        XCTAssertEqual(destination, canonical(linked))
    }

    func testCloneCanCreateWorktreesFromOriginsDefaultBranch() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = root.appendingPathComponent("remote", isDirectory: true)
        let clone = root.appendingPathComponent("clone", isDirectory: true)
        try initialize(remote, under: root)
        try git(["clone", "--quiet", remote.path, clone.path], in: root)

        let repository = try await catalog.list(in: clone)
        XCTAssertEqual(repository.newWorktree, .available(defaultBranch: "main", repositoryPath: "local/clone"))
        XCTAssertNil(repository.newWorktree.unavailableReason)
        XCTAssertEqual(repository.mainWorktree?.directory, canonical(clone))

        try git(["remote", "set-head", "origin", "-d"], in: clone)
        let unset = try await catalog.list(in: clone)
        XCTAssertEqual(unset.newWorktree, .available(defaultBranch: nil, repositoryPath: "local/clone"))
    }

    func testRepositoryPathComesFromTheExpandedOriginURL() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        try initialize(main, under: root)
        try git(["remote", "add", "origin", "short:owner/repo.git"], in: main)
        try git(["config", "url.https://example.invalid/.insteadOf", "short:"], in: main)

        let repository = try await catalog.list(in: main)
        XCTAssertEqual(repository.newWorktree,
                       .available(defaultBranch: nil, repositoryPath: "example.invalid/owner/repo"))
    }

    func testLocalRepositoryPathUsesTheMainWorktreesFolderName() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try initialize(main, under: root)
        try git(["remote", "add", "origin", root.appendingPathComponent("remote").path], in: main)
        try git(["worktree", "add", "--quiet", "--detach", linked.path], in: main)
        let expected = NewWorktreeSupport.available(defaultBranch: nil, repositoryPath: "local/main")

        let opened = try await catalog.list(in: linked)
        XCTAssertEqual(opened.newWorktree, expected)

        // origin stays listed by its fetch setting, and Git reports the remote's name as its URL.
        try git(["config", "--unset", "remote.origin.url"], in: main)
        let withoutURL = try await catalog.list(in: main)
        XCTAssertEqual(withoutURL.newWorktree, expected)
    }

    func testRepositoryWithoutOriginCannotCreateWorktrees() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        try initialize(main, under: root)
        try git(["remote", "add", "upstream", main.path], in: main)

        let repository = try await catalog.list(in: main)
        XCTAssertEqual(repository.newWorktree, .noOrigin)
        XCTAssertEqual(repository.newWorktree.unavailableReason,
                       "This repository has no origin remote, so Quetzal can't create a worktree. Select an existing worktree.")
    }

    func testUnknownMainWorktreeCannotCreateWorktrees() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let checkout = root.appendingPathComponent("checkout", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try initialize(checkout, under: root, arguments: ["--separate-git-dir", root.appendingPathComponent("metadata").path])
        try git(["remote", "add", "origin", checkout.path], in: checkout)
        try git(["worktree", "add", "--detach", linked.path], in: checkout)

        let repository = try await catalog.list(in: linked)
        XCTAssertEqual(repository.mainLocation, .unavailable)
        XCTAssertEqual(repository.newWorktree, .mainUnknown)
        XCTAssertNil(repository.mainWorktree)
    }

    // MARK: - Outside Git

    private static let unreadable =
        "Git couldn't read the repository for this folder. Check the repository, then open the folder again."

    private func assertOutsideGit(_ folder: URL, file: StaticString = #filePath, line: UInt = #line) async throws {
        let opened = try await catalog.list(in: folder)
        XCTAssertFalse(opened.isRepository, folder.path, file: file, line: line)
        XCTAssertEqual(opened.identity, .folder(canonical(folder).path), file: file, line: line)
        XCTAssertEqual(opened.openedFolder, folder, file: file, line: line)
        XCTAssertEqual(opened.entries.map(\.directory), [folder], file: file, line: line)
        XCTAssertEqual(opened.entries.map(\.isPrunable), [false], file: file, line: line)
        XCTAssertEqual(opened.mainLocation, .notGit, file: file, line: line)
        XCTAssertEqual(opened.newWorktree, .notGit, file: file, line: line)
        XCTAssertNil(opened.mainWorktree, file: file, line: line)
    }

    private func createFolder(_ path: String, in root: URL) throws -> URL {
        let folder = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func hasGit(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path)
    }

    func testFolderOutsideGitListsOnlyItself() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = try createFolder("notes", in: root)
        try await assertOutsideGit(notes)
        XCTAssertFalse(hasGit(notes))
    }

    func testOtherFoldersOutsideGit() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await assertOutsideGit(try createFolder("notes/2026", in: root))
        // On another volume than its parent, where Git stops looking with another message.
        try await assertOutsideGit(URL(fileURLWithPath: "/dev", isDirectory: true))

        for name in ["Head", "Objects", "Refs"] { _ = try createFolder("assets/\(name)", in: root) }
        try await assertOutsideGit(root.appendingPathComponent("assets", isDirectory: true))
        let files = try createFolder("files", in: root)
        for name in ["objects", "refs"] { try Data().write(to: files.appendingPathComponent(name)) }
        try await assertOutsideGit(files)
    }

    func testSubfolderOfTheMainWorktreeListsTheRepository() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try initialize(main, under: root)
        try git(["worktree", "add", "--quiet", "--detach", linked.path], in: main)
        let repository = try await catalog.list(in: try createFolder("docs/notes", in: main))
        XCTAssertTrue(repository.isRepository)
        XCTAssertEqual(repository.entries.map { canonical($0.directory) }, [canonical(main), canonical(linked)])
        XCTAssertEqual(repository.mainLocation, .confirmed)
    }

    func testDamagedRepositoriesAreNotFoldersOutsideGit() async throws {
        let manager = FileManager.default
        let root = try temporaryFolder()
        defer { try? manager.removeItem(at: root) }
        var folders: [URL] = []

        _ = try createFolder("empty/.git", in: root)
        folders.append(root.appendingPathComponent("empty", isDirectory: true))
        for (name, contents) in [("missing", "gitdir: /nonexistent\n"), ("invalid", "not a gitfile\n")] {
            let folder = try createFolder(name, in: root)
            try Data(contents.utf8).write(to: folder.appendingPathComponent(".git"))
            folders.append(folder)
        }
        let broken = try createFolder("broken-link", in: root)
        try manager.createSymbolicLink(atPath: broken.appendingPathComponent(".git").path, withDestinationPath: "/nonexistent")
        folders.append(broken)

        let head = root.appendingPathComponent("head", isDirectory: true)
        try initialize(head, under: root)
        try Data("damaged\n".utf8).write(to: head.appendingPathComponent(".git/HEAD"))
        folders += [head, try createFolder("child", in: head)]
        let config = root.appendingPathComponent("config", isDirectory: true)
        try initialize(config, under: root)
        try Data("[damaged\n".utf8).write(to: config.appendingPathComponent(".git/config"))
        folders.append(config)

        let bareHead = root.appendingPathComponent("bare-head", isDirectory: true)
        try git(["init", "--quiet", "--bare", bareHead.path], in: root)
        try Data("damaged\n".utf8).write(to: bareHead.appendingPathComponent("HEAD"))
        folders.append(bareHead)
        for name in ["HEAD", "objects", "refs"] {
            let bare = root.appendingPathComponent("bare-without-\(name)", isDirectory: true)
            try git(["init", "--quiet", "--bare", bare.path], in: root)
            try manager.removeItem(at: bare.appendingPathComponent(name))
            folders.append(bare)
        }

        for folder in folders {
            do {
                let opened = try await catalog.list(in: folder)
                XCTFail("\(folder.lastPathComponent) must fail; isRepository is \(opened.isRepository).")
            } catch {
                XCTAssertEqual(error.localizedDescription, Self.unreadable, folder.lastPathComponent)
            }
        }
    }

    func testOnlyGitsMessageThatItFoundNoRepositoryCounts() {
        func reports(_ stderr: String, status: Int32 = 128) -> Bool {
            GitWorktreeCatalog.reportsNoRepository(GitOutput(status: status, stdout: Data(), stderr: Data(stderr.utf8)))
        }
        let parents = "fatal: not a git repository (or any of the parent directories): .git\n"
        let mount = "fatal: not a git repository (or any parent up to mount point /)\n"
            + "Stopping at filesystem boundary (GIT_DISCOVERY_ACROSS_FILESYSTEM not set).\n"
        XCTAssertTrue(reports(parents))
        XCTAssertTrue(reports(mount))
        for line in ["git(123) MallocStackLogging: could not tag MSL-related memory as no_footprint\n",
                     "git: error: couldn't create cache file '/tmp/xcrun_db'\n", "error: something else\n"] {
            XCTAssertTrue(reports(line + parents), line)
        }

        for other in ["fatal: detected dubious ownership in repository at '/w'\n", "fatal: bad config line 1 in file /w/.git/config\n",
                      "fatal: not a git repository: (null)\n", "fatal: invalid gitfile format: /w/.git\n",
                      "fatal: Expected git repo version <= 1, found 99\n",
                      "fatal: cannot use bare repository '/w' (safe.bareRepository is 'explicit')\n",
                      "fatal: cannot change to '/w': Permission denied\n", ""] {
            XCTAssertFalse(reports(other), other)
        }
        for status: Int32 in [0, 1, 129] { XCTAssertFalse(reports(parents, status: status), "\(status)") }
    }

    func testFolderOutsideGitStaysValidAfterGitInit() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = try createFolder("notes", in: root)
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: notes)
        let opened = try await catalog.list(in: link)
        let row = try XCTUnwrap(opened.entries.first)
        let valid = try await catalog.validate(row, in: opened)
        XCTAssertEqual(valid, canonical(notes))
        XCTAssertFalse(hasGit(notes))

        try git(["init", "--quiet"], in: notes)
        let initialized = try await catalog.validate(row, in: opened)
        XCTAssertEqual(initialized, canonical(notes))
    }

    func testChangedFolderOutsideGitCannotStart() async throws {
        let manager = FileManager.default
        let root = try temporaryFolder()
        defer { try? manager.removeItem(at: root) }
        let removed = try createFolder("removed", in: root), replaced = try createFolder("replaced", in: root)
        let first = try createFolder("first", in: root), second = try createFolder("second", in: root)
        let link = root.appendingPathComponent("link", isDirectory: true)
        try manager.createSymbolicLink(at: link, withDestinationURL: first)
        var opened: [RepositoryWorktrees] = []
        for folder in [removed, replaced, link] { opened.append(try await catalog.list(in: folder)) }

        try manager.removeItem(at: removed)
        try manager.removeItem(at: replaced)
        try Data().write(to: URL(fileURLWithPath: replaced.path))
        try manager.removeItem(at: URL(fileURLWithPath: link.path))
        try manager.createSymbolicLink(at: link, withDestinationURL: second)
        for repository in opened {
            do {
                _ = try await catalog.validate(repository.entries[0], in: repository)
                XCTFail("\(repository.openedFolder.lastPathComponent) must be rejected.")
            } catch {
                XCTAssertEqual(error.localizedDescription,
                               "This folder is no longer available. Open it again to start a session.",
                               repository.openedFolder.lastPathComponent)
            }
        }
    }

    func testRepositoryThatLostGitCannotStart() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        try initialize(main, under: root)
        let repository = try await catalog.list(in: main)
        try FileManager.default.removeItem(at: main.appendingPathComponent(".git"))
        do {
            _ = try await catalog.validate(repository.entries[0], in: repository)
            XCTFail("A repository must not pass as a folder outside Git.")
        } catch {
            XCTAssertEqual(error.localizedDescription,
                           "This worktree is no longer available. Open the repository and select a worktree again.")
        }
    }

    @MainActor
    func testSelectedWorktreeStartsCodexInItsOwnDirectory() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let main = root.appendingPathComponent("main", isDirectory: true)
        let linked = root.appendingPathComponent("selected worktree", isDirectory: true)
        try initialize(main, under: root)
        try git(["worktree", "add", "--detach", linked.path], in: main)
        let repository = try await catalog.list(in: main)
        let row = try XCTUnwrap(repository.entries.first { canonical($0.directory) == canonical(linked) })
        let selected = WorktreeSelection(worktree: row, repository: repository)
        let destination = try await catalog.validate(selected.worktree, in: selected.repository)
        let server = try MockServer("""
        assert os.path.basename(os.getcwd()) == "selected worktree"
        start()
        time.sleep(12)
        """)
        defer { try? server.remove() }

        let session = ChatSession(namer: .fallbackOnly)
        await session.start(worktree: destination, settings: ModelSettings(model: nil, effort: nil), executable: server.executable)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertEqual(session.worktree, canonical(linked))
        await session.close()
    }

    private func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return canonical(folder)
    }

    private func initialize(_ repository: URL, under root: URL, arguments: [String] = []) throws {
        try git(["init", "--quiet", "--initial-branch=main"] + arguments + [repository.path], in: root)
        try git([
            "-c", "user.name=Quetzal", "-c", "user.email=quetzal@example.invalid", "-c", "commit.gpgSign=false",
            "commit", "--quiet", "--allow-empty", "-m", "Initial"
        ], in: repository)
    }

    private func git(_ arguments: [String], in folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "Git fixture failed: \(arguments)"])
        }
    }
}
