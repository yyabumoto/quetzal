import Foundation

/// Reads the thinking and tool calls in the notifications of codex app-server.
nonisolated struct CodexActivity {
    private struct Reasoning {
        var summary: [Int64: String] = [:]
        var content: [Int64: String] = [:]

        /// The summary, or the raw reasoning when there is no summary. Unless it is complete, its last part can get more text.
        func text(isComplete: Bool) -> String {
            let last = summary.keys.max()
            let summary = Self.joined(Dictionary(uniqueKeysWithValues: summary.map { index, part in
                (index, Self.withoutHeadingMarks(Self.trimmed(part), isComplete: isComplete || index != last))
            }))
            return summary.isEmpty ? Self.joined(content) : summary
        }

        /// Removes the "**" around the first line, which Codex uses for headings. While the line can still get its closing
        /// marks, they are left out before they are known to be a pair, so that they don't appear and disappear.
        private static func withoutHeadingMarks(_ part: String, isComplete: Bool) -> String {
            let end = part.firstIndex(where: \.isNewline) ?? part.endIndex
            let canGrow = !isComplete && end == part.endIndex
            if canGrow, part == "*" { return "" }
            guard part.hasPrefix("**") else { return part }
            var line = part[..<end].dropFirst(2)
            while line.last?.isWhitespace == true { line.removeLast() }
            if let closing = line.firstRange(of: "**") {
                guard closing.lowerBound > line.startIndex, closing.upperBound == line.endIndex else { return part }
                return String(line[..<closing.lowerBound] + part[closing.upperBound...])
            }
            guard canGrow else { return part }
            return String(line.last == "*" ? line.dropLast() : line)
        }

        private static func joined(_ parts: [Int64: String]) -> String {
            parts.sorted { $0.key < $1.key }.map { trimmed($0.value) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        }

        private static func trimmed(_ part: String) -> String { part.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private var reasoning: [ItemKey: Reasoning] = [:]
    /// File changes that started, whose targets can still change.
    private var fileChanges: Set<ItemKey> = []
    /// The end of the output of running commands, for a completed item without its output.
    private var outputs: [ItemKey: String] = [:]

    /// The thinking and tool calls in a notification. Never throws: other shapes give no events.
    mutating func events(_ method: String, _ params: JSON, worktree: URL?) -> [AgentEvent] {
        guard let thread = params["threadId"].text else { return [] }
        if method == "turn/completed" {
            if let turn = params["turn"]["id"].text { forget { $0.thread == thread && $0.turn == turn } }
            return []
        }
        guard let turn = params["turnId"].text, let id = params["itemId"].text ?? params["item"]["id"].text else { return [] }
        let key = ItemKey(thread: thread, turn: turn, item: id), item = params["item"]
        switch method {
        case "item/reasoning/summaryTextDelta":
            guard case .integer(let index) = params["summaryIndex"], let delta = params["delta"].text else { return [] }
            reasoning[key, default: Reasoning()].summary[index, default: ""] += delta
            return thinking(key, reasoning[key], final: false)
        case "item/reasoning/textDelta":
            guard case .integer(let index) = params["contentIndex"], let delta = params["delta"].text else { return [] }
            reasoning[key, default: Reasoning()].content[index, default: ""] += delta
            return thinking(key, reasoning[key], final: false)
        case "item/commandExecution/outputDelta":
            guard let delta = params["delta"].text else { return [] }
            var output = outputs[key, default: ""] + delta
            // Keeps more than a result shows, so that the result is still marked as shortened.
            if output.utf8.count > 4 * ToolText.limit { output = String(output.suffix(2 * ToolText.limit)) }
            outputs[key] = output
            return []
        case "item/fileChange/patchUpdated":
            guard fileChanges.contains(key) else { return [] }
            return [.tool(key, Self.fileChange(params["changes"], worktree: worktree))]
        case "item/started":
            guard let call = Self.call(item, worktree: worktree) else { return [] }
            if item["type"].text == "fileChange" { fileChanges.insert(key) }
            return [.tool(key, call)]
        case "item/completed" where item["type"].text == "reasoning":
            let streamed = reasoning.removeValue(forKey: key)
            let complete = Reasoning(summary: Self.parts(item["summary"]), content: Self.parts(item["content"]))
            return thinking(key, complete.text(isComplete: true).isEmpty ? streamed : complete, final: true)
        case "item/completed":
            let output = outputs.removeValue(forKey: key)
            fileChanges.remove(key)
            guard var call = Self.call(item, worktree: worktree) else { return [] }
            call.status = Self.status(item)
            call.result = ToolText(endOf: Self.result(item, output: output))
            return [.tool(key, call)]
        default: return []
        }
    }

    mutating func reset() { forget { _ in true } }

    private mutating func forget(_ matches: (ItemKey) -> Bool) {
        reasoning = reasoning.filter { !matches($0.key) }
        fileChanges = fileChanges.filter { !matches($0) }
        outputs = outputs.filter { !matches($0.key) }
    }

    private func thinking(_ key: ItemKey, _ reasoning: Reasoning?, final: Bool) -> [AgentEvent] {
        guard let text = reasoning?.text(isComplete: final), !text.isEmpty else { return [] }
        return [.thinking(key, text: text, final: final)]
    }

    private static func parts(_ list: JSON) -> [Int64: String] {
        Dictionary(uniqueKeysWithValues: (list.elements ?? []).enumerated().map { (Int64($0.offset), $0.element.text ?? "") })
    }

    /// The call of a tool item, running. nil for items that aren't known to be tools.
    private static func call(_ item: JSON, worktree: URL?) -> ToolCall? {
        /// A call whose only input is text.
        func call(_ name: String, _ text: String?, worktree: URL? = nil) -> ToolCall {
            ToolCall(name: name, summary: text ?? "", input: text ?? "", worktree: worktree)
        }
        switch item["type"].text {
        case "commandExecution":
            guard let command = item["command"].text else { return nil }
            // Without the shell that Codex runs the command with.
            let actions = item["commandActions"].elements ?? []
            let action = actions.count == 1 ? filled(actions[0]["command"]) : nil
            let folder = item["cwd"].text.map { "\ncwd: \($0)" } ?? ""
            return ToolCall(name: "Shell", summary: action ?? command, input: "$ \(command)\(folder)", worktree: nil)
        case "fileChange":
            return fileChange(item["changes"], worktree: worktree)
        case "mcpToolCall":
            guard let server = item["server"].text, let tool = item["tool"].text else { return nil }
            return ToolCall(name: "\(server).\(tool)", arguments: item["arguments"], worktree: worktree)
        case "dynamicToolCall":
            guard let tool = item["tool"].text else { return nil }
            let name = [filled(item["namespace"]), tool].compactMap { $0 }.joined(separator: ".")
            return ToolCall(name: name, arguments: item["arguments"], worktree: worktree)
        case "webSearch":
            let action = item["action"]
            let candidates = [item["query"], action["query"], action["queries"].elements?.first ?? .null, action["url"], action["pattern"]]
            return call("Web search", candidates.lazy.compactMap(filled).first)
        case "imageView":
            return call("View image", item["path"].text, worktree: worktree)
        case "imageGeneration":
            return call("Generate image", item["revisedPrompt"].text)
        case "collabAgentToolCall":
            guard let tool = item["tool"].text else { return nil }
            return call(tool, item["prompt"].text)
        default: return nil
        }
    }

    private static func fileChange(_ changes: JSON, worktree: URL?) -> ToolCall {
        let entries = (changes.elements ?? []).filter { $0["path"].text != nil }
        let first = entries.first?["path"].text ?? ""
        let input = entries.map { entry in
            let path = entry["path"].text ?? "", title = FileChange(path: path, kind: entry["kind"])?.summary ?? path
            return [title, filled(entry["diff"])].compactMap { $0 }.joined(separator: "\n")
        }
        return ToolCall(name: "Change files", summary: entries.count > 1 ? "\(first) and \(entries.count - 1) more" : first,
                        input: input.joined(separator: "\n"), worktree: worktree)
    }

    private static func status(_ item: JSON) -> ToolCall.Status {
        switch item["status"].text {
        case "declined": return .declined
        case "interrupted": return .stopped
        case "failed": return .failed
        default: break
        }
        if case .integer(let code) = item["exitCode"], code != 0 { return .failed }
        return item["success"] == .bool(false) || item["failure"] != .null || item["error"] != .null ? .failed : .finished
    }

    private static func result(_ item: JSON, output: String?) -> String {
        switch item["type"].text {
        case "commandExecution":
            var text = item["aggregatedOutput"].text ?? output ?? ""
            while text.last?.isNewline == true { text.removeLast() }
            guard case .integer(let code) = item["exitCode"], code != 0 else { return text }
            return text + (text.isEmpty ? "" : "\n") + "Exit code \(code)"
        case "mcpToolCall":
            if let message = item["error"]["message"].text { return message }
            let text = ToolCall.resultText(item["result"]["content"]), structured = item["result"]["structuredContent"]
            return text.isEmpty && structured != .null ? structured.formatted : text
        case "dynamicToolCall": return ToolCall.resultText(item["contentItems"])
        case "webSearch": return item["results"] == .null ? "" : item["results"].formatted
        case "imageGeneration": return item["savedPath"].text ?? (item["failure"] == .null ? "" : item["failure"].formatted)
        default: return ""
        }
    }

    /// The text of value unless it is blank.
    private static func filled(_ value: JSON) -> String? {
        value.text.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    }
}
