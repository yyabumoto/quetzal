import Foundation

nonisolated struct ClaudeCodeFailure: LocalizedError {
    let message: String
    let code: String?

    init(_ message: String, code: String? = nil) {
        self.message = message
        self.code = code
    }
    var errorDescription: String? { message }

    static let malformed = Self("Claude Code sent an invalid message.")
    static let disconnected = Self("The Claude Code connection closed.")
}

nonisolated enum ClaudeCodeEffort {
    static let levels = ["low", "medium", "high", "xhigh", "max", "ultracode"]
}

nonisolated enum ClaudePermissionMode {
    /// The modes Quetzal offers and passes to the CLI. The CLI can report others.
    static let choices = ["default", "auto", "acceptEdits", "plan"]

    static func name(_ mode: String) -> String {
        switch mode {
        case "default": "Default"
        case "auto": "Auto"
        case "acceptEdits": "Accept Edits"
        case "plan": "Plan"
        case "bypassPermissions": "Bypass Permissions"
        case "dontAsk": "Don't Ask"
        default: mode
        }
    }
}

/// How the CLI opens its conversation: a new one with the given ID, or a saved one.
nonisolated enum ClaudeSessionArgument: Equatable, Sendable {
    case new(String)
    case resume(String)
}

nonisolated enum ClaudeCodeArguments {
    static func make(settings: ModelSettings, session: ClaudeSessionArgument, project: ClaudeCodeProject) -> [String] {
        var arguments = ["--output-format", "stream-json", "--verbose", "--input-format", "stream-json"]
        if let effort = settings.effort { arguments += ["--effort", effort] }
        if let model = settings.model { arguments += ["--model", model] }
        // Other modes come from the user's settings. Without the argument the CLI reads them again, so a mode removed
        // from the settings isn't forced on a resumed session.
        if let mode = settings.permissionMode, ClaudePermissionMode.choices.contains(mode) {
            arguments += ["--permission-mode", mode]
        }
        arguments += ["--permission-prompt-tool", "stdio", "--include-partial-messages"]
        switch session {
        case .new(let id): arguments += ["--session-id", id]
        case .resume(let id): arguments += ["--resume", id]
        }
        arguments += ["--disallowedTools", "AskUserQuestion",
                      // 作業先は信頼の確認を経ていないので、プロジェクトの設定（許可、フック、MCP）を読ませない。
                      "--setting-sources", "user"]
        var permissions: [String: JSON] = [:]
        if !project.deny.isEmpty { permissions["deny"] = .array(project.deny.map(JSON.string)) }
        if !project.ask.isEmpty { permissions["ask"] = .array(project.ask.map(JSON.string)) }
        // Without it, thinking arrives without its text. A CLI that doesn't know the setting ignores it, while an unknown
        // option such as --thinking-display would keep it from starting.
        var overrides: [String: JSON] = ["showThinkingSummaries": .bool(true)]
        if !permissions.isEmpty { overrides["permissions"] = .object(permissions) }
        arguments += ["--settings", JSON.object(overrides).compact]
        return arguments
    }
}

