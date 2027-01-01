import Foundation

actor CodexClient {
    nonisolated let events: AsyncThrowingStream<AgentEvent, Error>
    private let stream: AsyncThrowingStream<AgentEvent, Error>.Continuation
    private let executable: URL
    private let environment: [String: String]
    private let writer = DispatchQueue(label: "Quetzal.Codex.stdin")
    private var input: FileHandle?
    private var process: (child: Process, exit: AsyncStream<Void>)?
    private var reader: Task<Void, Never>?
    private var shutdown: Task<Void, Never>?
    private var finished = false
    private var nextID: Int64 = 0
    private var pending: [RequestID: CheckedContinuation<JSON, Error>] = [:]
    private var approvals: [RequestID: ApprovalRequest] = [:]
    private var fileChanges: [ItemKey: [FileChange]] = [:]
    private var activity = CodexActivity()
    private var worktree: URL?
    /// The config/read request that hasn't been answered.
    private var configRequest: RequestID?
    /// The first turn, while it waits for the answer to configRequest.
    private var configWaiter: CheckedContinuation<Void, Never>?
    private var waitedForConfig = false
    /// Whether the user's configuration says nothing about reasoning summaries. Codex then sends none.
    private var asksForSummaries = false
    private var turns: [String: String] = [:]
    private var terminalTurns: Set<String> = []

    init(executable: URL, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.executable = executable
        self.environment = environment
        (events, stream) = AsyncThrowingStream.makeStream()
    }

    nonisolated static func findExecutable() -> URL? { ChildProcess.find("codex") }

    nonisolated static func isExecutable(_ url: URL) -> Bool { ChildProcess.isExecutable(url) }

    func start(worktree: URL, settings: ModelSettings) async throws -> String {
        try await open(worktree, method: "thread/start", params: threadParams(worktree, settings))
    }

    /// Opens a saved thread in worktree and returns its ID. Fails when Codex opens it in another folder.
    func resume(threadID: String, worktree: URL, settings: ModelSettings) async throws -> String {
        var params = threadParams(worktree, settings)
        params["threadId"] = .string(threadID)
        params["excludeTurns"] = .bool(true)
        return try await open(worktree, method: "thread/resume", params: params)
    }

    /// Starts app-server only to read a saved thread's turns, then stops it.
    func readHistory(threadID: String, worktree: URL) async throws -> [HistoryEntry] {
        guard process == nil, !finished else { throw CodexFailure.disconnected }
        let timeout = Task {
            try await Task.sleep(for: .seconds(20))
            finish(CodexFailure("Codex did not finish reading the history."))
        }
        defer { timeout.cancel() }
        do {
            try await handshake(at: worktree)
            let result = try await request("thread/read", ["threadId": .string(threadID), "includeTurns": .bool(true)])
            let history = try Self.history(result["thread"])
            await close()
            return history
        } catch {
            await close()
            throw error
        }
    }

    private nonisolated static func history(_ thread: JSON) throws -> [HistoryEntry] {
        guard let turns = thread["turns"].elements else { throw CodexFailure.malformed }
        var entries: [HistoryEntry] = []
        for turn in turns {
            for item in turn["items"].elements ?? [] {
                switch item["type"].text {
                case "userMessage":
                    let text = (item["content"].elements ?? []).filter { $0["type"].text == "text" }
                        .compactMap { $0["text"].text }.joined(separator: "\n")
                    if !text.isEmpty { entries.append(.user(text)) }
                case "agentMessage":
                    if let text = item["text"].text, !text.isEmpty { entries.append(.agent(text)) }
                default: break
                }
            }
            switch turn["status"].text {
            case "failed": entries.append(.status(turn["error"]["message"].text ?? "Turn failed."))
            case "interrupted": entries.append(.status("Turn interrupted."))
            default: break
            }
        }
        return entries
    }

    private func threadParams(_ worktree: URL, _ settings: ModelSettings) -> [String: JSON] {
        var params = ["cwd": JSON.string(worktree.path)]
        params["model"] = settings.model.map(JSON.string)
        if let effort = settings.effort {
            params["config"] = .object(["model_reasoning_effort": .string(effort)])
        }
        return params
    }

    private func open(_ worktree: URL, method: String, params: [String: JSON]) async throws -> String {
        guard process == nil, !finished else { throw CodexFailure.disconnected }
        self.worktree = worktree
        let timeout = Task {
            try await Task.sleep(for: .seconds(20))
            finish(CodexFailure("Codex did not finish starting. Check the executable and try again."))
        }
        defer { timeout.cancel() }
        do {
            try await handshake(at: worktree)
            let result = try await request(method, params)
            guard let path = result["cwd"].text, let thread = result["thread"]["id"].text,
                  URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                    == worktree.resolvingSymlinksInPath().standardizedFileURL.path else {
                throw CodexFailure("Codex did not open the selected folder.")
            }
            readConfig(for: worktree)
            return thread
        } catch {
            finish(error)
            throw error
        }
    }

    /// Asks for the user's configuration without waiting for it, so that it can't keep a conversation from opening.
    private func readConfig(for worktree: URL) {
        nextID += 1
        let id = RequestID.integer(nextID)
        configRequest = id
        enqueue(.object(["id": id.json, "method": .string("config/read"),
                         "params": .object(["cwd": .string(worktree.path)])])) { _ in }
    }

    /// An error, or a reply without a configuration, leaves the summaries to Codex.
    private func configArrived(_ reply: JSON) {
        configRequest = nil
        if let config = reply["result"]["config"].fields {
            asksForSummaries = config["model_reasoning_summary"] ?? .null == .null
        }
        resumeConfigWaiter()
    }

    private func resumeConfigWaiter() {
        configWaiter?.resume()
        configWaiter = nil
    }

    /// Waits once, for at most a second. A later answer still counts for the turns after it.
    private func waitForConfig() async {
        guard configRequest != nil, !waitedForConfig else { return }
        waitedForConfig = true
        let timer = Task {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            resumeConfigWaiter()
        }
        await withCheckedContinuation { configWaiter = $0 }
        timer.cancel()
    }

    private func handshake(at worktree: URL) async throws {
        try launch(at: worktree)
        _ = try await request("initialize", ["clientInfo": .object([
            "name": .string("quetzal"), "version": .string("1.0")
        ])])
        try await write(.object(["method": .string("initialized")]))
    }

    private func launch(at folder: URL) throws {
        let child = Process()
        child.executableURL = executable
        child.arguments = ["app-server", "--stdio"]
        child.currentDirectoryURL = folder
        var env = environment
        env["PATH"] = ([executable.deletingLastPathComponent().path] + (env["PATH"] ?? "").split(separator: ":").map(String.init)).joined(separator: ":")
        child.environment = env
        let stdin = Pipe(), stdout = Pipe()
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        let handle = stdin.fileHandleForWriting
        guard fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw CodexFailure("Cannot open Codex input.") }
        let (exit, termination) = AsyncStream<Void>.makeStream()
        child.terminationHandler = { _ in termination.finish() }
        try child.run()
        process = (child, exit)
        input = handle
        let output = stdout.fileHandleForReading
        let readQueue = DispatchQueue(label: "Quetzal.Codex.stdout", qos: .userInitiated)
        reader = Task.detached { [weak self] in
            defer { try? output.close() }
            var buffer = Data()
            while !Task.isCancelled, let chunk = await ChildProcess.readChunk(output, child: child, queue: readQueue) {
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    guard let self, await self.receive(line) else { return }
                }
            }
            await self?.finish(buffer.isEmpty ? CodexFailure.disconnected : CodexFailure.malformed)
        }
    }

    func startTurn(threadID: String, text: String, settings: ModelSettings) async throws -> String {
        var params: [String: JSON] = ["threadId": .string(threadID), "input": .array([
            .object(["type": .string("text"), "text": .string(text)])
        ])]
        params["model"] = settings.model.map(JSON.string)
        params["effort"] = settings.effort.map(JSON.string)
        await waitForConfig()
        // The setting would override the user's for later turns too, so it is sent only when there is none.
        if asksForSummaries { params["summary"] = .string("auto") }
        let result = try await request("turn/start", params)
        guard let turn = result["turn"]["id"].text else {
            finish(CodexFailure.malformed)
            throw CodexFailure.malformed
        }
        if !terminalTurns.contains(turn) { turns[threadID] = turn }
        return turn
    }

    func setPermissionMode(_ mode: String) async throws {
        throw CodexFailure("Codex has no permission modes.")
    }

    func interrupt(threadID: String, turnID: String) async throws {
        _ = try await request("turn/interrupt", ["threadId": .string(threadID), "turnId": .string(turnID)])
    }

    func answer(_ request: ApprovalRequest, allow: Bool) async throws {
        guard let current = approvals[request.id], current.key == request.key else { throw CodexFailure("The request has ended.") }
        guard !allow || current == request else { throw CodexFailure("Approval details changed. Review the updated request.") }
        let result = try current.result(allow: allow)
        approvals.removeValue(forKey: current.id)
        try await write(.object(["id": current.id.json, "result": result]))
    }

    private func request(_ method: String, _ params: [String: JSON]) async throws -> JSON {
        guard !finished else { throw CodexFailure.disconnected }
        nextID += 1
        let id = RequestID.integer(nextID)
        let message: JSON = .object(["id": id.json, "method": .string(method), "params": .object(params)])
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            enqueue(message) { _ in }
        }
    }

    private func write(_ message: JSON) async throws {
        try await withCheckedThrowingContinuation { continuation in
            enqueue(message) { continuation.resume(with: $0) }
        }
    }

    private func enqueue(_ message: JSON, completion: @escaping @Sendable (Result<Void, Error>) -> Void) {
        guard let input, !finished else {
            completion(.failure(CodexFailure.disconnected))
            return
        }
        writer.async {
            do {
                var data = try JSONEncoder().encode(message)
                data.append(10)
                try input.write(contentsOf: data)
                completion(.success(()))
            } catch {
                Task { await self.finish(CodexFailure.disconnected) }
                completion(.failure(CodexFailure.disconnected))
            }
        }
    }

    private func receive(_ data: Data) async -> Bool {
        guard !finished else { return false }
        do {
            let message = try JSONDecoder().decode(JSON.self, from: data)
            let id = RequestID(message["id"])
            if let method = message["method"].text {
                if message.fields?["id"] != nil {
                    guard let id else { throw CodexFailure.malformed }
                    try await serverRequest(method, id: id, params: message["params"])
                } else {
                    if let event = try AgentEvent.notification(method, message["params"]) { publish(event) }
                    for event in activity.events(method, message["params"], worktree: worktree) { publish(event) }
                }
            } else if let id, id == configRequest {
                configArrived(message)
            } else {
                guard let id, let response = pending[id] else { throw CodexFailure.malformed }
                if let error = message["error"]["message"].text {
                    pending.removeValue(forKey: id)
                    response.resume(throwing: CodexFailure(error))
                } else if let result = message.fields?["result"] {
                    pending.removeValue(forKey: id)
                    response.resume(returning: result)
                } else { throw CodexFailure.malformed }
            }
            return true
        } catch {
            finish(CodexFailure.malformed)
            return false
        }
    }

    private func serverRequest(_ method: String, id: RequestID, params: JSON) async throws {
        guard let kind = ApprovalRequest.Kind(rawValue: method) else {
            if method == "mcpServer/elicitation/request" {
                try await write(.object(["id": id.json, "result": .object(["action": .string("cancel")])]))
            } else {
                try await write(.object(["id": id.json, "error": .object([
                    "code": .integer(-32601), "message": .string("Method not found")
                ])]))
            }
            return
        }
        guard let thread = params["threadId"].text ?? params["conversationId"].text,
              let item = params["itemId"].text ?? params["callId"].text else { throw CodexFailure.malformed }
        let key = ItemKey(thread: thread, turn: params["turnId"].text ?? turns[thread] ?? "", item: item)
        guard !terminalTurns.contains(key.turn) else { return }
        var approval = ApprovalRequest(id: id, kind: kind, key: key, params: params)
        if kind == .legacyFile, let files = params["fileChanges"].fields {
            let changes = files.keys.sorted().compactMap { FileChange(path: $0, kind: files[$0] ?? .null) }
            approval.changes = changes.count == files.count ? changes : []
        } else { approval.changes = fileChanges[key] ?? [] }
        approvals[id] = approval
        stream.yield(.approval(approval))
    }

    private func publish(_ event: AgentEvent) {
        switch event {
        case let .started(thread, turn):
            if !terminalTurns.contains(turn) { turns[thread] = turn }
        case let .completed(thread, turn, _, _):
            terminalTurns.insert(turn)
            if turns[thread] == turn { turns.removeValue(forKey: thread) }
            approvals = approvals.filter { $0.value.key.thread != thread || $0.value.key.turn != turn && $0.value.key.turn != "" }
            fileChanges = fileChanges.filter { $0.key.thread != thread || $0.key.turn != turn }
        case let .resolved(thread, id):
            if approvals[id]?.key.thread == thread { approvals.removeValue(forKey: id) }
        case let .changes(key, changes):
            guard !terminalTurns.contains(key.turn) else { return }
            fileChanges[key] = changes
            for id in approvals.keys where approvals[id]?.key == key && approvals[id]?.kind == .file {
                approvals[id]?.changes = changes
                if let updated = approvals[id] { stream.yield(.approval(updated)) }
            }
        default: break
        }
        stream.yield(event)
    }

    private func finish(_ error: Error?) {
        guard !finished else { return }
        finished = true
        reader?.cancel()
        reader = nil
        let reason = error ?? CodexFailure.disconnected
        for waiter in pending.values { waiter.resume(throwing: reason) }
        pending.removeAll()
        approvals.removeAll()
        fileChanges.removeAll()
        activity.reset()
        configRequest = nil
        resumeConfigWaiter()
        if let error { stream.finish(throwing: error) } else { stream.finish() }
        if let input {
            writer.async { try? input.close() }
            self.input = nil
        }
        guard let (child, exit) = process else { return }
        process = nil
        shutdown = Task.detached {
            if child.isRunning { child.terminate() }
            let escalation = Task {
                try await Task.sleep(for: .milliseconds(500))
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            }
            for await _ in exit {}
            escalation.cancel()
        }
    }

    func close() async {
        finish(nil)
        await shutdown?.value
    }
}

extension CodexClient: AgentClient {}
