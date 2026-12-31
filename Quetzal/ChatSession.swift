import Foundation
import Observation

@MainActor @Observable
final class ChatSession {
    typealias Connect = (_ executable: URL, _ project: ClaudeCodeProject?) -> any AgentClient
    typealias ReadHistory = (_ provider: Provider, _ cliSessionID: String, _ worktree: URL) async throws -> [HistoryEntry]
    typealias MakeCommandConnection = @MainActor (_ script: String) -> any TerminalConnection

    enum Phase: Equatable {
        case setup, connecting, ready, sending, running, interrupting, disconnected
        /// The CLI isn't running: after Close Session, and for a session restored from the index.
        case closed
        /// A message was sent, and the CLI is resuming the conversation before it is submitted.
        case resuming
    }

    enum History: Equatable {
        /// The conversation is in memory: started or resumed while Quetzal runs, or read from the CLI.
        case live
        case notLoaded
        case loading
        case unavailable(reason: String)
    }

    struct Message: Identifiable {
        enum Author: String { case user = "You", codex = "Codex", claude = "Claude", status = "Session" }
        /// What a row shows other than a message. text holds the thinking, and is empty for a tool call.
        enum Activity: Equatable { case thinking(isComplete: Bool), tool(ToolCall) }
        let id = UUID()
        let author: Author
        private(set) var text: String
        /// text split into text and command blocks. nil unless the agent wrote it.
        private(set) var content: AgentText?
        /// nil for messages and notices.
        private(set) var activity: Activity?
        /// Whether the row starts with the author's name.
        fileprivate(set) var showsAuthor = true
        /// What the user chose. nil until then.
        fileprivate(set) var userExpanded: Bool?
        /// Thinking is open until it is complete, unless the user chose otherwise.
        var isExpanded: Bool { userExpanded ?? (activity == .thinking(isComplete: false)) }

        init(author: Author, text: String) {
            self.author = author
            self.text = text
        }

        /// A response of the agent. More text can follow unless it is complete.
        init(agent author: Author, text: String, isComplete: Bool) {
            self.init(author: author, text: text)
            content = AgentText(message: id, text: text, isComplete: isComplete)
        }

        init(thinking text: String, by author: Author, isComplete: Bool) {
            self.init(author: author, text: text)
            activity = .thinking(isComplete: isComplete)
        }

        init(tool call: ToolCall, by author: Author) {
            self.init(author: author, text: "")
            activity = .tool(call)
        }

        mutating func append(_ delta: String) {
            text += delta
            content?.append(delta)
        }

        mutating func finish(with text: String) {
            self.text = text
            content?.finish(with: text)
        }

        /// Replaces the thinking. Does nothing once it is complete, so a late delta can't replace the final text.
        mutating func update(thinking text: String, isComplete: Bool) {
            guard activity == .thinking(isComplete: false) else { return }
            self.text = text
            activity = .thinking(isComplete: isComplete)
        }

        mutating func update(tool call: ToolCall) {
            activity = .tool(call)
        }

        /// Nothing more follows. A tool call that still runs gets the status unfinishedTool.
        mutating func finish(unfinishedTool: ToolCall.Status) {
            content?.finish()
            switch activity {
            case .thinking: activity = .thinking(isComplete: true)
            case .tool(var call) where call.status == .running:
                call.status = unfinishedTool
                activity = .tool(call)
            default: break
            }
        }
    }

    /// What a request sends.
    private struct Outgoing {
        /// What the user typed. nil when only results are sent.
        let text: String?
        let results: [CommandRun]

        @MainActor var message: String { CommandResultMessage.message(results.compactMap(\.result), text: text) }
        @MainActor var summary: String { CommandResultMessage.summary(results.compactMap(\.result), text: text) }
    }

