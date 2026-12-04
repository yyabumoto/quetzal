import Foundation
import XCTest
@testable import Quetzal

final class GitCommandTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testSeparatesOutputsAndReturnsNonzeroStatus() async throws {
        let output = try await GitCommand.run(
            ["-c", "alias.both=!echo out; echo 'fatal: bad' >&2; exit 3", "both"], in: folder)
        XCTAssertEqual(output.status, 3)
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "out\n")
        XCTAssertEqual(output.errorLine, "fatal: bad")

        let success = try await GitCommand.run(["--version"], in: folder)
        XCTAssertEqual(success.status, 0)
        XCTAssertTrue(String(decoding: success.stdout, as: UTF8.self).hasPrefix("git version"))
        XCTAssertNil(success.errorLine)
    }

    func testPassesExtraEnvironment() async throws {
        let output = try await GitCommand.run(["-c", "alias.showenv=!printf %s \"$QUETZAL_TEST\"", "showenv"], in: folder,
                                              environment: ["QUETZAL_TEST": "value"])
        XCTAssertEqual(String(decoding: output.stdout, as: UTF8.self), "value")
    }

    func testErrorLinePrefersFatalOrErrorLine() {
        func line(_ text: String) -> String? {
            GitOutput(status: 1, stdout: Data(), stderr: Data(text.utf8)).errorLine
        }
        XCTAssertEqual(line("fatal: 'nowhere' does not appear to be a git repository\n"
                            + "fatal: Could not read from remote repository.\n\n"
                            + "Please make sure you have the correct access rights\nand the repository exists.\n"),
                       "fatal: 'nowhere' does not appear to be a git repository")
        XCTAssertEqual(line("Preparing worktree (new branch 'feat/x')\nfatal: invalid reference: origin/main\n"),
                       "fatal: invalid reference: origin/main")
        XCTAssertEqual(line("hint: something\nerror: could not lock\n"), "error: could not lock")
        XCTAssertEqual(line("first\n  last line  \n\n"), "last line")
        XCTAssertNil(line(" \n\n"))
    }

    func testTerminateStopsTheChild() async throws {
        let started = ContinuousClock.now
        let task = Task {
            try await GitCommand.run(["-c", "alias.slow=!sleep 5", "slow"], in: folder, cancellation: .terminate)
        }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A canceled command must throw.")
        } catch is CancellationError {}
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(4))
    }

    func testFinishWaitsForTheChildBeforeThrowing() async throws {
        let marker = folder.appendingPathComponent("finished")
        let task = Task {
            try await GitCommand.run(["-c", "alias.slow=!sleep 1; touch finished", "slow"], in: folder)
        }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A canceled command must throw.")
        } catch is CancellationError {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
    }

    func testCanceledBeforeLaunchDoesNotRun() async throws {
        let marker = folder.appendingPathComponent("finished")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await GitCommand.run(["-c", "alias.mark=!touch finished", "mark"], in: folder)
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A canceled command must throw.")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }
}
