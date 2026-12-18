import Foundation
import XCTest
@testable import Quetzal

final class NewWorktreeLocationTests: XCTestCase {
    private let main = URL(fileURLWithPath: "/temporary/clone", isDirectory: true)

    private func assertPath(_ origin: String?, _ expected: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(NewWorktreeLocation.repositoryPath(origin: origin, main: main), expected,
                       origin.debugDescription, file: file, line: line)
    }

    // MARK: - Repository path

    func testPathOfEachKindOfOrigin() {
        assertPath("https://github.com/yyabumoto/quetzal.git", "github.com/yyabumoto/quetzal")
        assertPath("git@github.com:yyabumoto/quetzal.git", "github.com/yyabumoto/quetzal")
        assertPath("https://gitlab.com/group/subgroup/repo.git", "gitlab.com/group/subgroup/repo")
        assertPath("git@github-work:yyabumoto/quetzal.git", "github-work/yyabumoto/quetzal")
        for local in ["/srv/git/quetzal.git", "../remote", "./a:b", "origin"] { assertPath(local, "local/clone") }
    }

    func testPathLeavesOutUserPortAndGitSuffix() {
        for origin in ["https://github.com/yyabumoto/quetzal", "https://github.com/yyabumoto/quetzal/",
                       "https://github.com/yyabumoto/quetzal.git/", "https://me:token@github.com:8443/yyabumoto/quetzal.git",
                       "ssh://git@github.com:22/yyabumoto/quetzal.git", "git://github.com/yyabumoto/quetzal.git",
                       "github.com:yyabumoto/quetzal.git"] {
            assertPath(origin, "github.com/yyabumoto/quetzal")
        }
    }

    func testPathLowercasesOnlyTheHost() {
        assertPath("https://GitHub.com/Yyabumoto/Quetzal.git", "github.com/Yyabumoto/Quetzal")
        assertPath("git@GitHub.com:Yyabumoto/Quetzal.git", "github.com/Yyabumoto/Quetzal")
        assertPath("https://example.com/a%20b/repo.git", "example.com/a%20b/repo")
    }

    func testPathOfRepositoriesOutsideAnOwner() {
        assertPath("https://example.com/repo.git", "example.com/repo")
        assertPath("host:/srv/git/repo.git", "host/srv/git/repo")
        assertPath("ssh://host/home/me/project/.git", "host/home/me/project")
    }

    func testUnusableOriginGivesTheMainWorktreesFolderName() {
        for origin in [nil, "", "file:///srv/git/quetzal.git", "FILE:///srv/git/quetzal.git",
                       "https://example.com", "https://example.com/", "https://example.com/.git", "git@example.com:",
                       "https:///a/b", "git@:a/b", "https://../a/b",
                       "https://example.com/a//b", "https://example.com/a/./b", "https://example.com/a/../b", "git@example.com:../repo",
                       "https://example.com/a/b\nc", "https://example.com/a\u{7}/b",
                       "ssh://[::1]:22/a/b", "git@[::1]:a/b", "[git@example.com:22]:a/b",
                       "ext::sh -c foo", "codecommit::us-east-1://repo"] {
            assertPath(origin, "local/clone")
        }
    }

    // MARK: - Location

    func testSavedValue() {
        let standard = NewWorktreeLocation.perRepository(root: NewWorktreeLocation.defaultRoot)
        for saved in ["", "relative/folder", "~/worktrees", " /leading"] {
            XCTAssertEqual(NewWorktreeLocation(saved: saved), standard, saved.debugDescription)
        }
        XCTAssertFalse(standard.isChosen)

        for saved in ["/Volumes/Work/worktrees", "/Volumes/Work/ spaced "] {
            let location = NewWorktreeLocation(saved: saved)
            XCTAssertEqual(location, .chosen(URL(fileURLWithPath: saved, isDirectory: true)))
            XCTAssertEqual(location.folder.path, saved)
            XCTAssertTrue(location.isChosen)
        }
    }

    func testFolderForARepository() {
        let root = URL(fileURLWithPath: "/temporary/root", isDirectory: true)
        let perRepository = NewWorktreeLocation.perRepository(root: root)
        XCTAssertEqual(perRepository.folder, root)
        XCTAssertEqual(perRepository.folder(for: "github.com/yyabumoto/quetzal").path,
                       "/temporary/root/github.com/yyabumoto/quetzal")
        XCTAssertEqual(perRepository.folder(for: "example.com/a%20b/repo").path, "/temporary/root/example.com/a%20b/repo")
        XCTAssertEqual(NewWorktreeLocation.chosen(root).folder(for: "github.com/yyabumoto/quetzal"), root)

        XCTAssertEqual(NewWorktreeLocation.defaultRoot.path,
                       FileManager.default.homeDirectoryForCurrentUser.path + "/.quetzal/worktrees")
    }

    func testAbbreviatedPath() {
        XCTAssertEqual(NewWorktreeLocation.defaultRoot.abbreviatedPath, "~/.quetzal/worktrees")
        XCTAssertEqual(URL(fileURLWithPath: "/Volumes/Work/worktrees", isDirectory: true).abbreviatedPath,
                       "/Volumes/Work/worktrees")
    }

    func testCheckFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let link = root.appendingPathComponent("link"), file = root.appendingPathComponent("file")
        let missing = root.appendingPathComponent("missing", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        try Data().write(to: file)

        XCTAssertNoThrow(try NewWorktreeLocation.chosen(root).checkFolder())
        XCTAssertNoThrow(try NewWorktreeLocation.chosen(link).checkFolder())
        for folder in [missing, file] {
            XCTAssertThrowsError(try NewWorktreeLocation.chosen(folder).checkFolder()) { error in
                XCTAssertEqual(error as? NewWorktreeError, .folderMissing(folder))
                XCTAssertEqual(error.localizedDescription, "Couldn't create the worktree: the folder \(folder.path) no longer "
                               + "exists. Choose another folder in Settings, then send again.")
            }
        }
        XCTAssertNoThrow(try NewWorktreeLocation.perRepository(root: missing).checkFolder())
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
    }
}