    private(set) var phase: Phase = .setup
    private(set) var history: History = .live
    private(set) var provider: Provider = .codex
    private(set) var worktree: URL?
    private(set) var messages: [Message] = []
    private(set) var approvals: [ApprovalRequest] = [] {
        didSet {
            approvalSnapshots = approvals.map { request in
                ApprovalSnapshot(request, after: approvalSnapshots.first { $0.request.id == request.id })
            }
        }
    }
    /// The latest snapshot of each pending approval, in the order of approvals.
    private(set) var approvalSnapshots: [ApprovalSnapshot] = []
    private(set) var answering: Set<RequestID> = []
    private(set) var notice: String?
    /// Session name derived from the first message. nil until it is decided.
    private(set) var title: String? {
        didSet { if title != oldValue { onTitleChange?(title) } }
    }
    private(set) var settings = ModelSettings(model: nil, effort: nil)
    /// The Codex thread ID or Claude Code session ID. nil before the session starts.
    private(set) var cliSessionID: String?
    /// The last run of each command block.
    private(set) var commands: [CommandBlock.ID: CommandRun] = [:]
    /// The request in progress, or the resume before it, sends only results.
    private var sendsOnlyResults = false
    var draft = ""
    @ObservationIgnored var onTitleChange: ((String?) -> Void)?
    /// Changes when the session is closed. A disconnect and resuming after it keep it.
    @ObservationIgnored private(set) var lifetime = UUID()
    /// Receives the session's events. nil until the session store takes the session.
    @ObservationIgnored private var onEvent: ((SessionEvent) -> Void)?
    /// What happened before that.
    @ObservationIgnored private var earlyEvents: [SessionEvent] = []

    @ObservationIgnored private let connect: Connect
    @ObservationIgnored private let readHistory: ReadHistory
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var historyToken = UUID()
    @ObservationIgnored private var client: (any AgentClient)?
    @ObservationIgnored private var subscription: Task<Void, Never>?
    @ObservationIgnored private var turnID: String?
    @ObservationIgnored private var submission: UUID?
    /// The submission whose startTurn hasn't returned. Results wait for it even after a disconnect, because resuming
    /// before it fails would lose what it sent.
    @ObservationIgnored private var pendingSubmission: UUID?
    /// Finished commands whose results aren't sent, in the order they ended.
    @ObservationIgnored private var waiting: [CommandRun] = []
    @ObservationIgnored private var endedCommands = 0
    /// The message being resumed with, returned to the draft if the session closes first.
    @ObservationIgnored private var resumingText: String?
    @ObservationIgnored private var completed: Set<String> = []
    @ObservationIgnored private var messageIndices: [ItemKey: Int] = [:]
    @ObservationIgnored private var lastErrors: [String: String] = [:]
    @ObservationIgnored private let namer: WorkNamer
    @ObservationIgnored private var executable: URL?
    @ObservationIgnored private var naming: Task<Void, Never>?
    @ObservationIgnored private var namingID: UUID?

    @ObservationIgnored private let makeCommand: MakeCommandConnection
    @ObservationIgnored private let findExecutable: @MainActor (Provider) -> URL?

    /// findExecutable looks for the CLI without asking the user, for results that resume the session.
    init(namer: WorkNamer, connect: @escaping Connect = ChatSession.connectCLI,
         readHistory: @escaping ReadHistory = ChatSession.readCLIHistory,
         makeCommand: @escaping MakeCommandConnection = { ShellConnection(script: $0) },
         findExecutable: @escaping @MainActor (Provider) -> URL? = ExecutableChooser.find) {
        self.namer = namer
        self.connect = connect
        self.readHistory = readHistory
        self.makeCommand = makeCommand
        self.findExecutable = findExecutable
    }

    /// A session from the index. Its CLI isn't running and its history isn't read yet.
    convenience init(restoring record: SessionRecord, settings: ModelSettings, namer: WorkNamer,
                     connect: @escaping Connect = ChatSession.connectCLI,
                     readHistory: @escaping ReadHistory = ChatSession.readCLIHistory,
                     makeCommand: @escaping MakeCommandConnection = { ShellConnection(script: $0) },
                     findExecutable: @escaping @MainActor (Provider) -> URL? = ExecutableChooser.find) {
        self.init(namer: namer, connect: connect, readHistory: readHistory, makeCommand: makeCommand,
                  findExecutable: findExecutable)
        phase = .closed
        history = .notLoaded
        provider = record.provider
        worktree = URL(fileURLWithPath: record.worktree, isDirectory: true)
        cliSessionID = record.cliSessionID
        title = record.name
        self.settings = settings
    }

