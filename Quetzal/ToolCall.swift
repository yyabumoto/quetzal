import Foundation

/// Text of a tool call, at most limit characters.
nonisolated struct ToolText: Equatable, Sendable {
    static let limit = CommandOutput.limit
    private(set) var text = ""
    private(set) var isShortened = false

    init() {}

    /// Keeps the start of text, for an input.
    init(startOf text: String) {
        let kept = text.prefix(Self.limit)
        self.text = String(kept)
        isShortened = kept.endIndex != text.endIndex
    }

    /// Keeps the end of text, for a result, where errors usually are.
    init(endOf text: String) {
        let kept = text.suffix(Self.limit)
        self.text = String(kept)
        isShortened = kept.startIndex != text.startIndex
    }
}

/// A tool an agent used.
nonisolated struct ToolCall: Equatable, Sendable {
    enum Status: Equatable, Sendable { case running, finished, failed, declined, stopped }

    let name: String
    /// One line that tells calls of the same tool apart. Empty when the input has nothing to show.
    let summary: String
    let input: ToolText
    var status = Status.running
    var result = ToolText()

    /// A call whose input is a JSON object, as Claude Code, MCP, and dynamic tools have.
    init(name: String, arguments: JSON, worktree: URL?) {
        let key = Self.summaryKeys.first { arguments[$0].text?.isBlank == false }
        let isPath = key.map(Self.pathKeys.contains) ?? false
        self.init(name: name, summary: key.flatMap { arguments[$0].text } ?? Self.line(arguments),
                  input: Self.inputText(arguments), worktree: isPath ? worktree : nil)
    }

    /// With worktree, a summary that starts with a path in it shows the path relative to it.
    init(name: String, summary: String, input: String, worktree: URL?) {
        self.name = name
        let line = (worktree.map { Self.relative(summary, to: $0) } ?? summary).firstLine
        self.summary = line.count > Self.summaryLimit ? line.prefix(Self.summaryLimit - 1) + "…" : line
        self.input = ToolText(startOf: input)
    }

    /// The text of an MCP-style content value: a string, or an array of blocks.
    static func resultText(_ content: JSON) -> String {
        if let text = content.text { return text }
        return (content.elements ?? []).compactMap { block in
            block["text"].text ?? block["resource"]["text"].text ?? block["type"].text.map { "[\($0)]" }
        }.joined(separator: "\n")
    }

    private static let summaryLimit = 200
    private static let pathKeys = ["file_path", "notebook_path"]
    private static let summaryKeys = ["command"] + pathKeys + ["pattern", "query", "url", "skill", "description", "prompt"]

    private static func line(_ arguments: JSON) -> String {
        if arguments == .null || arguments.fields?.isEmpty == true { return "" }
        return arguments.text ?? arguments.compact
    }

    private static func inputText(_ arguments: JSON) -> String {
        guard var fields = arguments.fields else { return line(arguments) }
        var lines: [String] = []
        if let command = fields["command"]?.text {
            lines.append("$ \(command)")
            fields["command"] = nil
        }
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            let text = value.text ?? value.compact
            lines.append(text.contains(where: \.isNewline) ? "\(key):\n\(text)" : "\(key): \(text)")
        }
        return lines.joined(separator: "\n")
    }

    private static func relative(_ path: String, to worktree: URL) -> String {
        // The CLI can report the path with links resolved. URL.resolvingSymlinksInPath leaves out "/private".
        let real = realpath(worktree.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        }
        for root in [worktree.path, real].compactMap({ $0 }) where path.hasPrefix(root + "/") {
            return String(path.dropFirst(root.count + 1))
        }
        return path
    }
}

private nonisolated extension String {
    var isBlank: Bool { allSatisfy(\.isWhitespace) }
}
