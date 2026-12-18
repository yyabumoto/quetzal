import XCTest
@testable import Quetzal

final class CommandBlockTests: XCTestCase {
    private let message = UUID()

    private func segments(_ text: String) -> [AgentText.Segment] {
        AgentText(message: message, text: text, isComplete: true).segments
    }

    private func scripts(_ text: String) -> [String] {
        blocks(segments(text)).map(\.script)
    }

    private func blocks(_ segments: [AgentText.Segment]) -> [CommandBlock] {
        segments.compactMap { if case .command(let block) = $0 { block } else { nil } }
    }

    private func command(_ script: String, _ occurrence: Int = 0) -> AgentText.Segment {
        .command(CommandBlock(id: CommandBlock.ID(message: message, script: script, occurrence: occurrence)))
    }

    func testShellTags() {
        for tag in ["bash", "sh", "zsh", "shell", "Bash", "ZSH", "zsh title=x", " sh"] {
            XCTAssertEqual(scripts("```\(tag)\nls\n```\n"), ["ls"], tag)
        }
        for tag in ["", "swift", "console", "bashrc", "x bash"] {
            XCTAssertEqual(scripts("```\(tag)\nls\n```\n"), [], tag)
        }
    }

    func testIncompleteBlocksStayText() {
        for text in [
            "```bash\nls", "```bash\nls\n", "```bash\nls\n\n\n", "```bash\nls\n``",
            "````bash\nls\n```\n", "```bash\nls\n~~~\n", "```bash\nls\n    ```\n", "```bash\nls\n``` x\n",
            "- a\n  ```bash\n  ls\nafter\n", "- a\n  ```bash\n  ls\n\nafter\n", "> ```bash\n> ls\nafter\n"
        ] {
            XCTAssertEqual(segments(text), [.text(text)], text)
        }
    }

    func testBlankBlocksStayText() {
        for text in ["```bash\n```\n", "```bash\n\n \n```\n"] {
            XCTAssertEqual(segments(text), [.text(text)], text)
        }
    }

    func testOtherCodeStaysText() {
        for text in ["Use ```bash ls``` now", "text\n\n    ```bash\n    ls\n    ```\n", "<div>\n```bash\nls\n```\n</div>\n",
                     "````markdown\n```bash\nls\n```\n````\n"] {
            XCTAssertEqual(segments(text), [.text(text)], text)
        }
    }

    func testFencesAndContainers() {
        XCTAssertEqual(scripts("~~~sh\nls\n~~~\n"), ["ls"])
        XCTAssertEqual(scripts("````bash\ncat <<'E'\n```\nE\n`````\n"), ["cat <<'E'\n```\nE"])
        XCTAssertEqual(scripts("1. Do\n\n   ```bash\n   ls\n     pwd\n\n   id\n   ```\n2. x"), ["ls\n  pwd\n\nid"])
        XCTAssertEqual(scripts("- a\n  - b\n    - c\n\n      ```sh\n      ls\n      ```"), ["ls"])
        XCTAssertEqual(scripts("> ```bash\n> ls\n> ```\n"), ["ls"])
        XCTAssertEqual(segments("- ```bash\n  ls\n  ```\n- b"), [.text("- "), command("ls"), .text("- b")])
    }

    func testScriptIsTheBlocksText() {
        XCTAssertEqual(scripts("```bash\n\necho &amp; <b> 'a' \"b\" -- ...\n\techo\n\n```\n"),
                       ["\necho &amp; <b> 'a' \"b\" -- ...\n\techo\n"])
    }

    func testLineBreaks() {
        XCTAssertEqual(segments("a\r\n\r\n```bash\r\nls\r\npwd\r\n```\r\n\r\nb"), [.text("a"), command("ls\npwd"), .text("b")])
        XCTAssertEqual(segments("a\u{2028}b\u{85}c\n\n```bash\nls\u{2028}x\n```\nd"),
                       [.text("a\u{2028}b\u{85}c"), command("ls\u{2028}x"), .text("d")])
    }

    func testTextAroundBlocks() {
        XCTAssertEqual(segments("\n# Title\n\nRun  *this*:\n\n```bash\nls\n```\n\n\n  then\n\n~~~sh\npwd\n~~~\n```zsh\nid\n```\nend\n\n"),
                       [.text("\n# Title\n\nRun  *this*:"), command("ls"), .text("  then"), command("pwd"), command("id"),
                        .text("end\n\n")])
        for text in ["", "\n plain *text* \n\n", "```swift\nlet a = 1\n```\n"] {
            XCTAssertEqual(segments(text), [.text(text)], text)
        }
    }

    func testStreamingShowsABlockOnceItsClosingLineEnds() {
        var text = AgentText(message: message, text: "Run:\n```bash\nls\n``", isComplete: false)
        text.append("`")
        XCTAssertEqual(text.segments, [.text("Run:\n```bash\nls\n```")])
        text.append(" x")
        text.append("\n")
        XCTAssertEqual(text.segments, [.text("Run:\n```bash\nls\n``` x\n")])
        text.append("```\nthen")
        XCTAssertEqual(text.segments, [.text("Run:"), command("ls\n``` x"), .text("then")])
        XCTAssertEqual(text.text, "Run:\n```bash\nls\n``` x\n```\nthen")
    }

    func testStreamingEndsLikeParsingAtOnce() {
        for source in ["Run:\n\n```bash\nls 日本\n```\n\nthen\n\n- ```sh\n  pwd\n  ```\n> ~~~zsh\n> id\n> ~~~\nend",
                       "a\r\n```bash\r\nls\r\n```\r\n\r\nb\r\n", "a\r```bash\rls\r```\r\rb\r", "```bash\nls\n```"] {
            for size in [1, 3] {
                var text = AgentText(message: message, text: "", isComplete: false)
                var rest = Substring(source).unicodeScalars
                while !rest.isEmpty {
                    text.append(String(rest.prefix(size)))
                    rest = rest.dropFirst(size)
                }
                text.finish()
                XCTAssertEqual(text.segments, segments(source), source)
                XCTAssertFalse(blocks(text.segments).isEmpty, source)
            }
        }
    }

    func testFinishClosesABlockWithoutALineBreak() {
        var text = AgentText(message: message, text: "```bash\nls\n```", isComplete: false)
        XCTAssertEqual(blocks(text.segments), [])
        text.finish()
        XCTAssertEqual(text.segments, [command("ls")])
    }

    func testBlocksKeepTheirIDs() throws {
        let source = "```bash\nls\n```\n"
        var text = AgentText(message: message, text: source, isComplete: false)
        let id = try XCTUnwrap(blocks(text.segments).first).id
        text.append("\nmore\n\n```bash\npwd\n```\n")
        XCTAssertEqual(blocks(text.segments).first?.id, id)
        text.finish(with: source)
        XCTAssertEqual(blocks(text.segments).map(\.id), [id])
        text.finish(with: "```bash\nid\n```\n" + source + source)
        let ids = blocks(text.segments).map(\.id)
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(ids[1], id)
        XCTAssertNotEqual(ids[2], id)
        XCTAssertEqual(ids[2].script, "ls")
    }

    func testTitle() {
        func title(_ script: String) -> String {
            CommandBlock(id: CommandBlock.ID(message: message, script: script, occurrence: 0)).title
        }
        XCTAssertEqual(title("ls -l"), "ls -l")
        XCTAssertEqual(title("\n  ls\n\n"), "ls")
        XCTAssertEqual(title("swift package resolve\nswift test"), "swift package resolve…")
    }
}