    nonisolated static func connectCLI(executable: URL, project: ClaudeCodeProject?) -> any AgentClient {
        if let project { ClaudeCodeClient(executable: executable, project: project) } else { CodexClient(executable: executable) }
    }

    nonisolated static func readCLIHistory(provider: Provider, cliSessionID: String, worktree: URL) async throws -> [HistoryEntry] {
        switch provider {
        case .codex:
            // Reading on selection never shows a file panel, so a Codex that can't be found leaves the history unread.
            guard let executable = CodexClient.findExecutable() else { throw CodexFailure("Quetzal couldn't find the Codex CLI.") }
            return try await CodexClient(executable: executable).readHistory(threadID: cliSessionID, worktree: worktree)
        case .claudeCode:
            return try await ClaudeTranscript.read(sessionID: cliSessionID, worktree: worktree)
        }
    }

    private var acceptsMessages: Bool { phase == .ready || phase == .closed || phase == .disconnected }

    var canSend: Bool {
        acceptsMessages && history != .loading && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    /// Stays true while only results are sent: that starts by itself, and disabling the composer would end what the user
    /// is typing.
    var canEditDraft: Bool {
        guard history != .loading else { return false }
        switch phase {
        case .ready, .closed, .disconnected: return true
        case .resuming, .sending, .running, .interrupting: return sendsOnlyResults
        case .setup, .connecting: return false
        }
    }
    var canInterrupt: Bool { phase == .running && turnID != nil }
    var canEditSettings: Bool {
        [.ready, .sending, .running, .interrupting, .closed, .disconnected].contains(phase)
    }
    /// Whether a request is in progress or waits for approval.
    var hasRequest: Bool {
        !approvals.isEmpty || [.sending, .running, .interrupting, .resuming].contains(phase)
    }
    var hasRunningCommand: Bool { commands.values.contains { $0.state == .running } }
    /// Whether the CLI or a command runs, so closing has something to stop.
    var isActive: Bool { phase != .closed || hasRunningCommand }
    /// Whether the CLI is connected to the conversation.
    private var isOpen: Bool { [.ready, .sending, .running, .interrupting].contains(phase) }

    /// Reports what has happened since the session started, and from now on each event as it happens.
    func reportEvents(to receive: @escaping (SessionEvent) -> Void) {
        onEvent = receive
        let early = earlyEvents
        earlyEvents = []
        early.forEach(receive)
    }

    private func report(_ event: SessionEvent) {
        if let onEvent { onEvent(event) } else { earlyEvents.append(event) }
    }

    /// Applies the model and effort. The permission mode changes only through selectPermissionMode.
    func updateSettings(_ settings: ModelSettings) {
        guard canEditSettings else { return }
        self.settings = ModelSettings(model: settings.model ?? self.settings.model,
                                      effort: settings.effort ?? self.settings.effort,
                                      permissionMode: self.settings.permissionMode)
    }

    /// Changes the mode of the running CLI, or the one the next message resumes with. A running CLI gets the mode even
    /// if it is the one shown, because a change to another mode can still be waiting for its reply.
    func selectPermissionMode(_ mode: String) async {
        guard provider == .claudeCode, canEditSettings else { return }
        guard let client, phase != .closed, phase != .disconnected else {
            settings.permissionMode = mode
            return
        }
        let token = generation
        notice = nil
        do {
            try await client.setPermissionMode(mode)
        } catch {
            guard generation == token, phase != .disconnected else { return }
            notice = error.localizedDescription
        }
    }

    /// title names the session up front, so naming from the first message doesn't run.
    /// notices become status messages at the top of the conversation once connected.
    func start(worktree: URL, settings: ModelSettings, executable: URL, provider: Provider = .codex,
               title: String? = nil, notices: [String] = []) async {
        guard phase == .setup else { return }
        phase = .connecting
        if let title { self.title = title }
        self.provider = provider
        self.settings = settings
        self.worktree = worktree
        self.executable = executable
        let project = provider == .claudeCode ? ClaudeCodeProject.load(in: worktree) : nil
        let connection = connect(executable, project)
        client = connection
        let token = generation
        subscribe(to: connection, token: token)
        do {
            let thread = try await connection.start(worktree: worktree, settings: settings)
            guard generation == token, phase == .connecting else { return }
            cliSessionID = thread
            phase = .ready
            messages += notices.map { Message(author: .status, text: $0) }
            if let project, !project.ignoredFiles.isEmpty {
                messages.append(Message(author: .status, text: Self.ignoredSettingsNotice(project)))
            }
        } catch {
            if generation == token { disconnect(error) }
        }
    }

    private static func ignoredSettingsNotice(_ project: ClaudeCodeProject) -> String {
        var text = "Project settings in this folder are not applied, except permission deny and ask rules: "
            + project.ignoredFiles.joined(separator: ", ") + "."
        if !project.unreadableFiles.isEmpty { text += " Could not read: " + project.unreadableFiles.joined(separator: ", ") + "." }
        return text
    }

    private func subscribe(to connection: any AgentClient, token: UUID) {
        subscription = Task { [weak self] in
            do {
                for try await event in connection.events {
                    guard let self, generation == token else { return }
                    consume(event)
                }
            } catch {
                guard let self, generation == token else { return }
                disconnect(error)
            }
        }
    }

    /// Returns true when the CLI accepted the request: startTurn returned without an error while this connection stayed open.
    /// The turn may already have completed or the CLI may have disconnected since.
    /// A closed or disconnected session first resumes the CLI conversation with executable, which may show a file panel.
    @discardableResult
    func send(_ text: String, executable: @MainActor (Provider) -> ExecutableChoice = ExecutableChooser.choose) async -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        switch phase {
        case .ready:
            guard let client, let cliSessionID else { return false }
            return await submit(takeResults(with: text), message: nil, to: client, thread: cliSessionID)
        case .closed, .disconnected:
            guard history != .loading, let cliSessionID, let worktree else { return false }
            let url: URL
            if let known = self.executable {
                url = known
            } else {
                switch executable(provider) {
                case .found(let found): url = found
                case .canceled: return false
                case .notExecutable:
                    notice = "Choose a file with execute permission."
                    return false
                }
            }
            return await resume(with: takeResults(with: text), thread: cliSessionID, worktree: worktree, executable: url)
        default:
            return false
        }
    }

