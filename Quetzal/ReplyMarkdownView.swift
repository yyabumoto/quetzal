import AppKit
import Markdown
import SwiftUI

struct ReplyMarkdown {
    let document: Markdown.Document
    private let commands: [Int: CommandBlock]

    init(_ reply: AgentText) {
        document = Markdown.Document(parsing: reply.text, options: [.disableSmartOpts])
        commands = reply.commandsByOpeningLine
    }

    func command(for code: CodeBlock) -> CommandBlock? {
        guard let line = code.range?.lowerBound.line, let command = commands[line],
              code.code == command.script + "\n" else { return nil }
        return command
    }

    static func inlineText(_ markup: any Markup) -> AttributedString {
        markup.children.reduce(into: AttributedString()) { text, child in
            text += inline(child)
        }
    }

    private static func inline(_ markup: any Markup) -> AttributedString {
        switch markup {
        case let text as Markdown.Text:
            return AttributedString(text.string)
        case let code as InlineCode:
            var text = AttributedString(code.code)
            text.font = .body.monospaced()
            return text
        case let html as InlineHTML:
            return AttributedString(html.rawHTML)
        case is LineBreak, is SoftBreak:
            return AttributedString("\n")
        case is Markdown.Image:
            return AttributedString(String(inlineText(markup).characters))
        case let link as Markdown.Link:
            var text = inlineText(link)
            if let destination = link.destination, let url = URL(string: destination),
               let scheme = url.scheme?.lowercased(), ["https", "http", "mailto"].contains(scheme) {
                text.link = url
            }
            return text
        case is Strong, is Emphasis:
            var text = inlineText(markup)
            let trait: InlinePresentationIntent = markup is Strong ? .stronglyEmphasized : .emphasized
            for run in text.runs {
                text[run.range].inlinePresentationIntent = (run.inlinePresentationIntent ?? []).union(trait)
            }
            return text
        default:
            return inlineText(markup)
        }
    }
}

struct ReplyMarkdownView: View {
    let text: AgentText
    let commandView: (CommandBlock) -> CommandBlockView

    var body: some View {
        let reply = ReplyMarkdown(text)
        if reply.document.isEmpty {
            Text(verbatim: text.text).textSelection(.enabled)
        } else {
            MarkdownBlocks(parent: reply.document, reply: reply, commandView: commandView)
        }
    }
}

private struct MarkdownBlocks: View {
    let parent: any Markup
    let reply: ReplyMarkdown
    let commandView: (CommandBlock) -> CommandBlockView

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(parent.children.enumerated()), id: \.offset) { _, block in
                MarkdownBlock(markup: block, reply: reply, commandView: commandView)
            }
        }
    }
}

private struct MarkdownBlock: View {
    let markup: any Markup
    let reply: ReplyMarkdown
    let commandView: (CommandBlock) -> CommandBlockView

    var body: some View {
        switch markup {
        case let heading as Heading:
            Text(ReplyMarkdown.inlineText(heading))
                .font(heading.level == 1 ? .title2 : heading.level == 2 ? .title3 : .headline)
                .fontWeight(.semibold)
                .accessibilityAddTraits(.isHeader)
                .textSelection(.enabled)
        case let paragraph as Paragraph:
            Text(ReplyMarkdown.inlineText(paragraph)).textSelection(.enabled)
        case is BlockQuote:
            MarkdownBlocks(parent: markup, reply: reply, commandView: commandView)
                .padding(.leading)
                .overlay(alignment: .leading) {
                    Rectangle().fill(.quaternary).frame(width: 3).accessibilityHidden(true)
                }
        case let list as OrderedList:
            listItems(start: list.startIndex)
        case is UnorderedList:
            listItems(start: nil)
        case let code as CodeBlock:
            if let command = reply.command(for: code) {
                commandView(command)
            } else {
                GroupBox {
                    ReplyCodeView(code: code.code)
                }
            }
        case let table as Markdown.Table:
            ReplyMarkdownTable(table: table)
        case let html as HTMLBlock:
            Text(verbatim: html.rawHTML).textSelection(.enabled)
        case is ThematicBreak:
            Divider()
        default:
            Text(verbatim: markup.format()).textSelection(.enabled)
        }
    }

    private func listItems(start: UInt?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(markup.children.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: start.map { "\($0 + UInt(index))." } ?? "•")
                        .foregroundStyle(.secondary)
                    MarkdownBlocks(parent: item, reply: reply, commandView: commandView)
                }
            }
        }
    }
}

private struct ReplyMarkdownTable: View {
    let table: Markdown.Table

    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                row(table.head).font(.headline)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.body.children.enumerated()), id: \.offset) { _, item in
                    row(item)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func row(_ row: any Markup) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            ForEach(Array(row.children.enumerated()), id: \.offset) { column, cell in
                Text(ReplyMarkdown.inlineText(cell))
                    .textSelection(.enabled)
                    .gridColumnAlignment(alignment(of: column))
            }
        }
    }

    private func alignment(of column: Int) -> HorizontalAlignment {
        guard table.columnAlignments.indices.contains(column) else { return .leading }
        switch table.columnAlignments[column] {
        case .center: return .center
        case .right: return .trailing
        case .left, nil: return .leading
        }
    }
}

struct ReplyCodeView: View {
    let code: String
    /// Shows invisible control characters as escapes. Copy still gives code as it is.
    var showsInvisibleCharacters = false
    var pasteboard = NSPasteboard.general

    var body: some View {
        HStack(alignment: .top) {
            ScrollView(.horizontal) {
                text
                    .font(.body.monospaced())
                    .lineHeight(.normal)
                    .fixedSize(horizontal: true, vertical: false)
                    .textSelection(.enabled)
            }
            Button("Copy") {
                pasteboard.clearContents()
                pasteboard.setString(code, forType: .string)
            }
            .controlSize(.small)
        }
    }

    private var text: SwiftUI.Text {
        let shown = code.hasSuffix("\n") ? String(code.dropLast()) : code
        return showsInvisibleCharacters ? Text(VisibleText(shown)) : Text(verbatim: shown)
    }
}
