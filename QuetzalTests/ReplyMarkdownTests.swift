import Markdown
import XCTest
@testable import Quetzal

final class ReplyMarkdownTests: XCTestCase {
    @MainActor
    func testReferenceLinkAndNestedCommandUseTheWholeReply() throws {
        let reply = render("""
            [Guide][docs]

            > 2. Try this
            >
            >    ```sh
            >    printf 'hello'
            >      pwd
            >
            >    ```

            [docs]: https://example.com/guide
            """)
        let paragraph = try XCTUnwrap(reply.document.child(at: 0) as? Paragraph)
        let link = try XCTUnwrap(ReplyMarkdown.inlineText(paragraph).runs.first?.link)
        XCTAssertEqual(link.absoluteString, "https://example.com/guide")
        let quote = try XCTUnwrap(reply.document.child(at: 1) as? BlockQuote)
        let list = try XCTUnwrap(quote.child(at: 0) as? OrderedList)
        let code = try XCTUnwrap(list.child(at: 0)?.child(at: 1) as? CodeBlock)
        XCTAssertEqual(code.code, "printf 'hello'\n  pwd\n\n")
        XCTAssertEqual(reply.command(for: code)?.script, "printf 'hello'\n  pwd\n")
    }

    @MainActor
    func testStreamingFenceBecomesACommandOnlyWhenItsClosingLineIsComplete() throws {
        var text = AgentText(message: UUID(), text: "```bash\n  echo hi", isComplete: false)
        var reply = ReplyMarkdown(text)
        var block = try XCTUnwrap(reply.document.child(at: 0) as? CodeBlock)
        XCTAssertEqual(block.code, "  echo hi\n")
        XCTAssertNil(reply.command(for: block))

        text.append("\n```\n")
        reply = ReplyMarkdown(text)
        block = try XCTUnwrap(reply.document.child(at: 0) as? CodeBlock)
        XCTAssertEqual(block.code, "  echo hi\n")
        XCTAssertEqual(reply.command(for: block)?.script, "  echo hi")
    }

    @MainActor
    func testEmptyFencesAndTableCellsRemainInTheDocument() throws {
        let reply = render("""
            ```swift
            ```

            | A | B | C |
            |---|---|---|
            | x |   | z |
            """)
        let block = try XCTUnwrap(reply.document.child(at: 0) as? CodeBlock)
        XCTAssertEqual(block.code, "")
        let table = try XCTUnwrap(reply.document.child(at: 1) as? Table)
        let row = try XCTUnwrap(table.body.child(at: 0))
        XCTAssertEqual(row.children.map { String(ReplyMarkdown.inlineText($0).characters) }, ["x", "", "z"])
    }

    @MainActor
    func testOnlyAllowedLinksCarryAnAction() throws {
        let reply = render("[App](custom:open) [Mail](mailto:help@example.com) ![Alt](https://example.com/a.png) <em>raw</em>")
        let paragraph = try XCTUnwrap(reply.document.child(at: 0) as? Paragraph)
        let text = ReplyMarkdown.inlineText(paragraph)
        XCTAssertEqual(String(text.characters), "App Mail Alt <em>raw</em>")
        XCTAssertEqual(text.runs.compactMap { $0.link?.absoluteString }, ["mailto:help@example.com"])
    }

    @MainActor
    private func render(_ text: String) -> ReplyMarkdown {
        ReplyMarkdown(AgentText(message: UUID(), text: text, isComplete: true))
    }
}