    /// Runs block in the worktree unless it is running. The result is sent to this session when the command ends by
    /// itself.
    func run(_ block: CommandBlock) {
        guard let worktree, phase != .setup, phase != .connecting, commands[block.id]?.state != .running else { return }
        // While Close Session still waits for the CLI to exit, keeps it from dropping the conversation.
        if phase == .closed { generation = UUID() }
        commands[block.id] = CommandRun(block: block, worktree: worktree, connection: makeCommand(block.script),
                                        onEnd: { [weak self] in self?.ended($0) })
    }

    /// Runs of message whose block is no longer in its text, which the final text of a response can cause.
    func detachedRuns(of message: Message) -> [CommandRun] {
        let runs = commands.values.filter { $0.block.id.message == message.id }
        guard !runs.isEmpty else { return [] }
        let listed = Set((message.content?.segments ?? []).compactMap { segment in
            if case .command(let block) = segment { block.id } else { nil }
        })
        return runs.filter { !listed.contains($0.block.id) }
            .sorted { ($0.block.script, $0.block.id.occurrence) < ($1.block.script, $1.block.id.occurrence) }
    }

    private func ended(_ run: CommandRun) {
        guard commands[run.block.id] === run else { return }
        endedCommands += 1
        run.endOrder = endedCommands
        run.delivery = .afterRequest
        waiting.append(run)
        sendWaitingResults()
    }

