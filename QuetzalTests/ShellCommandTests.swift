import XCTest
@testable import Quetzal

final class ShellCommandTests: XCTestCase {
    private func login(account: String?, shell: String?, executable: Set<String>) -> ShellCommand? {
        ShellCommand.login(accountShell: account, environment: shell.map { ["SHELL": $0] } ?? [:],
                           isExecutable: { executable.contains($0.path) })
    }

    func testAccountShellComesFirst() {
        let command = login(account: "/opt/homebrew/bin/fish", shell: "/bin/bash",
                            executable: ["/opt/homebrew/bin/fish", "/bin/bash", "/bin/zsh"])
        XCTAssertEqual(command, ShellCommand(executable: URL(fileURLWithPath: "/opt/homebrew/bin/fish"), argv0: "-fish"))
    }

    func testFallsBackToSHELL() {
        let executable: Set = ["/bin/bash", "/bin/zsh"]
        let bash = ShellCommand(executable: URL(fileURLWithPath: "/bin/bash"), argv0: "-bash")
        XCTAssertEqual(login(account: nil, shell: "/bin/bash", executable: executable), bash)
        XCTAssertEqual(login(account: "bin/fish", shell: "/bin/bash", executable: executable), bash)
        XCTAssertEqual(login(account: "/missing/fish", shell: "/bin/bash", executable: executable), bash)
    }

    func testFallsBackToZsh() {
        let zsh = ShellCommand(executable: URL(fileURLWithPath: "/bin/zsh"), argv0: "-zsh")
        XCTAssertEqual(login(account: nil, shell: nil, executable: ["/bin/zsh"]), zsh)
        XCTAssertEqual(login(account: "/missing/fish", shell: "bash", executable: ["/bin/zsh"]), zsh)
    }

    func testNoExecutableShell() {
        XCTAssertNil(login(account: "/missing/fish", shell: "/missing/bash", executable: []))
    }

    func testArgumentsThatRunAScript() {
        let pager = "export PAGER=cat GIT_PAGER=cat; "
        let csh = "setenv PAGER cat; setenv GIT_PAGER cat; "
        for (shell, prefix) in ["/bin/zsh": pager, "/bin/bash": pager, "/bin/sh": pager, "/opt/homebrew/bin/fish": pager,
                                "/bin/ksh": pager, "/bin/dash": pager, "/bin/csh": csh, "/bin/tcsh": csh,
                                "/opt/homebrew/bin/nu": ""] {
            let command = ShellCommand(executable: URL(fileURLWithPath: shell), argv0: "-shell")
            XCTAssertEqual(command.arguments(running: "ls\npwd"), ["-i", "-c", prefix + "ls\npwd"], shell)
        }
    }

    func testAccountShellIsReadFromThePasswordDatabase() throws {
        XCTAssertTrue(try XCTUnwrap(ShellCommand.accountShell()).hasPrefix("/"))
    }
}