nonisolated struct ClaudeCodeProject: Equatable, Sendable {
    /// initialize の appendSystemPrompt に入れる文字列。作業先の CLAUDE.md と .claude/CLAUDE.md がどちらもなければ nil。
    var instructions: String? = nil
    /// 作業先の permissions.deny と permissions.ask から取り出した規則。--settings で渡す。
    var deny: [String] = []
    var ask: [String] = []
    /// 作業先にあって、制限の規則のほかは適用しない設定ファイルの相対パス。
    var ignoredFiles: [String] = []
    /// JSON として読めず、制限の規則も取り出せなかった設定ファイルの相対パス。
    var unreadableFiles: [String] = []

    private static let sizeLimit = 1 << 20
    private static let pathTools: Set<String> = ["Read", "Edit", "Write", "MultiEdit", "NotebookEdit"]

    static func load(in worktree: URL) -> Self {
        var project = Self()
        let root = worktree.resolvingSymlinksInPath().standardizedFileURL.path
        let manager = FileManager.default
        let instructions = ["CLAUDE.md", ".claude/CLAUDE.md"].compactMap { name -> String? in
            let file = worktree.appendingPathComponent(name)
            guard let text = readInstructions(file, root: root) else { return nil }
            return "Contents of \(file.path) (project instructions, checked into the codebase):\n\n\(text)"
        }
        if !instructions.isEmpty { project.instructions = instructions.joined(separator: "\n\n") }
        for name in [".claude/settings.json", ".claude/settings.local.json", ".mcp.json"] {
            let path = worktree.appendingPathComponent(name).path
            guard (try? manager.attributesOfItem(atPath: path)) != nil else { continue }
            project.ignoredFiles.append(name)
            guard name != ".mcp.json" else { continue }
            guard let settings = readJSON(path) else {
                project.unreadableFiles.append(name)
                continue
            }
            let permissions = settings["permissions"]
            for rule in rules(permissions["deny"], root: root) where !project.deny.contains(rule) { project.deny.append(rule) }
            for rule in rules(permissions["ask"], root: root) where !project.ask.contains(rule) { project.ask.append(rule) }
        }
        return project
    }

    private static func readInstructions(_ file: URL, root: String) -> String? {
        let real = file.resolvingSymlinksInPath().standardizedFileURL.path
        // CLAUDE.md を AGENTS.md へのリンクにする使い方は残し、作業先の外のファイルはモデルに送らない。
        guard real.hasPrefix(root + "/"),
              let attributes = try? FileManager.default.attributesOfItem(atPath: real),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? Int, size <= sizeLimit,
              let data = FileManager.default.contents(atPath: real) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func readJSON(_ path: String) -> JSON? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: URL(fileURLWithPath: path).resolvingSymlinksInPath().path),
              let size = attributes[.size] as? Int, size <= sizeLimit,
              let data = FileManager.default.contents(atPath: path),
              String(data: data, encoding: .utf8) != nil else { return nil }
        return try? JSONDecoder().decode(JSON.self, from: data)
    }

    private static func rules(_ list: JSON, root: String) -> [String] {
        (list.elements ?? []).compactMap(\.text).map { rule in
            // --settings の規則は "/" で始まる型を一時ファイルのフォルダから解決するので、作業先の絶対パスにする。
            guard let open = rule.firstIndex(of: "("), rule.hasSuffix(")"),
                  pathTools.contains(String(rule[..<open])) else { return rule }
            let pattern = rule[rule.index(after: open)..<rule.index(before: rule.endIndex)]
            guard pattern.hasPrefix("/"), !pattern.hasPrefix("//") else { return rule }
            return "\(rule[..<open])(/\(root)\(pattern))"
        }
    }
}

/// stdout の 1 行。会話を切るのは、JSON でない行と、必須項目が欠けた制御メッセージだけ。
nonisolated enum ClaudeCodeMessage {
    case response(id: String, result: Result<JSON, ClaudeCodeFailure>)
    case request(id: String, request: JSON)
    case cancel(id: String)
    case initialized(cwd: String?, sessionID: String?, permissionMode: String?)
    case permissionMode(String)
    case hook(id: String, started: Bool)
    case stream(JSON)
    case assistant(JSON)
    /// The whole line, because what the CLI decided about each tool is outside the message.
    case toolResults(JSON)
    case result(JSON)
    case ignored

    init(_ data: Data) throws {
        guard let message = try? JSONDecoder().decode(JSON.self, from: data) else { throw ClaudeCodeFailure.malformed }
        let mainThread = message["parent_tool_use_id"] == .null
        switch message["type"].text {
        case "control_response":
            let response = message["response"]
            guard let id = response["request_id"].text else { throw ClaudeCodeFailure.malformed }
            switch response["subtype"].text {
            case "success": self = .response(id: id, result: .success(response["response"]))
            case "error":
                let reason = response["error"].text ?? "Claude Code rejected the request."
                self = .response(id: id, result: .failure(ClaudeCodeFailure(reason, code: response["error_code"].text)))
            default: throw ClaudeCodeFailure.malformed
            }
        case "control_request":
            guard let id = message["request_id"].text, message["request"]["subtype"].text != nil else {
                throw ClaudeCodeFailure.malformed
            }
            self = .request(id: id, request: message["request"])
        case "control_cancel_request":
            guard let id = message["request_id"].text else { throw ClaudeCodeFailure.malformed }
            self = .cancel(id: id)
        case "system":
            switch message["subtype"].text {
            case "init":
                self = .initialized(cwd: message["cwd"].text, sessionID: message["session_id"].text,
                                    permissionMode: message["permissionMode"].text)
            case "status":
                guard let mode = message["permissionMode"].text else { self = .ignored; return }
                self = .permissionMode(mode)
            case "hook_started", "hook_response":
                guard let id = message["hook_id"].text else { self = .ignored; return }
                self = .hook(id: id, started: message["subtype"].text == "hook_started")
            default: self = .ignored
            }
        case "stream_event" where mainThread: self = .stream(message["event"])
        case "assistant" where mainThread && message["message"]["model"].text != "<synthetic>":
            self = .assistant(message["message"])
        case "user" where mainThread: self = .toolResults(message)
        case "result": self = .result(message)
        default: self = .ignored
        }
    }

    static func completion(_ result: JSON, interrupted: Bool) -> (status: String, error: String?) {
        let subtype = result["subtype"].text ?? ""
        if subtype == "success" && result["is_error"] != .bool(true) { return ("completed", nil) }
        if subtype == "error_during_execution" && interrupted { return ("interrupted", nil) }
        let errors = (result["errors"].elements ?? []).compactMap(\.text)
        let reason = [result["result"].text, errors.isEmpty ? nil : errors.joined(separator: "\n"), subtype]
            .compactMap { $0 }.first { !$0.isEmpty }
        return ("failed", reason)
    }
}

