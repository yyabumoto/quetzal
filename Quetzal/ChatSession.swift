import Foundation
import Observation

@MainActor @Observable
final class ChatSession {
    typealias Connect = (_ executable: URL, _ project: ClaudeCodeProject?) -> any AgentClient
    typealias ReadHistory = (_ provider: Provider, _ cliSessionID: String, _ worktree: URL) async throws -> [HistoryEntry]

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
        let id = UUID()
        let author: Author
        var text: String
    }

    private(set) var phase: Phase = .setup
    private(set) var history: History = .live
    private(set) var provider: Provider = .codex
    private(set) var worktree: URL?
    private(set) var messages: [Message] = []
    private(set) var approvals: [ApprovalRequest] = []
    private(set) var answering: Set<RequestID> = []
    private(set) var notice: String?
    /// Session name derived from the first message. nil until it is decided.
    private(set) var title: String? {
        didSet { if title != oldValue { onTitleChange?(title) } }
    }
    private(set) var settings = ModelSettings(model: nil, effort: nil)
    /// The Codex thread ID or Claude Code session ID. nil before the session starts.
    private(set) var cliSessionID: String?
    var draft = ""
    @ObservationIgnored var onTitleChange: ((String?) -> Void)?

    @ObservationIgnored private let connect: Connect
    @ObservationIgnored private let readHistory: ReadHistory
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var historyToken = UUID()
    @ObservationIgnored private var client: (any AgentClient)?
    @ObservationIgnored private var subscription: Task<Void, Never>?
    @ObservationIgnored private var turnID: String?
    @ObservationIgnored private var submission: UUID?
    /// The message being resumed with, returned to the draft if the session closes first.
    @ObservationIgnored private var resumingText: String?
    @ObservationIgnored private var completed: Set<String> = []
    @ObservationIgnored private var messageIndices: [ItemKey: Int] = [:]
    @ObservationIgnored private var lastErrors: [String: String] = [:]
    @ObservationIgnored private let namer: WorkNamer
    @ObservationIgnored private var executable: URL?
    @ObservationIgnored private var naming: Task<Void, Never>?
    @ObservationIgnored private var namingID: UUID?

    init(namer: WorkNamer, connect: @escaping Connect = ChatSession.connectCLI,
         readHistory: @escaping ReadHistory = ChatSession.readCLIHistory) {
        self.namer = namer
        self.connect = connect
        self.readHistory = readHistory
    }

    /// A session from the index. Its CLI isn't running and its history isn't read yet.
    convenience init(restoring record: SessionRecord, settings: ModelSettings, namer: WorkNamer,
                     connect: @escaping Connect = ChatSession.connectCLI,
                     readHistory: @escaping ReadHistory = ChatSession.readCLIHistory) {
        self.init(namer: namer, connect: connect, readHistory: readHistory)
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

    var canSend: Bool { canEditDraft && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canEditDraft: Bool { acceptsMessages && history != .loading }
    var canInterrupt: Bool { phase == .running && turnID != nil }
    var canEditSettings: Bool {
        [.ready, .sending, .running, .interrupting, .closed, .disconnected].contains(phase)
    }

    func updateSettings(_ settings: ModelSettings) {
        guard canEditSettings else { return }
        self.settings = ModelSettings(model: settings.model ?? self.settings.model,
                                      effort: settings.effort ?? self.settings.effort)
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
        var text = "Project settings in this worktree are not applied, except permission deny and ask rules: "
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
            return await submit(text, message: nil, to: client, thread: cliSessionID)
        case .closed, .disconnected:
            guard history != .loading else { return false }
            return await resume(with: text, executable: executable)
        default:
            return false
        }
    }

    private func submit(_ text: String, message existing: Message?, to client: any AgentClient, thread: String) async -> Bool {
        let token = generation
        let request = UUID()
        let turnSettings = settings
        submission = request
        notice = nil
        draft = ""
        let message = existing ?? Message(author: .user, text: text)
        if existing == nil { messages.append(message) }
        let namingRound = beginNaming(text)
        phase = .sending
        do {
            let id = try await client.startTurn(threadID: thread, text: text, settings: turnSettings)
            guard generation == token else { return false }
            if submission == request, phase != .disconnected { began(id) }
            return true
        } catch {
            guard generation == token, submission == request else { return false }
            if turnID == nil {
                if let namingRound {
                    if namingID == namingRound { cancelNaming() }
                    title = nil
                }
                messages.removeAll { $0.id == message.id }
                draft = text
                if phase != .disconnected { phase = .ready }
            }
            notice = error.localizedDescription
            return false
        }
    }

    /// Starts the CLI on the saved conversation, then submits text. On failure the message returns to the draft and
    /// the session goes back to its previous phase.
    private func resume(with text: String, executable choose: @MainActor (Provider) -> ExecutableChoice) async -> Bool {
        guard let cliSessionID, let worktree else { return false }
        let url: URL
        if let executable {
            url = executable
        } else {
            switch choose(provider) {
            case .found(let found): url = found
            case .canceled: return false
            case .notExecutable:
                notice = "Choose a file with execute permission."
                return false
            }
        }
        let previous = phase
        let previousClient = client
        let token = UUID()
        generation = token
        historyToken = UUID()
        subscription?.cancel()
        subscription = nil
        resetTurns()
        notice = nil
        draft = ""
        let message = Message(author: .user, text: text)
        messages.append(message)
        resumingText = text
        phase = .resuming
        executable = url
        let project = provider == .claudeCode ? ClaudeCodeProject.load(in: worktree) : nil
        let connection = connect(url, project)
        // Set before waiting, so closing while resuming stops this process.
        client = connection
        if let previousClient { Task { await previousClient.close() } }
        do {
            let thread = try await connection.resume(threadID: cliSessionID, worktree: worktree, settings: settings)
            guard generation == token, phase == .resuming else { return false }
            resumingText = nil
            self.cliSessionID = thread
            history = .live
            // Subscribing only now leaves a failed resume to the catch below. The stream buffers events meanwhile.
            subscribe(to: connection, token: token)
            return await submit(text, message: message, to: connection, thread: thread)
        } catch {
            guard generation == token, phase == .resuming else { return false }
            resumingText = nil
            generation = UUID()
            client = nil
            Task { await connection.close() }
            messages.removeAll { $0.id == message.id }
            draft = text
            phase = previous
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

    private func message(_ entry: HistoryEntry) -> Message {
        switch entry {
        case .user(let text): Message(author: .user, text: text)
        case .agent(let text): Message(author: provider == .codex ? .codex : .claude, text: text)
        case .status(let text): Message(author: .status, text: text)
        }
    }

    func answer(_ id: RequestID, allow: Bool, reviewed: ApprovalRequest? = nil) async {
        guard let request = approvals.first(where: { $0.id == id }), let client,
              !allow || request.canAllow else { return }
        if allow, let reviewed, reviewed != request {
            notice = "Approval details changed. Review the updated request."
            return
        }
        guard answering.insert(id).inserted else { return }
        let token = generation
        do {
            try await client.answer(request, allow: allow)
            guard generation == token else { return }
            approvals.removeAll { $0.id == id }
        } catch {
            guard generation == token else { return }
            if approvals.contains(where: { $0.id == id }) { notice = error.localizedDescription }
        }
        answering.remove(id)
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

    /// Close Session: stops the CLI and keeps what identifies the session, so a later message resumes it.
    /// The conversation is dropped once the CLI has exited, so the history is read again from what it wrote.
    func closeKeepingRecord() async {
        await closeKeepingRecordImmediately().value
    }

    /// Makes the session .closed right away and returns the task that stops the CLI and then drops the conversation.
    @discardableResult
    func closeKeepingRecordImmediately() -> Task<Void, Never> {
        guard phase != .setup, phase != .connecting, phase != .closed else { return Task {} }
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
        return Task { [weak self] in
            await connection?.close()
            guard let self, generation == token else { return }
            messages.removeAll()
            history = .notLoaded
        }
    }

    func close() async {
        await closeImmediately().value
    }

    /// Returns the session to setup right away and returns the task that closes the connection.
    @discardableResult
    func closeImmediately() -> Task<Void, Never> {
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
        messages.removeAll()
        notice = nil
        draft = ""
        return Task { await connection?.close() }
    }

    private func resetTurns() {
        turnID = nil
        submission = nil
        completed.removeAll()
        messageIndices.removeAll()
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
                if final { messages[index].text = text } else { messages[index].text += text }
            } else {
                messageIndices[key] = messages.count
                messages.append(Message(author: provider == .codex ? .codex : .claude, text: text))
            }
        case let .approval(request) where request.key.thread == threadID && !completed.contains(request.key.turn):
            if !request.key.turn.isEmpty { began(request.key.turn) }
            if let index = approvals.firstIndex(where: { $0.id == request.id }) {
                approvals[index] = request
            } else { approvals.append(request) }
        case let .resolved(thread, id) where thread == threadID:
            approvals.removeAll { $0.id == id }
            answering.remove(id)
        case let .error(thread, turn, message, retrying) where thread == threadID && !completed.contains(turn):
            lastErrors[turn] = message
            if retrying { notice = message }
        case let .completed(thread, turn, status, error) where thread == threadID:
            guard completed.insert(turn).inserted else { return }
            messageIndices = messageIndices.filter { $0.key.turn != turn }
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
            }
        default: break
        }
    }

    /// While connecting, the reason is shown on the setup screen. Later it ends the conversation as a status message,
    /// and the composer stays so the next message resumes the session.
    private func disconnect(_ error: Error) {
        guard phase != .disconnected else { return }
        if phase == .connecting {
            notice = error.localizedDescription
        } else {
            messages.append(Message(author: .status, text: error.localizedDescription))
        }
        phase = .disconnected
        approvals.removeAll()
        answering.removeAll()
        turnID = nil
    }
}
