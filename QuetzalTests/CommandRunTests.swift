import XCTest
@testable import Quetzal

@MainActor
final class CommandRunTests: XCTestCase {
    private let worktree = URL(fileURLWithPath: "/temporary/work", isDirectory: true)
    private let block = CommandBlock(id: CommandBlock.ID(message: UUID(), script: "swift build\nswift test", occurrence: 0))
    private var connection = FakeTerminalConnection()
    private var ended: [CommandRun] = []

    private func start(_ startError: TerminalStartError? = nil) -> CommandRun {
        connection = FakeTerminalConnection()
        connection.startError = startError
        ended = []
        return CommandRun(block: block, worktree: worktree, connection: connection, onEnd: { self.ended.append($0) })
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for the command's state.") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testFinishing() async throws {
        let run = start()
        XCTAssertEqual(connection.directory, worktree)
        XCTAssertEqual(run.state, .running)
        XCTAssertNil(run.statusText)
        XCTAssertNil(run.result)
        XCTAssertNotNil(run.terminal)
        connection.write("one\r\n")
        try await waitFor { run.output.text == "one" }
        connection.write("two\r\n")
        connection.end(.status(1))
        XCTAssertEqual(run.state, .finished(.status(1)))
        XCTAssertEqual(run.output, CommandOutput(text: "one\ntwo"), "The last output must not wait.")
        XCTAssertNil(run.terminal)
        XCTAssertEqual(ended.map(\.id), [run.id])
        XCTAssertEqual(run.result, CommandResultMessage.Result(script: "swift build\nswift test", title: "swift build…",
                                                               exit: .status(1), output: CommandOutput(text: "one\ntwo")))
        await run.stop().value
        XCTAssertEqual(run.state, .finished(.status(1)))
        XCTAssertFalse(connection.isClosed)
    }

    func testOnlySIGINTAnd130CountAsStopped() {
        let expected: [(ShellExit, CommandRun.State)] = [
            (.signal(2), .stopped), (.status(130), .stopped), (.status(129), .finished(.status(129))),
            (.status(0), .finished(.status(0))), (.signal(9), .finished(.signal(9)))
        ]
        for (exit, state) in expected {
            let run = start()
            connection.end(exit)
            XCTAssertEqual(run.state, state)
            XCTAssertEqual(run.result == nil, state == .stopped)
        }
    }

    func testStatusText() {
        let run = start()
        connection.end(.status(1))
        for (delivery, text) in [(CommandRun.Delivery.none, "Exit code 1"), (.sent, "Exit code 1"),
                                 (.afterRequest, "Exit code 1. The result will be sent after the current request."),
                                 (.withNextMessage, "Exit code 1. The result will be sent with your next message.")] {
            run.delivery = delivery
            XCTAssertEqual(run.statusText, text)
        }
        let interrupted = start()
        connection.end(.signal(2))
        XCTAssertEqual(interrupted.statusText, "Stopped. The result wasn't sent.")
    }

    func testStopShowsRunningUntilTheProcessesEnded() async throws {
        let run = start()
        connection.holdsClose = true
        connection.write("partly\r\n")
        let stopping = run.stop()
        XCTAssertEqual(run.output.text, "partly")
        XCTAssertTrue(run.isStopping)
        XCTAssertEqual(run.state, .running)
        XCTAssertEqual(run.stop(), stopping, "A second Stop waits for the first.")
        connection.end(.status(0))
        XCTAssertEqual(run.state, .running)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(connection.isClosed)
        connection.release()
        await stopping.value
        XCTAssertTrue(connection.isClosed)
        XCTAssertFalse(run.isStopping)
        XCTAssertEqual(run.state, .stopped)
        XCTAssertNil(run.terminal)
        XCTAssertEqual(run.statusText, "Stopped. The result wasn't sent.")
        connection.end(.status(0))
        XCTAssertEqual(run.state, .stopped)
        XCTAssertTrue(ended.isEmpty)
    }

    func testFailedStart() async {
        let run = start(.worktreeMissing(path: "/temporary/work"))
        XCTAssertEqual(run.state, .failed(reason: "The folder /temporary/work no longer exists."))
        XCTAssertNil(run.terminal)
        XCTAssertNil(run.statusText)
        XCTAssertNil(run.result)
        await run.stop().value
        XCTAssertNotEqual(run.state, .stopped)
        XCTAssertTrue(ended.isEmpty)
    }

    func testOutputIsReadAtMostEveryQuarterSecond() async throws {
        let run = start()
        connection.write("0\r\n")
        try await waitFor { run.output.text == "0" }
        let start = ContinuousClock.now
        connection.write("1\r\n")
        connection.write("2\r\n")
        XCTAssertEqual(run.output.text, "0")
        try await waitFor { run.output.text != "0" }
        XCTAssertEqual(run.output.text, "0\n1\n2")
        XCTAssertGreaterThan(ContinuousClock.now - start, .milliseconds(150))
        await run.stop().value
    }
}