    /// The results that go with text: all of them, or with nil those that don't wait for the user's next message. Call it
    /// only when nothing can keep the request from starting, without waiting in between.
    private func takeResults(with text: String?) -> Outgoing {
        let taken = waiting.filter { text != nil || $0.delivery == .afterRequest }
        waiting.removeAll { text != nil || $0.delivery == .afterRequest }
        for run in taken { run.delivery = .sent }
        return Outgoing(text: text, results: taken)
    }

    /// Keeps every result for the user's next message, including returned, which a failed request didn't deliver.
    private func holdResults(_ returned: [CommandRun] = []) {
        waiting = (waiting + returned).sorted { $0.endOrder < $1.endOrder }
        for run in waiting { run.delivery = .withNextMessage }
    }

    private var canSendResults: Bool {
        acceptsMessages && history != .loading && pendingSubmission == nil && waiting.contains { $0.delivery == .afterRequest }
    }

    private func sendWaitingResults() {
        guard canSendResults else { return }
        Task { await sendResults() }
    }

    /// Never shows a file panel, because the user didn't ask for anything now.
    private func sendResults() async {
        // The user can have sent a message since the task was created.
        guard canSendResults, let cliSessionID, let worktree else { return }
        if phase == .ready {
            guard let client else { return }
            _ = await submit(takeResults(with: nil), message: nil, to: client, thread: cliSessionID)
        } else if let url = executable ?? findExecutable(provider) {
            _ = await resume(with: takeResults(with: nil), thread: cliSessionID, worktree: worktree, executable: url)
        } else {
            notice = "Quetzal couldn't find the \(provider.rawValue) CLI."
            holdResults()
        }
    }

    private func submit(_ outgoing: Outgoing, message existing: Message?, to client: any AgentClient, thread: String) async -> Bool {
        let token = generation
        let request = UUID()
        let turnSettings = settings
        submission = request
        pendingSubmission = request
        sendsOnlyResults = outgoing.text == nil
        notice = nil
        if outgoing.text != nil { draft = "" }
        let message = existing ?? Message(author: .user, text: outgoing.summary)
        if existing == nil { messages.append(message) }
        let namingRound = outgoing.text.flatMap(beginNaming)
        phase = .sending
        do {
            let id = try await client.startTurn(threadID: thread, text: outgoing.message, settings: turnSettings)
            guard generation == token else { return false }
            if pendingSubmission == request { pendingSubmission = nil }
            if submission == request, phase != .disconnected { began(id) }
            sendWaitingResults()
            return true
        } catch {
            guard generation == token else { return false }
            if pendingSubmission == request { pendingSubmission = nil }
            defer { sendWaitingResults() }
            guard submission == request else { return false }
            if turnID == nil {
                if let namingRound {
                    if namingID == namingRound { cancelNaming() }
                    title = nil
                }
                messages.removeAll { $0.id == message.id }
                if let text = outgoing.text { draft = text }
                if phase != .disconnected { phase = .ready }
                holdResults(outgoing.results)
            }
            notice = error.localizedDescription
            return false
        }
    }

