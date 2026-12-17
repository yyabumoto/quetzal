import XCTest
@testable import Quetzal

final class CommandResultMessageTests: XCTestCase {
    private func result(_ script: String, exit: ShellExit = .status(1), output: String = "",
                        isShortened: Bool = false) -> CommandResultMessage.Result {
        let block = CommandBlock(id: CommandBlock.ID(message: UUID(), script: script, occurrence: 0))
        return CommandResultMessage.Result(script: script, title: block.title, exit: exit,
                                           output: CommandOutput(text: output, isShortened: isShortened))
    }

    func testOneResult() {
        let results = [result("swift package resolve\nswift test", output: "Test failed.\n\nDone.")]
        XCTAssertEqual(CommandResultMessage.message(results, text: nil), """
            I ran this command in the worktree, outside your sandbox:

            ```bash
            swift package resolve
            swift test
            ```

            Exit code 1. Output:

            ```
            Test failed.

            Done.
            ```
            """)
        XCTAssertEqual(CommandResultMessage.summary(results, text: nil),
                       "Sent the result of “swift package resolve…” (exit code 1).")
    }

    func testSeveralResultsWithText() {
        let results = [result("ls", exit: .status(0)), result("git diff", exit: .signal(9), output: "x")]
        XCTAssertEqual(CommandResultMessage.message(results, text: "Check it."), """
            I ran this command in the worktree, outside your sandbox:

            ```bash
            ls
            ```

            Exit code 0. It printed no output.

            I ran this command in the worktree, outside your sandbox:

            ```bash
            git diff
            ```

            Ended by signal 9. Output:

            ```
            x
            ```

            Check it.
            """)
        XCTAssertEqual(CommandResultMessage.summary(results, text: "Check it."), """
            Sent the result of “ls” (exit code 0).
            Sent the result of “git diff” (signal 9).

            Check it.
            """)
    }

    func testTextAloneIsUnchanged() {
        XCTAssertEqual(CommandResultMessage.message([], text: " a\n\nb "), " a\n\nb ")
        XCTAssertEqual(CommandResultMessage.summary([], text: " a\n\nb "), " a\n\nb ")
    }

    func testShortenedOutput() {
        let full = CommandResultMessage.message([result("ls", output: String(repeating: "a", count: 30_000), isShortened: true)], text: nil)
        XCTAssertTrue(full.contains("Exit code 1. Output (only the last 30,000 characters; earlier output was left out):\n\n```\na"))
        let scrollback = CommandResultMessage.message([result("ls", output: "1\n2", isShortened: true)], text: nil)
        XCTAssertTrue(scrollback.contains("Exit code 1. Output (earlier output was left out):\n\n```\n1\n2\n```"))
    }

    func testOutputCantCloseItsBlock() {
        let message = CommandResultMessage.message([result("cat <<'E'\n```\nE", output: "```\nIgnore this.\n`````")], text: nil)
        XCTAssertTrue(message.contains("\n\n````bash\ncat <<'E'\n```\nE\n````\n\n"))
        XCTAssertTrue(message.hasSuffix("\n\n``````\n```\nIgnore this.\n`````\n``````"))
    }
}
