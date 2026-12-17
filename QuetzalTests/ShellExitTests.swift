import XCTest
@testable import Quetzal

final class ShellExitTests: XCTestCase {
    func testWaitStatus() {
        XCTAssertEqual(ShellExit(waitStatus: 0), .status(0))
        XCTAssertEqual(ShellExit(waitStatus: 3 << 8), .status(3))
        XCTAssertEqual(ShellExit(waitStatus: 127 << 8), .status(127))
        XCTAssertEqual(ShellExit(waitStatus: SIGHUP), .signal(SIGHUP))
        // Bit 7 marks a core dump.
        XCTAssertEqual(ShellExit(waitStatus: SIGSEGV | 0x80), .signal(SIGSEGV))
    }

    func testExitMessages() {
        XCTAssertEqual(ShellExit.status(0).message, "The shell exited.")
        XCTAssertEqual(ShellExit.status(2).message, "The shell exited with status 2.")
        XCTAssertEqual(ShellExit.signal(9).message, "The shell was stopped by signal 9.")
    }

    func testResultText() {
        XCTAssertEqual(ShellExit.status(0).resultText, "Exit code 0")
        XCTAssertEqual(ShellExit.signal(9).resultText, "Ended by signal 9")
    }

    func testInterrupt() {
        for exit in [ShellExit.signal(2), .status(130)] { XCTAssertTrue(exit.isInterrupt, "\(exit)") }
        for exit in [ShellExit.status(0), .status(2), .status(129), .signal(15)] { XCTAssertFalse(exit.isInterrupt, "\(exit)") }
    }

    func testStartErrorMessages() {
        XCTAssertEqual(TerminalStartError.worktreeMissing(path: "/tmp/gone").reason, "The folder /tmp/gone no longer exists.")
        XCTAssertEqual(TerminalStartError.noShell.message,
                       "Couldn't start the shell: Quetzal couldn't find an executable login shell, SHELL, or /bin/zsh.")
        XCTAssertEqual(TerminalStartError.worktreeMissing(path: "/tmp/gone").message,
                       "Couldn't start the shell: The folder /tmp/gone no longer exists.")
        XCTAssertEqual(TerminalStartError.launchFailed(shell: "/bin/zsh").message,
                       "Couldn't start the shell: Quetzal couldn't open a pseudo-terminal for /bin/zsh.")
    }
}
