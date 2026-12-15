import XCTest
@testable import Quetzal

final class TerminalEnvironmentTests: XCTestCase {
    private let directory = URL(fileURLWithPath: "/tmp/work tree", isDirectory: true)

    private func make(_ base: [String: String], version: String? = "1.0") -> [String: String] {
        let pairs = TerminalEnvironment.make(from: base, directory: directory, version: version).map { entry in
            let parts = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), String(parts[1]))
        }
        return Dictionary(uniqueKeysWithValues: pairs)
    }

    func testDescribesTheTerminal() {
        let environment = make(["TERM": "dumb", "COLORTERM": "no", "TERM_PROGRAM": "Apple_Terminal",
                                "TERM_PROGRAM_VERSION": "455", "PWD": "/"])
        XCTAssertEqual(environment["TERM"], "xterm-256color")
        XCTAssertEqual(environment["COLORTERM"], "truecolor")
        XCTAssertEqual(environment["TERM_PROGRAM"], "Quetzal")
        XCTAssertEqual(environment["TERM_PROGRAM_VERSION"], "1.0")
        XCTAssertEqual(environment["PWD"], "/tmp/work tree")
    }

    func testUnknownVersionIsNotSet() {
        XCTAssertNil(make(["TERM_PROGRAM_VERSION": "455"], version: nil)["TERM_PROGRAM_VERSION"])
    }

    func testDropsWhatBelongsToTheParentShell() {
        let environment = make(["OLDPWD": "/", "SHLVL": "2", "TERM_SESSION_ID": "id"])
        XCTAssertNil(environment["OLDPWD"])
        XCTAssertNil(environment["SHLVL"])
        XCTAssertNil(environment["TERM_SESSION_ID"])
    }

    func testLANGIsAddedOnlyWithoutALocale() {
        XCTAssertEqual(make([:])["LANG"], "en_US.UTF-8")
        XCTAssertEqual(make(["LANG": "ja_JP.UTF-8"])["LANG"], "ja_JP.UTF-8")
        XCTAssertNil(make(["LC_ALL": "ja_JP.UTF-8"])["LANG"])
        XCTAssertNil(make(["LC_CTYPE": "UTF-8"])["LANG"])
    }

    func testKeepsOtherVariables() {
        let environment = make(["PATH": "/usr/bin:/bin", "SSH_AUTH_SOCK": "/tmp/a=b"])
        XCTAssertEqual(environment["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(environment["SSH_AUTH_SOCK"], "/tmp/a=b")
    }
}
