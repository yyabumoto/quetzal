import Foundation

/// Reads a Claude Code conversation back from the session file the CLI keeps under projects/.
/// The file format is internal to the CLI, so anything that can't be read is reported as a failure.
nonisolated enum ClaudeTranscript {
    static let unreadableResponses = "Couldn't read the agent's responses in the session file."

    /// Finds <sessionID>.jsonl under CLAUDE_CONFIG_DIR (or ~/.claude)/projects/ and reads it off the main thread.
    static func read(sessionID: String, worktree: URL,
                     environment: [String: String] = ProcessInfo.processInfo.environment) async throws -> [HistoryEntry] {
        try await Task.detached(priority: .userInitiated) {
            guard let file = find(sessionID: sessionID, worktree: worktree, environment: environment) else {
                throw ClaudeCodeFailure("Couldn't find the session file.")
            }
            return try parse(Data(contentsOf: file))
        }.value
    }

    /// The folder name Claude Code uses for a working directory: the real path, with every UTF-16 code unit other
    /// than an ASCII letter or digit replaced by "-".
    static func projectDirectoryName(for worktree: URL) -> String {
        // resolvingSymlinksInPath drops /private from /private/tmp, but the CLI names the folder from the real path.
        let path = realpath(worktree.path, nil).map { pointer in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? worktree.standardizedFileURL.path
        return String(path.utf16.map { unit -> Character in
            switch unit {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: Character(Unicode.Scalar(unit)!)
            default: "-"
            }
        })
    }

    static func configDirectory(environment: [String: String]) -> URL {
        environment["CLAUDE_CONFIG_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
    }

    static func find(sessionID: String, worktree: URL, environment: [String: String]) -> URL? {
        let manager = FileManager.default
        let projects = configDirectory(environment: environment).appendingPathComponent("projects", isDirectory: true)
        let fileName = "\(sessionID).jsonl"
        let name = projectDirectoryName(for: worktree)
        let folders = (try? manager.contentsOfDirectory(atPath: projects.path)) ?? []
        // Names longer than 200 characters are cut and given a hash, so they are matched by their first 200.
        let expected = name.count > 200 ? folders.filter { $0.hasPrefix(String(name.prefix(200))) } : [name]
        // The CLI can resume a conversation from any folder, so the file may sit under another project.
        for folder in expected + folders.sorted() {
            let file = projects.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(fileName)
            if manager.fileExists(atPath: file.path) { return file }
        }
        return nil
    }

    static func parse(_ data: Data) throws -> [HistoryEntry] {
        enum Entry {
            case user(String)
            /// The text blocks of one response, with the API block index of each when the line has one.
            case agent([(index: Int?, text: String)])
        }
        var entries: [Entry] = []
        var responses: [String: Int] = [:]
        var readLines = 0
        var hasUnreadableResponse = false
        for line in data.split(separator: 10) {
            guard let message = try? JSONDecoder().decode(JSON.self, from: Data(line)),
                  message["isSidechain"] != .bool(true) else { continue }
            let body = message["message"]
            switch message["type"].text {
            case "user":
                readLines += 1
                guard message["isMeta"] != .bool(true) else { continue }
                let text: String
                if let content = body["content"].text {
                    text = content
                } else {
                    text = (body["content"].elements ?? []).filter { $0["type"].text == "text" }
                        .compactMap { $0["text"].text }.joined(separator: "\n")
                }
                if !text.isEmpty { entries.append(.user(text)) }
            case "assistant":
                readLines += 1
                guard body["model"].text != "<synthetic>" else { continue }
                if !isReadable(body["content"]) { hasUnreadableResponse = true }
                let blocks = (body["content"].elements ?? []).filter { $0["type"].text == "text" }
                    .compactMap { $0["text"].text }.map { (index: blockIndex(message["apiBlockIndex"]), text: $0) }
                if let id = body["id"].text, let position = responses[id] {
                    if case .agent(let earlier) = entries[position] { entries[position] = .agent(earlier + blocks) }
                } else {
                    if let id = body["id"].text { responses[id] = entries.count }
                    entries.append(.agent(blocks))
                }
            default:
                continue
            }
        }
        guard readLines > 0 else { throw ClaudeCodeFailure("Couldn't read the session file.") }
        let history = entries.compactMap { entry -> HistoryEntry? in
            switch entry {
            case .user(let text): return .user(text)
            case .agent(let blocks):
                guard !blocks.isEmpty else { return nil }
                let ordered = blocks.allSatisfy { $0.index != nil }
                    ? blocks.enumerated().sorted { ($0.element.index!, $0.offset) < ($1.element.index!, $1.offset) }.map(\.element)
                    : blocks
                return .agent(ordered.map(\.text).joined(separator: "\n\n"))
            }
        }
        if hasUnreadableResponse, !history.contains(where: { if case .agent = $0 { true } else { false } }) {
            throw ClaudeCodeFailure(unreadableResponses)
        }
        return history
    }

    private static func blockIndex(_ value: JSON) -> Int? {
        if case .integer(let index) = value { Int(index) } else { nil }
    }

    /// The types of response blocks that are known to have no text to show.
    private static let textlessBlockTypes: Set<String> = ["thinking", "redacted_thinking", "tool_use"]

    private static func isReadable(_ content: JSON) -> Bool {
        guard let blocks = content.elements, !blocks.isEmpty else { return false }
        return blocks.allSatisfy { block in
            guard let type = block["type"].text else { return false }
            return type == "text" ? block["text"].text != nil : textlessBlockTypes.contains(type)
        }
    }
}
