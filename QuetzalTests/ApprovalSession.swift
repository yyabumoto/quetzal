import Foundation
@testable import Quetzal

/// A session that runs on ControlledAgentClients and gets its approvals and responses from the test.
@MainActor
final class ApprovalSession {
    let session: ChatSession
    private let queue = ClientQueue()
    private var syncs = 0

    /// One for each connection.
    var clients: [ControlledAgentClient] { queue.clients }
    var client: ControlledAgentClient { queue.clients[queue.clients.count - 1] }

    init() async throws {
        let session = ChatSession(namer: .fallbackOnly, connect: queue.connect)
        self.session = session
        let starting = Task {
            await session.start(worktree: URL(fileURLWithPath: "/temporary/work", isDirectory: true),
                                settings: ModelSettings(model: nil, effort: nil), executable: URL(fileURLWithPath: "/usr/bin/false"))
        }
        try await waitFor { !self.queue.clients.isEmpty }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        await starting.value
    }

    /// An approval of a shell command. No command leaves out the detail that allowing needs.
    static func request(_ command: String? = "ls", id: String = "a", item: String = "item") -> ApprovalRequest {
        ApprovalRequest(id: .string(id), kind: .command, key: ItemKey(thread: "thread", turn: "turn", item: item),
                        params: .object(command.map { ["command": .string($0)] } ?? [:]))
    }

    /// Returns once the session has handled the events.
    func emit(_ requests: ApprovalRequest...) async throws {
        for request in requests { client.emit(.approval(request)) }
        try await sync()
    }

    func withdraw(_ request: ApprovalRequest) async throws {
        client.emit(.resolved(thread: "thread", id: request.id))
        try await sync()
    }

    /// Sends a message, and returns once the CLI has it, with the response not started.
    func send() async throws -> Task<Bool, Never> {
        let client = client, count = await client.sentTexts.count + 1
        let sending = Task { await session.send("question") }
        try await waitFor { self.session.phase == .sending }
        while await client.sentTexts.count < count { try await Task.sleep(for: .milliseconds(5)) }
        return sending
    }

    /// Sends a message, and returns once the response has started.
    func respond(_ turn: String) async throws {
        let sending = try await send()
        await client.resumeTurn(.success(turn))
        guard await sending.value, session.phase == .running else { throw CodexFailure("The response didn't start.") }
    }

    /// Ends the response of turn, which doesn't have to be one to a message.
    func complete(_ turn: String, _ status: String = "completed", error: String? = nil) async throws {
        client.emit(.completed(thread: "thread", turn: turn, status: status, error: error))
        try await sync()
    }

    private func sync() async throws {
        syncs += 1
        let mode = "sync-\(syncs)"
        client.emit(.permissionMode(mode))
        try await waitFor { self.session.settings.permissionMode == mode }
    }

    func disconnect() async throws {
        client.finish(throwing: CodexFailure.disconnected)
        try await waitFor { self.session.phase == .disconnected }
    }

    /// Resumes a closed or disconnected session on a new connection by sending a message.
    func resume() async throws {
        let count = clients.count + 1
        let sending = Task { await session.send("again", executable: { _ in .found(URL(fileURLWithPath: "/usr/bin/false")) }) }
        try await waitFor { self.clients.count == count }
        _ = await client.waitForStart()
        await client.resumeStart(.success("thread"))
        _ = await client.waitForTurn()
        await client.resumeTurn(.success("turn"))
        guard await sending.value else { throw CodexFailure("The session didn't resume.") }
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for the session.") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
