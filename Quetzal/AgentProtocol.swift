import Foundation

nonisolated enum JSON: Codable, Equatable, Sendable {
    case object([String: Self]), array([Self]), string(String), integer(Int64), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let bool = try? value.decode(Bool.self) { self = .bool(bool) }
        else if let integer = try? value.decode(Int64.self) { self = .integer(integer) }
        else if let number = try? value.decode(Double.self) { self = .number(number) }
        else if let string = try? value.decode(String.self) { self = .string(string) }
        else if let array = try? value.decode([Self].self) { self = .array(array) }
        else { self = .object(try value.decode([String: Self].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .object(let object): try value.encode(object)
        case .array(let array): try value.encode(array)
        case .string(let string): try value.encode(string)
        case .integer(let integer): try value.encode(integer)
        case .number(let number): try value.encode(number)
        case .bool(let bool): try value.encode(bool)
        case .null: try value.encodeNil()
        }
    }

    var fields: [String: Self]? { if case .object(let value) = self { value } else { nil } }
    var elements: [Self]? { if case .array(let value) = self { value } else { nil } }
    var text: String? { if case .string(let value) = self { value } else { nil } }
    subscript(key: String) -> Self { fields?[key] ?? .null }

    var formatted: String { encoded([.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) }
    /// On one line.
    var compact: String { encoded([.sortedKeys, .withoutEscapingSlashes]) }

    private func encoded(_ formatting: JSONEncoder.OutputFormatting) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = formatting
        return (try? String(decoding: encoder.encode(self), as: UTF8.self)) ?? ""
    }
}

nonisolated struct CodexFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let malformed = Self("Codex sent an invalid message.")
    static let disconnected = Self("The Codex connection closed.")
}

nonisolated enum RequestID: Hashable, Sendable {
    case integer(Int64), string(String)

    init?(_ json: JSON) {
        switch json {
        case .integer(let id): self = .integer(id)
        case .string(let id): self = .string(id)
        default: return nil
        }
    }

    var json: JSON {
        switch self {
        case .integer(let id): .integer(id)
        case .string(let id): .string(id)
        }
    }
}

nonisolated struct ItemKey: Hashable, Sendable {
    let thread: String
    let turn: String
    let item: String
}

nonisolated struct FileChange: Equatable, Sendable {
    let path: String
    let operation: String
    let destination: String?

    init?(path: String?, kind: JSON) {
        guard let path, !path.isEmpty, let type = kind["type"].text,
              ["add", "delete", "update"].contains(type) else { return nil }
        self.path = path
        operation = type
        destination = kind["move_path"].text
    }

    var label: String { operation.capitalized }
    var paths: String { path + (destination.map { " → \($0)" } ?? "") }
    var summary: String { "\(label): \(paths)" }
}

/// A field of a tool request that no other line of the card shows, as the CLI sent it.
nonisolated struct ApprovalField: Equatable, Sendable {
    let name: String
    let value: String
    /// Whether value has several lines or more than 200 characters.
    let isLong: Bool

    init(_ key: String, _ json: JSON) {
        // Anything else in a name could make it look like another field.
        let isPlain = !key.isEmpty && key.unicodeScalars.allSatisfy { scalar in
            switch scalar {
            case "a"..."z", "A"..."Z", "0"..."9", "_", "-", ".": true
            default: false
            }
        }
        name = isPlain ? key : "\"" + key.unicodeScalars.map { $0.escaped(asASCII: true) }.joined() + "\""
        value = Self.text(of: json)
        isLong = value.contains(where: \.isNewline) || value.prefix(201).count > 200
    }

    /// Text as it is, and everything else as JSON. Text that is blank or reads as JSON is quoted to tell "true" from true.
    private static func text(of json: JSON) -> String {
        guard let text = json.text else { return json.compact }
        if text.allSatisfy(\.isWhitespace) { return json.compact }
        let readsAsJSON = text.utf8.count <= 200 && !text.contains(where: \.isNewline)
            && (try? JSONDecoder().decode(JSON.self, from: Data(text.utf8))) != nil
        return readsAsJSON ? json.compact : text
    }

    /// The name and the value. Further lines of the value are indented, so that they can't look like another field.
    var line: String {
        guard value.contains(where: \.isNewline) else { return "\(name): \(value)" }
        var line = "\(name):\n    "
        for character in value {
            line.append(character)
            if character.isNewline { line += "    " }
        }
        return line
    }

    /// Short fields first, each part sorted by name.
    static func list(_ fields: [String: JSON]) -> [Self] {
        let sorted = fields.sorted { $0.key < $1.key }.map { Self($0.key, $0.value) }
        return sorted.filter { !$0.isLong } + sorted.filter(\.isLong)
    }
}