    /// Starts the CLI on the saved conversation, then submits outgoing. On failure the text returns to the draft, the
    /// results wait for the next message, and the session goes back to its previous phase.
    private func resume(with outgoing: Outgoing, thread savedThread: String, worktree: URL, executable url: URL) async -> Bool {
        let previous = phase
        let previousClient = client
        let token = UUID()
        generation = token
        historyToken = UUID()
        subscription?.cancel()
        subscription = nil
        resetTurns()
        notice = nil
        sendsOnlyResults = outgoing.text == nil
        if outgoing.text != nil { draft = "" }
        let message = Message(author: .user, text: outgoing.summary)
        messages.append(message)
        resumingText = outgoing.text
        phase = .resuming
        executable = url
        let project = provider == .claudeCode ? ClaudeCodeProject.load(in: worktree) : nil
        let connection = connect(url, project)
        // Set before waiting, so closing while resuming stops this process.
        client = connection
        if let previousClient { Task { await previousClient.close() } }
        do {
            let thread = try await connection.resume(threadID: savedThread, worktree: worktree, settings: settings)
            guard generation == token, phase == .resuming else { return false }
            resumingText = nil
            cliSessionID = thread
            history = .live
            // Subscribing only now leaves a failed resume to the catch below. The stream buffers events meanwhile.
            subscribe(to: connection, token: token)
            return await submit(outgoing, message: message, to: connection, thread: thread)
        } catch {
            guard generation == token, phase == .resuming else { return false }
            resumingText = nil
            generation = UUID()
            client = nil
            Task { await connection.close() }
            messages.removeAll { $0.id == message.id }
            if let text = outgoing.text { draft = text }
            phase = previous
            holdResults(outgoing.results)
            notice = error.localizedDescription
            return false
        }
    }

    /// Reads the conversation from the CLI when the session is closed and its history isn't read. Reading goes on
    /// even if the caller's task is canceled, and never resumes the CLI conversation.
    func loadHistoryIfNeeded() {
        guard phase == .closed, history == .notLoaded, let cliSessionID, let worktree else { return }
        history = .loading
        let token = UUID()
        historyToken = token
        let readHistory = readHistory, provider = provider
        Task { [weak self] in
            let result: Result<[HistoryEntry], Error>
            do { result = .success(try await readHistory(provider, cliSessionID, worktree)) }
            catch { result = .failure(error) }
            guard let self, historyToken == token else { return }
            switch result {
            case .success(let entries):
                messages = entries.map(message)
                history = .live
            case .failure(let error):
                history = .unavailable(reason: error.localizedDescription)
            }
        }
    }

    private var agent: Message.Author { provider == .codex ? .codex : .claude }

    private func message(_ entry: HistoryEntry) -> Message {
        switch entry {
        case .user(let text): Message(author: .user, text: text)
        case .agent(let text): Message(agent: agent, text: text, isComplete: true)
        case .status(let text): Message(author: .status, text: text)
        }
    }

    /// Answers a pending request. The task ends when the CLI has the answer, and throws when it didn't get it. The approval
    /// commands check the request before they call this.
    func answer(_ request: ApprovalRequest, allow: Bool) -> Task<Void, any Error> {
        answering.insert(request.id)
        let token = generation
        let client = client
        return Task {
            do {
                guard let client else { throw CommandUnavailableReason.staleTarget }
                try await client.answer(request, allow: allow)
                guard generation == token else { return }
                approvals.removeAll { $0.id == request.id }
                answering.remove(request.id)
            } catch {
                guard generation == token else { throw CommandUnavailableReason.staleTarget }
                answering.remove(request.id)
                guard approvals.contains(where: { $0.id == request.id }) else { throw CommandUnavailableReason.staleTarget }
                throw error
            }
        }
    }

    /// Shows why the approval card's answer failed, while its request is still pending.
    func answerFailed(_ id: RequestID, reason: String) {
        if approvals.contains(where: { $0.id == id }) { notice = reason }
    }

    func interrupt() async {
        guard canInterrupt, let turnID, let cliSessionID, let client else { return }
        let token = generation
        phase = .interrupting
        do {
            try await client.interrupt(threadID: cliSessionID, turnID: turnID)
        } catch {
            guard generation == token, self.turnID == turnID, phase == .interrupting else { return }
            phase = .running
            notice = error.localizedDescription
        }
    }

    /// Close Session: stops the CLI and the commands, and keeps what identifies the session, so a later message resumes it.
    /// The conversation is dropped once all have exited, so the history is read again from what the CLI wrote.
    func closeKeepingRecord() async {
        await closeKeepingRecordImmediately().value
    }

