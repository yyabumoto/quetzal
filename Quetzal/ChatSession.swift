import Foundation
import Observation

@MainActor @Observable
final class ChatSession {
    typealias Connect = (_ executable: URL, _ project: ClaudeCodeProject?) -> any AgentClient

    enum Phase: Equatable {
        case setup, connecting, ready, sending, running, interrupting, disconnected
    }

    struct Message: Identifiable {
        enum Author: String { case user = "You", codex = "Codex", claude = "Claude", status = "Session" }
        let id = UUID()
        let author: Author
        var text: String
    }

    private(set) var phase: Phase = .setup
    private(set) var provider: Provider = .codex
    private(set) var worktree: URL?
    private(set) var messages: [Message] = []
    private(set) var approvals: [ApprovalRequest] = []
    private(set) var answering: Set<RequestID> = []
    private(set) var notice: String?
    /// Session name derived from the first message. nil until it is decided.
    private(set) var title: String?
    private(set) var settings = ModelSettings(model: nil, effort: nil)
    var draft = ""

    @ObservationIgnored private let connect: Connect
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var client: (any AgentClient)?
    @ObservationIgnored private var subscription: Task<Void, Never>?
    @ObservationIgnored private var threadID: String?
    @ObservationIgnored private var turnID: String?
    @ObservationIgnored private var submission: UUID?
    @ObservationIgnored private var completed: Set<String> = []
    @ObservationIgnored private var messageIndices: [ItemKey: Int] = [:]
    @ObservationIgnored private var lastErrors: [String: String] = [:]
    @ObservationIgnored private let namer: WorkNamer
    @ObservationIgnored private var executable: URL?
    @ObservationIgnored private var naming: Task<Void, Never>?
    @ObservationIgnored private var namingID: UUID?

    init(namer: WorkNamer, connect: @escaping Connect = ChatSession.connectCLI) {
        self.namer = namer
        self.connect = connect
    }

    nonisolated static func connectCLI(executable: URL, project: ClaudeCodeProject?) -> any AgentClient {
        if let project { ClaudeCodeClient(executable: executable, project: project) } else { CodexClient(executable: executable) }
    }

    var canSend: Bool { phase == .ready && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var canInterrupt: Bool { phase == .running && turnID != nil }
    var canEditSettings: Bool { phase == .ready || phase == .sending || phase == .running || phase == .interrupting }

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
        do {
            let thread = try await connection.start(worktree: worktree, settings: settings)
            guard generation == token, phase == .connecting else { return }
            threadID = thread
            phase = .ready
            messages += notices.map { Message(author: .status, text: $0) }
            if let project, !project.ignoredFiles.isEmpty {
                var text = "Project settings in this worktree are not applied, except permission deny and ask rules: "
                    + project.ignoredFiles.joined(separator: ", ") + "."
                if !project.unreadableFiles.isEmpty { text += " Could not read: " + project.unreadableFiles.joined(separator: ", ") + "." }
                messages.append(Message(author: .status, text: text))
            }
        } catch {
            if generation == token { disconnect(error) }
        }
    }

    /// Returns true when the CLI accepted the request: startTurn returned without an error while this connection stayed open.
    /// The turn may already have completed or the CLI may have disconnected since.
    @discardableResult
    func send(_ text: String) async -> Bool {
        guard phase == .ready, let client, let threadID,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let token = generation
        let request = UUID()
        let turnSettings = settings
        submission = request
        notice = nil
        draft = ""
        let message = Message(author: .user, text: text)
        messages.append(message)
        let namingRound = beginNaming(text)
        phase = .sending
        do {
            let id = try await client.startTurn(threadID: threadID, text: text, settings: turnSettings)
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
        guard canInterrupt, let turnID, let threadID, let client else { return }
        let token = generation
        phase = .interrupting
        do {
            try await client.interrupt(threadID: threadID, turnID: turnID)
        } catch {
            guard generation == token, self.turnID == turnID, phase == .interrupting else { return }
            phase = .running
            notice = error.localizedDescription
        }
    }

    func close() async {
        await closeImmediately().value
    }

    /// Returns the session to setup right away and returns the task that closes the connection.
    @discardableResult
    func closeImmediately() -> Task<Void, Never> {
        generation = UUID()
        cancelNaming()
        title = nil
        executable = nil
        subscription?.cancel()
        subscription = nil
        let connection = client
        client = nil
        phase = .setup
        worktree = nil
        threadID = nil
        turnID = nil
        submission = nil
        completed.removeAll()
        messageIndices.removeAll()
        lastErrors.removeAll()
        messages.removeAll()
        approvals.removeAll()
        answering.removeAll()
        notice = nil
        draft = ""
        return Task { await connection?.close() }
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

    private func disconnect(_ error: Error) {
        guard phase != .disconnected else { return }
        phase = .disconnected
        notice = error.localizedDescription
        approvals.removeAll()
        answering.removeAll()
        turnID = nil
    }
}