nonisolated struct ApprovalRequest: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case command = "item/commandExecution/requestApproval"
        case file = "item/fileChange/requestApproval"
        case permissions = "item/permissions/requestApproval"
        case legacyCommand = "execCommandApproval"
        case legacyFile = "applyPatchApproval"
        case tool = "can_use_tool"
    }

    let id: RequestID
    let kind: Kind
    let key: ItemKey
    let params: JSON
    var changes: [FileChange] = []

    var title: String {
        switch kind {
        case .command:
            switch params["kind"].text ?? "command" {
            case "command": return "Run command"
            case "writeStdin": return "Send input to terminal"
            default: return "Unknown command operation"
            }
        case .legacyCommand: return "Run command"
        case .file, .legacyFile: return "Change files"
        case .permissions: return "Grant permissions for this turn"
        case .tool:
            switch toolName {
            case "Bash": return "Run command"
            case "Write", "Edit", "MultiEdit", "NotebookEdit": return "Change files"
            default: return "Use \(toolName)"
            }
        }
    }

    private var toolName: String { params["tool_name"].text ?? "" }

    private var command: String? {
        if kind == .legacyCommand { return params["command"].elements?.map(\.formatted).joined(separator: " ") }
        return params["command"].text
    }

    private var connection: String? {
        let network = params["networkApprovalContext"]
        guard let host = network["host"].text, !host.isEmpty,
              let scheme = network["protocol"].text, !scheme.isEmpty else { return nil }
        return "\(scheme)://\(host)"
    }

    var details: [String] {
        let tool = kind == .tool ? toolContents : nil
        let lines = (tool?.lines ?? contents).map { name, text in name.map { "\($0): \(text)" } ?? text }
        return lines + (tool?.fields ?? []).map(\.line)
    }

    /// What the card shows, in order. A name is worded by Quetzal or is the name of a field, and text without one can be from
    /// the CLI.
    var contents: [(name: String?, text: String)] {
        if kind == .tool {
            let (lines, fields) = toolContents
            return lines + fields.map { ($0.name, $0.value) }
        }
        var rows: [(name: String?, text: String)] = []
        if let command, !command.isEmpty { rows.append((nil, command)) }
        if let cwd = params["cwd"].text { rows.append(("Working directory", cwd)) }
        if let connection { rows.append(("Connection", connection)) }
        if kind == .permissions { rows.append((nil, params["permissions"].formatted)) }
        if kind == .file || kind == .legacyFile {
            rows += changes.isEmpty ? [(nil, "File targets unavailable")] : changes.map { ($0.label, $0.paths) }
            if let root = params["grantRoot"].text { rows.append(("Write access for this session", root)) }
        }
        if let reason = params["reason"].text { rows.append((nil, reason)) }
        return rows
    }

    /// Everything in a tool request. lines are what Quetzal picks out, and fields are the rest of the request.
    var toolContents: (lines: [(name: String?, text: String)], fields: [ApprovalField]) {
        var request = params.fields ?? [:], input = params["input"].fields ?? [:]
        if !input.isEmpty { request["input"] = nil }
        var lines: [(name: String?, text: String)] = []
        /// The text of a field for a line that shows all of it. Blank text can't be seen there, so its field stays listed.
        func take(_ key: String, from fields: inout [String: JSON]) -> String? {
            guard let text = fields[key]?.text else { return nil }
            if !text.allSatisfy(\.isWhitespace) { fields[key] = nil }
            return text
        }
        switch toolName {
        case "Bash":
            if let command = take("command", from: &input) { lines.append((nil, command)) }
            if let description = take("description", from: &input) { lines.append((nil, description)) }
        case "Write", "Edit", "MultiEdit", "NotebookEdit":
            if let path = take("file_path", from: &input) ?? take("notebook_path", from: &input) { lines.append((nil, path)) }
        case "Skill":
            if let skill = take("skill", from: &input) { lines.append(("Skill", skill)) }
            if let args = take("args", from: &input) { lines.append(("Arguments", args)) }
            lines.append((nil, "Skills can let Claude use other tools without asking for the rest of this session. Allow only skills you installed yourself."))
        default:
            lines.append((nil, params["input"].formatted))
            input = [:]
            request["input"] = nil
        }
        if let reason = take("decision_reason", from: &request) { lines.append((nil, reason)) }
        if let path = take("blocked_path", from: &request) { lines.append(("Blocked path", path)) }
        if title == "Use \(toolName)" { _ = take("tool_name", from: &request) }
        return (lines, ApprovalField.list(input) + ApprovalField.list(request))
    }

    var canAllow: Bool {
        switch kind {
        case .command:
            let known = ["command", "writeStdin"].contains(params["kind"].text ?? "command")
            let network = params["networkApprovalContext"]
            return known && (network == .null || connection != nil) && (hasCommand || connection != nil)
        case .legacyCommand: return hasCommand
        case .file, .legacyFile: return !changes.isEmpty
        case .permissions: return params["permissions"].fields?.isEmpty == false
        case .tool: return !toolName.isEmpty && params["input"].fields != nil
        }
    }

    private var hasCommand: Bool {
        command?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    func result(allow: Bool) throws -> JSON {
        guard !allow || canAllow else { throw CodexFailure("Approval details are unavailable.") }
        switch kind {
        case .command, .file: return .object(["decision": .string(allow ? "accept" : "decline")])
        case .permissions:
            return .object(["permissions": allow ? params["permissions"] : .object([:]), "scope": .string("turn")])
        case .legacyCommand, .legacyFile:
            let denied: JSON = .object(["denied": .object(["rejection": .string("Declined by user")])])
            return .object(["decision": allow ? .string("approved") : denied])
        case .tool:
            let toolUse = params["tool_use_id"]
            if allow { return .object(["behavior": .string("allow"), "updatedInput": params["input"], "toolUseID": toolUse]) }
            return .object(["behavior": .string("deny"), "message": .string("The user declined this tool use."), "toolUseID": toolUse])
        }
    }
}

