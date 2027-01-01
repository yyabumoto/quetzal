import Foundation

/// A complete code block of an agent response that is tagged as a shell script.
nonisolated struct CommandBlock: Identifiable, Equatable, Sendable {
    struct ID: Hashable, Sendable {
        let message: UUID
        let script: String
        /// Counts the blocks with the same script in the message, from 0.
        let occurrence: Int
    }

    let id: ID
    var script: String { id.script }

    var title: String { script.firstLine }
}

nonisolated extension String {
    /// The first line that isn't blank, with "…" when more lines that aren't blank follow.
    var firstLine: String {
        let lines = split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first else { return "" }
        return lines.count > 1 ? first + "…" : first
    }
}

/// An agent response split into text and command blocks. Blocks keep their IDs while the response streams in.
nonisolated struct AgentText: Equatable, Sendable {
    enum Segment: Equatable, Sendable {
        case text(String)
        case command(CommandBlock)
    }

    private struct Placement: Equatable {
        let block: CommandBlock
        let openingLine: Int
        /// UTF-8 offsets in text, from the opening fence to the end of the closing fence's line.
        let range: Range<Int>
    }

    private let message: UUID
    private(set) var text: String
    private var placements: [Placement] = []
    /// The UTF-8 offset up to which lines were checked for fences.
    private var checked = 0

    init(message: UUID, text: String, isComplete: Bool) {
        self.message = message
        self.text = text
        if isComplete { finish() } else { readFinishedLines() }
    }

    mutating func append(_ delta: String) {
        text += delta
        readFinishedLines()
    }

    /// The final text of the response.
    mutating func finish(with text: String) {
        self.text = text
        finish()
    }

    /// No more text follows.
    mutating func finish() {
        checked = text.utf8.count
        placements = Self.placements(in: text, message: message)
    }

    var commandsByOpeningLine: [Int: CommandBlock] {
        Dictionary(placements.map { ($0.openingLine, $0.block) }, uniquingKeysWith: { first, _ in first })
    }

    var segments: [Segment] {
        guard !placements.isEmpty else { return [.text(text)] }
        let bytes = Array(text.utf8)
        var segments: [Segment] = [], start = 0
        func addText(_ range: Range<Int>, beforeBlock: Bool) {
            var lines = SourceLine.split(bytes[range])
            if range.lowerBound > 0 { lines = Array(lines.drop { $0.isBlank(in: bytes) }) }
            if beforeBlock { while lines.last?.isBlank(in: bytes) == true { lines.removeLast() } }
            guard let first = lines.first, let last = lines.last else { return }
            let end = beforeBlock ? last.content.upperBound : last.end
            segments.append(.text(String(decoding: bytes[first.content.lowerBound..<end], as: UTF8.self)))
        }
        for placement in placements {
            addText(start..<placement.range.lowerBound, beforeBlock: true)
            segments.append(.command(placement.block))
            start = placement.range.upperBound
        }
        addText(start..<bytes.count, beforeBlock: false)
        return segments
    }

    /// Parses again only when a line that can close a block was finished. Until its line ends, what looks like a closing
    /// fence can still turn out to be content.
    private mutating func readFinishedLines() {
        let bytes = text.utf8
        let unread = bytes[bytes.index(bytes.startIndex, offsetBy: checked)...]
        var lines = SourceLine.split(Array(unread)[...])
        // A carriage return at the end can be the first half of a line break.
        while let last = lines.last, last.end == last.content.upperBound || (last.end == unread.count && bytes.last == 0x0D) {
            lines.removeLast()
        }
        guard let end = lines.last?.end else { return }
        let finished = String(decoding: unread.prefix(end), as: UTF8.self)
        checked += end
        guard finished.contains("```") || finished.contains("~~~") else { return }
        placements = Self.placements(in: String(decoding: bytes.prefix(checked), as: UTF8.self), message: message)
    }

    private static func placements(in text: String, message: UUID) -> [Placement] {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full, appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: text, options: options) else { return [] }
        let bytes = Array(text.utf8), lines = SourceLine.split(bytes[...])
        var placements: [Placement] = [], occurrences: [String: Int] = [:]
        for (intent, range) in parsed.runs[\.presentationIntent] {
            guard let hint = intent?.components.lazy.compactMap(\.languageHint).first, isShell(hint),
                  let position = parsed[range].runs.first?.markdownSourcePosition,
                  lines.indices.contains(position.startLine - 1), lines.indices.contains(position.endLine - 1) else { continue }
            let body = String(parsed[range].characters)
            let opening = lines[position.startLine - 1], closing = lines[position.endLine - 1]
            guard let fence = opening.openingFence(in: bytes), closing.isClosingFence(of: bytes[fence], in: bytes),
                  SourceLine.split(Array(body.utf8)[...]).count == position.endLine - position.startLine - 1 else { continue }
            let script = body.hasSuffix("\n") ? String(body.dropLast()) : body
            guard !script.allSatisfy(\.isWhitespace) else { continue }
            let occurrence = occurrences[script, default: 0]
            occurrences[script] = occurrence + 1
            let id = CommandBlock.ID(message: message, script: script, occurrence: occurrence)
            placements.append(Placement(block: CommandBlock(id: id), openingLine: position.startLine,
                                        range: fence..<closing.end))
        }
        return placements
    }

    private static func isShell(_ languageHint: String) -> Bool {
        guard let tag = languageHint.split(whereSeparator: \.isWhitespace).first else { return false }
        return ["bash", "sh", "zsh", "shell"].contains(tag.lowercased())
    }
}

private nonisolated extension PresentationIntent.IntentType {
    var languageHint: String? {
        guard case .codeBlock(let hint) = kind else { return nil }
        return hint
    }
}

/// A line as the Markdown parser counts them, ended by LF, CRLF, or CR only. Character.isNewline accepts more.
private nonisolated struct SourceLine {
    /// Without the line break.
    let content: Range<Int>
    /// After the line break.
    let end: Int

    static func split(_ bytes: ArraySlice<UInt8>) -> [SourceLine] {
        var lines: [SourceLine] = [], start = bytes.startIndex, index = start
        while index < bytes.endIndex {
            let byte = bytes[index]
            index += 1
            guard byte == 0x0A || byte == 0x0D else { continue }
            let content = start..<(index - 1)
            if byte == 0x0D, index < bytes.endIndex, bytes[index] == 0x0A { index += 1 }
            lines.append(SourceLine(content: content, end: index))
            start = index
        }
        if start < bytes.endIndex { lines.append(SourceLine(content: start..<bytes.endIndex, end: bytes.endIndex)) }
        return lines
    }

    func isBlank(in bytes: [UInt8]) -> Bool {
        bytes[content].allSatisfy(Self.isSpace)
    }

    /// The offset of the fence, which list markers and ">" can precede.
    func openingFence(in bytes: [UInt8]) -> Int? {
        content.dropLast(2).first { index in
            [UInt8(ascii: "`"), UInt8(ascii: "~")].contains(bytes[index]) && bytes[index...(index + 2)].allSatisfy { $0 == bytes[index] }
        }
    }

    /// Whether the line holds only a fence. A block cut off by the end of its list or quote ends at another line.
    func isClosingFence(of mark: UInt8, in bytes: [UInt8]) -> Bool {
        let rest = bytes[content].filter { !Self.isSpace($0) && $0 != UInt8(ascii: ">") }
        return rest.count >= 3 && rest.allSatisfy { $0 == mark }
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t")
    }
}