/// Matches streamed text and thinking with the complete blocks that follow, and tool calls with their results.
nonisolated struct ClaudeBlocks {
    enum Output: Equatable {
        case text(String, final: Bool)
        /// All of the thinking so far, also when it isn't final.
        case thinking(String, final: Bool)
        case tool(ToolCall)
    }

    private var message: String?
    /// The streamed blocks of each message whose complete block hasn't arrived.
    private var waiting: [String: [(item: String, type: String)]] = [:]
    private var thinking: [String: String] = [:]
    /// The calls that wait for their results.
    private var calls: [String: ToolCall] = [:]
    private var extra = 0

    mutating func stream(_ event: JSON) -> (item: String, output: Output)? {
        guard let kind = event["type"].text else { return nil }
        if kind == "message_start" { message = event["message"]["id"].text }
        guard let message, case .integer(let index) = event["index"] else { return nil }
        let item = "\(message):\(index)"
        switch kind {
        case "content_block_start":
            guard let type = event["content_block"]["type"].text, ["text", "thinking"].contains(type) else { return nil }
            waiting[message, default: []].append((item, type))
        case "content_block_delta":
            let delta = event["delta"]
            if delta["type"].text == "text_delta", let text = delta["text"].text { return (item, .text(text, final: false)) }
            guard delta["type"].text == "thinking_delta", let added = delta["thinking"].text else { return nil }
            thinking[item, default: ""] += added
            let text = Self.trimmed(thinking[item])
            return text.isEmpty ? nil : (item, .thinking(text, final: false))
        default: break
        }
        return nil
    }

    mutating func assistant(_ message: JSON, worktree: URL?) -> [(item: String, output: Output)] {
        guard let id = message["id"].text else { return [] }
        return (message["content"].elements ?? []).compactMap { block in
            switch block["type"].text {
            case "text":
                guard let text = block["text"].text else { return nil }
                return (streamedItem("text", of: id) ?? newItem(of: id), .text(text, final: true))
            case "thinking":
                let streamed = streamedItem("thinking", of: id)
                let text = [block["thinking"].text, streamed.flatMap { thinking.removeValue(forKey: $0) }]
                    .map(Self.trimmed).first { !$0.isEmpty }
                guard let text else { return nil }
                return (streamed ?? newItem(of: id), .thinking(text, final: true))
            case "tool_use":
                guard let use = block["id"].text, let name = block["name"].text else { return nil }
                let call = ToolCall(name: name, arguments: block["input"], worktree: worktree)
                calls[use] = call
                return (use, .tool(call))
            default: return nil
            }
        }
    }

    /// The calls that a "user" line ends. declined holds the calls the user declined.
    mutating func results(_ line: JSON, declined: Set<String>) -> [(item: String, output: Output)] {
        let rejected = (line["tool_result_meta"].elements ?? [])
            .filter { $0["permission_decision"]["decision"].text == "reject" }.compactMap { $0["id"].text }
        return (line["message"]["content"].elements ?? []).compactMap { block in
            guard block["type"].text == "tool_result", let use = block["tool_use_id"].text,
                  var call = calls.removeValue(forKey: use) else { return nil }
            if declined.contains(use) || rejected.contains(use) {
                call.status = .declined
            } else {
                call.status = block["is_error"] == .bool(true) ? .failed : .finished
            }
            call.result = ToolText(endOf: ToolCall.resultText(block["content"]))
            return (use, .tool(call))
        }
    }

    mutating func reset() {
        message = nil
        waiting.removeAll()
        thinking.removeAll()
        calls.removeAll()
    }

    private mutating func streamedItem(_ type: String, of message: String) -> String? {
        guard let index = waiting[message]?.firstIndex(where: { $0.type == type }) else { return nil }
        return waiting[message]?.remove(at: index).item
    }

    private mutating func newItem(of message: String) -> String {
        extra += 1
        return "\(message):final-\(extra)"
    }

    private static func trimmed(_ text: String?) -> String {
        text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
