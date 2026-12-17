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
        let interrupt = "set +m; trap 'exit 130' INT; "
        let bash = interrupt + "case $BASH_VERSION in 3.*) trap '{ [ $? = 130 ] && exit 130; } 2>/dev/null' ERR;; esac; " + pager
        let csh = "setenv PAGER cat; setenv GIT_PAGER cat; "
        let zsh = "trap 'exit 130' INT; TRAPZERR() { [[ $? == 130 ]] 2>/dev/null && exit 130 }; " + pager
        for (shell, prefix) in ["/bin/zsh": zsh,"/opt/homebrew/bin/fish": pager, "/bin/bash": bash, "/bin/sh": bash,
                                "/bin/ksh": interrupt + pager, "/bin/dash": interrupt + pager, "/bin/csh": csh,
                                "/bin/tcsh": csh, "/opt/homebrew/bin/nu": ""] {
            let command = ShellCommand(executable: URL(fileURLWithPath: shell), argv0: "-shell")
            XCTAssertEqual(command.arguments(running: "ls\npwd"), ["-i", "-c", prefix + "ls\npwd"], shell)
        }
    }

    func testAccountShellIsReadFromThePasswordDatabase() throws {
        XCTAssertTrue(try XCTUnwrap(ShellCommand.accountShell()).hasPrefix("/"))
    }
}