    /// Makes the session .closed right away and returns the task that waits for the CLI and the commands to end and then
    /// drops the conversation.
    @discardableResult
    func closeKeepingRecordImmediately() -> Task<Void, Never> {
        guard phase != .setup, phase != .connecting, isActive else { return Task {} }
        // Before lifetime changes, so that the events belong to the conversation that ends.
        if turnID != nil { report(.responseFinished(.interrupted, error: nil)) }
        if isOpen { report(.closed(.closed)) }
        lifetime = UUID()
        let token = UUID()
        generation = token
        historyToken = UUID()
        cancelNaming()
        subscription?.cancel()
        subscription = nil
        let connection = client
        client = nil
        if let resumingText {
            draft = resumingText
            self.resumingText = nil
        }
        phase = .closed
        resetTurns()
        notice = nil
        let stopping = stopCommands()
        return Task { [weak self] in
            await connection?.close()
            for command in stopping { await command.value }
            guard let self, generation == token else { return }
            messages.removeAll()
            commands.removeAll()
            history = .notLoaded
        }
    }

    /// Stops every command, drops the results that wait, and returns the tasks that end the commands.
    private func stopCommands() -> [Task<Void, Never>] {
        for run in waiting { run.delivery = .none }
        waiting.removeAll()
        return commands.values.map { $0.stop() }
    }

    func close() async {
        await closeImmediately().value
    }

    /// Returns the session to setup right away and returns the task that closes the connection.
    @discardableResult
    func closeImmediately() -> Task<Void, Never> {
        lifetime = UUID()
        generation = UUID()
        historyToken = UUID()
        cancelNaming()
        title = nil
        executable = nil
        subscription?.cancel()
        subscription = nil
        let connection = client
        client = nil
        phase = .setup
        history = .live
        worktree = nil
        cliSessionID = nil
        resumingText = nil
        resetTurns()
        earlyEvents = []
        let stopping = stopCommands()
        messages.removeAll()
        commands.removeAll()
        notice = nil
        draft = ""
        return Task {
            await connection?.close()
            for command in stopping { await command.value }
        }
    }

    private func resetTurns() {
        turnID = nil
        submission = nil
        pendingSubmission = nil
        completed.removeAll()
        finishResponses()
        lastErrors.removeAll()
        approvals.removeAll()
        answering.removeAll()
    }

    /// Starts naming from the message only while the session is unnamed, and returns the ID of this attempt.
    private func beginNaming(_ text: String) -> UUID? {
        guard title == nil, naming == nil, let executable else { return nil }
        let id = UUID()
        let token = generation
        let namer = namer, provider = provider
        namingID = id
        naming = Task { [weak self] in
            guard let names = try? await namer.names(for: text, provider: provider, executable: executable),
                  let self, generation == token, namingID == id else { return }
            title = names.session
            naming = nil
            namingID = nil
        }
        return id
    }

    private func cancelNaming() {
        naming?.cancel()
        naming = nil
        namingID = nil
    }

    /// Ends the responses, thinking, and tool calls of turn, or of every turn, which can't get more events.
    private func finishResponses(of turn: String? = nil, unfinishedTools: ToolCall.Status = .stopped) {
        for (key, index) in messageIndices where turn == nil || key.turn == turn {
            messages[index].finish(unfinishedTool: unfinishedTools)
            messageIndices[key] = nil
        }
    }

    /// Adds the first event of an item. Rows of the agent that include thinking or tool calls share one name.
    private func append(_ message: Message, for key: ItemKey) {
        var message = message
        if let previous = messages.last, previous.author == message.author {
            message.showsAuthor = previous.activity == nil && message.activity == nil
        }
        messageIndices[key] = messages.count
        messages.append(message)
    }

