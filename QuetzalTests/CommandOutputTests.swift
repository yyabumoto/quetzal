import XCTest
@testable import Quetzal

@MainActor
final class CommandOutputTests: XCTestCase {
    private func terminal(_ text: String = "", columns: Int = 80, rows: Int = 25) -> QuetzalTerminalView {
        let view = QuetzalTerminalView()
        view.getTerminal().resize(cols: columns, rows: rows)
        view.feed(text: text)
        return view
    }

    private func text(_ view: QuetzalTerminalView) -> String {
        view.output(limit: CommandOutput.limit).text
    }

    func testEmpty() {
        XCTAssertEqual(terminal().output(limit: 10), CommandOutput())
        XCTAssertEqual(terminal("\r\n  \r\n").output(limit: 10), CommandOutput())
    }

    func testLinesWithoutBlanksAtTheirEnds() {
        XCTAssertEqual(text(terminal("\r\none  \r\n\r\n  two \u{1B}[20Gthree\r\na\tb\r\n\r\n")), "\none\n\n  two              three\na       b")
    }

    func testWrappedLinesAreJoined() {
        let long = (0..<60).map { "w\($0)" }.joined(separator: " ")
        XCTAssertEqual(text(terminal(long + "\r\nnext\r\n", columns: 20, rows: 5)), long + "\nnext")
        XCTAssertEqual(text(terminal("12345678  next\r\nend", columns: 10)), "12345678  next\nend")
        XCTAssertEqual(text(terminal("1234567890\r\nend", columns: 10)), "1234567890\nend")
    }

    func testWideCharactersAtAnOddWidth() {
        let wide = String(repeating: "あ", count: 30)
        XCTAssertEqual(text(terminal("日本語 x\r\n\(wide)\r\nend", columns: 9, rows: 5)), "日本語 x\n\(wide)\nend")
    }

    func testOverwritingAndCursorMovement() {
        XCTAssertEqual(text(terminal("10%\r50%\r100% done\r\n\u{1B}[31mred\u{1B}[0m\r\nup\r\nline\u{1B}[1A\u{1B}[2KX\r\n\r\nlast")),
                       "100% done\nred\n    X\nline\nlast")
    }

    func testAlternateScreen() {
        let view = terminal("before\r\n")
        view.feed(text: "\u{1B}[?1049h\u{1B}[Hfull screen")
        XCTAssertEqual(text(view), "full screen")
        view.feed(text: "\u{1B}[?1049lafter")
        XCTAssertEqual(text(view), "before\nafter")
    }

    func testResizingKeepsTheText() {
        let view = terminal((0..<60).map { "w\($0)" }.joined(separator: " ") + "\r\nnext\r\n" + String(repeating: "あ", count: 100) + "\r\nend")
        let before = text(view)
        for (columns, rows) in [(40, 12), (110, 31), (77, 12)] {
            view.getTerminal().resize(cols: columns, rows: rows)
            XCTAssertEqual(text(view), before, "\(columns)x\(rows)")
        }
    }

    func testLimit() {
        let view = terminal("abc\r\ndef\r\n")
        XCTAssertEqual(view.output(limit: 7), CommandOutput(text: "abc\ndef", isShortened: false))
        XCTAssertEqual(view.output(limit: 6), CommandOutput(text: "bc\ndef", isShortened: true))
        XCTAssertEqual(view.output(limit: 3), CommandOutput(text: "def", isShortened: true))
        XCTAssertEqual(view.output(limit: 2), CommandOutput(text: "ef", isShortened: true))
    }

    func testOutputBeyondTheScrollback() {
        let view = terminal((1...9_000).map { "\($0 % 10)\r\n" }.joined())
        XCTAssertFalse(view.output(limit: CommandOutput.limit).isShortened)
        view.feed(text: (1...3_000).map { "\($0 % 10)\r\n" }.joined())
        let output = view.output(limit: CommandOutput.limit)
        XCTAssertTrue(output.isShortened)
        XCTAssertLessThan(output.text.count, CommandOutput.limit)
        XCTAssertTrue(output.text.hasSuffix("8\n9\n0"))
    }

    func testScrollingUpDoesntChangeTheText() {
        let view = terminal((1...100).map { "\($0)\r\n" }.joined())
        let before = text(view)
        view.scrollUp(lines: 50)
        XCTAssertEqual(text(view), before)
        XCTAssertTrue(before.hasPrefix("1\n2\n"))
        XCTAssertTrue(before.hasSuffix("99\n100"))
    }
}