/// One entry of a conversation read back from a CLI.
nonisolated enum HistoryEntry: Equatable, Sendable {
    case user(String)
    case agent(String)
    /// A failed or interrupted request, worded as in a live conversation.
    case status(String)
}

nonisolated protocol AgentClient: Actor {
    nonisolated var events: AsyncThrowingStream<AgentEvent, Error> { get }
    /// 会話を開き、その ID（Codex は thread ID、Claude Code は session ID）を返す。
    func start(worktree: URL, settings: ModelSettings) async throws -> String
    /// Opens a saved conversation in worktree and returns its ID. Fails when the CLI opens it elsewhere.
    func resume(threadID: String, worktree: URL, settings: ModelSettings) async throws -> String
    /// 依頼を 1 件送り、その依頼の ID を返す。
    func startTurn(threadID: String, text: String, settings: ModelSettings) async throws -> String
    /// Changes the permission mode of the open session. The mode in effect arrives as a permissionMode event.
    func setPermissionMode(_ mode: String) async throws
    func interrupt(threadID: String, turnID: String) async throws
    func answer(_ request: ApprovalRequest, allow: Bool) async throws
    func close() async
}

nonisolated enum AgentEvent: Sendable {
    case started(thread: String, turn: String)
    case completed(thread: String, turn: String, status: String, error: String?)
    case message(ItemKey, text: String, final: Bool)
    /// The whole thinking of an item so far. Replaces what was sent for the same key.
    case thinking(ItemKey, text: String, final: Bool)
    /// The current state of a tool call. Replaces what was sent for the same key.
    case tool(ItemKey, ToolCall)
    case approval(ApprovalRequest)
    case resolved(thread: String, id: RequestID)
    case changes(ItemKey, [FileChange])
    case error(thread: String, turn: String, message: String, retrying: Bool)
    /// The permission mode the CLI reported.
    case permissionMode(String)

    static func notification(_ method: String, _ p: JSON) throws -> Self? {
        let supported = ["turn/started", "turn/completed", "item/started", "item/completed",
                         "item/agentMessage/delta", "item/fileChange/patchUpdated", "error", "serverRequest/resolved"]
        guard supported.contains(method) else { return nil }
        guard let thread = p["threadId"].text else { throw CodexFailure.malformed }
        if method == "serverRequest/resolved" {
            guard let id = RequestID(p["requestId"]) else { throw CodexFailure.malformed }
            return .resolved(thread: thread, id: id)
        }
        if method.hasPrefix("turn/") {
            guard let turn = p["turn"]["id"].text else { throw CodexFailure.malformed }
            if method == "turn/started" { return .started(thread: thread, turn: turn) }
            guard let status = p["turn"]["status"].text,
                  ["completed", "failed", "interrupted"].contains(status) else { throw CodexFailure.malformed }
            return .completed(thread: thread, turn: turn, status: status, error: p["turn"]["error"]["message"].text)
        }
        guard let turn = p["turnId"].text else { throw CodexFailure.malformed }
        if method == "error" {
            guard let message = p["error"]["message"].text else { throw CodexFailure.malformed }
            return .error(thread: thread, turn: turn, message: message, retrying: p["willRetry"] == .bool(true))
        }
        let item = p["item"]
        guard let id = p["itemId"].text ?? item["id"].text else { throw CodexFailure.malformed }
        let key = ItemKey(thread: thread, turn: turn, item: id)
        switch method {
        case "item/agentMessage/delta":
            guard let text = p["delta"].text else { throw CodexFailure.malformed }
            return .message(key, text: text, final: false)
        case "item/completed" where item["type"].text == "agentMessage":
            guard let text = item["text"].text else { throw CodexFailure.malformed }
            return .message(key, text: text, final: true)
        case "item/started" where item["type"].text == "fileChange", "item/fileChange/patchUpdated":
            let entries = (method == "item/started" ? item : p)["changes"].elements ?? []
            let changes = entries.compactMap { FileChange(path: $0["path"].text, kind: $0["kind"]) }
            return .changes(key, changes.count == entries.count ? changes : [])
        default: return nil
        }
    }
}