    /// Opens or closes the thinking or tool call of a row.
    func setExpanded(_ isExpanded: Bool, message id: UUID) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].userExpanded = isExpanded
    }

    private func began(_ turn: String) {
        guard !completed.contains(turn), phase == .sending || (phase == .running && turnID == turn) else { return }
        turnID = turn
        phase = .running
    }

    private func consume(_ event: AgentEvent) {
        guard phase != .disconnected else { return }
        let threadID = cliSessionID
        switch event {
        case let .started(thread, turn) where thread == threadID:
            began(turn)
        case let .message(key, text, final) where key.thread == threadID && !completed.contains(key.turn):
            began(key.turn)
            if let index = messageIndices[key] {
                if final { messages[index].finish(with: text) } else { messages[index].append(text) }
            } else {
                append(Message(agent: agent, text: text, isComplete: final), for: key)
            }
        case let .thinking(key, text, final) where key.thread == threadID && !completed.contains(key.turn):
            began(key.turn)
            if let index = messageIndices[key] {
                messages[index].update(thinking: text, isComplete: final)
            } else {
                append(Message(thinking: text, by: agent, isComplete: final), for: key)
            }
        case .tool(let key, var call) where key.thread == threadID && !completed.contains(key.turn):
            began(key.turn)
            // The CLIs report a call the interruption ended as failed, and nothing in the result tells them apart.
            if call.status == .failed, phase == .interrupting, key.turn == turnID { call.status = .stopped }
            if let index = messageIndices[key] {
                messages[index].update(tool: call)
            } else {
                append(Message(tool: call, by: agent), for: key)
            }
        case let .approval(request) where request.key.thread == threadID && !completed.contains(request.key.turn):
            if !request.key.turn.isEmpty { began(request.key.turn) }
            let previous = approvalSnapshots.first { $0.request.id == request.id }
            if let index = approvals.firstIndex(where: { $0.id == request.id }) {
                approvals[index] = request
            } else { approvals.append(request) }
            if let snapshot = approvalSnapshots.first(where: { $0.request.id == request.id }), snapshot != previous {
                report(.approvalWaiting(snapshot, isUpdate: snapshot.approval == previous?.approval))
            }
        case let .permissionMode(mode):
            settings.permissionMode = mode
        case let .resolved(thread, id) where thread == threadID:
            approvals.removeAll { $0.id == id }
            answering.remove(id)
        case let .error(thread, turn, message, retrying) where thread == threadID && !completed.contains(turn):
            lastErrors[turn] = message
            if retrying { notice = message }
        case let .completed(thread, turn, status, error) where thread == threadID:
            guard completed.insert(turn).inserted else { return }
            // A call without a result in a completed turn can still run in the background, so it isn't shown as stopped.
            finishResponses(of: turn, unfinishedTools: status == "completed" ? .finished : .stopped)
            let resolved = approvals.filter { $0.key.turn == turn || $0.key.turn.isEmpty }.map(\.id)
            approvals.removeAll { resolved.contains($0.id) }
            answering.subtract(resolved)
            let reason = lastErrors.removeValue(forKey: turn)
            if status == "failed" { messages.append(Message(author: .status, text: error ?? reason ?? "Turn failed.")) }
            if status == "interrupted" { messages.append(Message(author: .status, text: "Turn interrupted.")) }
            if turnID == nil || turnID == turn {
                turnID = nil
                submission = nil
                phase = .ready
                notice = nil
                if status == "failed" || status == "interrupted" { holdResults() } else { sendWaitingResults() }
                report(.responseFinished(SessionEvent.ResponseStatus(rawValue: status) ?? .completed,
                                         error: status == "failed" ? error ?? reason : nil))
            }
        default: break
        }
    }

    /// While connecting, the reason is shown on the setup screen. Later it ends the conversation as a status message,
    /// and the composer stays so the next message resumes the session.
    private func disconnect(_ error: Error) {
        guard phase != .disconnected else { return }
        let wasOpen = isOpen, wasResponding = turnID != nil
        if phase == .connecting {
            notice = error.localizedDescription
        } else {
            finishResponses()
            messages.append(Message(author: .status, text: error.localizedDescription))
        }
        if [.sending, .running, .interrupting].contains(phase) { holdResults() }
        phase = .disconnected
        approvals.removeAll()
        answering.removeAll()
        turnID = nil
        if wasResponding { report(.responseFinished(.failed, error: error.localizedDescription)) }
        if wasOpen { report(.closed(.disconnected)) }
    }
}
