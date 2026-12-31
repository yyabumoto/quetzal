import Foundation
@testable import Quetzal

/// An AgentClient whose start, resume, startTurn, and setPermissionMode wait until the test resumes them with a result.
/// resume is answered with resumeStart, like start.
actor ControlledAgentClient: AgentClient {
    nonisolated let events: AsyncThrowingStream<AgentEvent, Error>
    private let stream: AsyncThrowingStream<AgentEvent, Error>.Continuation
    private var startCall: CheckedContinuation<String, Error>?
    private var turnCall: CheckedContinuation<String, Error>?
    private var startedWorktree: URL?
    /// Every text startTurn was called with.
    private(set) var sentTexts: [String] = []
    private var startWaiters: [CheckedContinuation<URL?, Never>] = []
    private var turnWaiters: [CheckedContinuation<String?, Never>] = []
    /// Every mode setPermissionMode was called with.
    private(set) var requestedModes: [String] = []
    private var modeCalls: [CheckedContinuation<Void, Error>] = []
    private var modeWaiters: [(count: Int, call: CheckedContinuation<[String], Never>)] = []
    private(set) var isClosed = false
    /// The thread resume was called with.
    private(set) var resumedThread: String?
    /// The settings start or resume was called with.
    private(set) var startedSettings: ModelSettings?

    struct Answer: Equatable {
        let request: ApprovalRequest
        let allow: Bool
    }
    /// Everything answer was called with. Unlike a CLI's client, it doesn't refuse outdated or incomplete requests, so a
    /// test sees when a check before it is missing.
    private(set) var answers: [Answer] = []
    private var holdsAnswers = false
    private var answerCalls: [CheckedContinuation<Void, Error>] = []

    init() {
        (events, stream) = AsyncThrowingStream.makeStream()
    }

    func start(worktree: URL, settings: ModelSettings) async throws -> String {
        guard !isClosed else { throw CancellationError() }
        startedWorktree = worktree
        startedSettings = settings
        for waiter in startWaiters { waiter.resume(returning: worktree) }
        startWaiters.removeAll()
        return try await withCheckedThrowingContinuation { startCall = $0 }
    }

    func resume(threadID: String, worktree: URL, settings: ModelSettings) async throws -> String {
        guard !isClosed else { throw CancellationError() }
        resumedThread = threadID
        startedWorktree = worktree
        startedSettings = settings
        for waiter in startWaiters { waiter.resume(returning: worktree) }
        startWaiters.removeAll()
        return try await withCheckedThrowingContinuation { startCall = $0 }
    }

    func startTurn(threadID: String, text: String, settings: ModelSettings) async throws -> String {
        guard !isClosed else { throw CancellationError() }
        sentTexts.append(text)
        for waiter in turnWaiters { waiter.resume(returning: text) }
        turnWaiters.removeAll()
        return try await withCheckedThrowingContinuation { turnCall = $0 }
    }

    func setPermissionMode(_ mode: String) async throws {
        guard !isClosed else { throw CancellationError() }
        requestedModes.append(mode)
        let ready = modeWaiters.filter { $0.count <= requestedModes.count }
        modeWaiters.removeAll { $0.count <= requestedModes.count }
        for waiter in ready { waiter.call.resume(returning: requestedModes) }
        try await withCheckedThrowingContinuation { modeCalls.append($0) }
    }

    func interrupt(threadID: String, turnID: String) async throws {}

    func answer(_ request: ApprovalRequest, allow: Bool) async throws {
        answers.append(Answer(request: request, allow: allow))
        guard holdsAnswers else { return }
        try await withCheckedThrowingContinuation { answerCalls.append($0) }
    }

    /// Makes each later answer wait for resumeAnswer, also after close.
    func holdAnswers() { holdsAnswers = true }

    /// Returns the answer call that has waited longest. Does nothing if none is waiting.
    func resumeAnswer(_ result: Result<Void, Error>) {
        guard !answerCalls.isEmpty else { return }
        answerCalls.removeFirst().resume(with: result)
    }

    /// Returns the worktree start or resume was called with, waiting until it is called. nil if the client closed first.
    func waitForStart() async -> URL? {
        if let startedWorktree { return startedWorktree }
        if isClosed { return nil }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    /// Returns the text startTurn was called with, waiting until it is called. nil if the client closed first.
    func waitForTurn() async -> String? {
        if let sentText = sentTexts.last { return sentText }
        if isClosed { return nil }
        return await withCheckedContinuation { turnWaiters.append($0) }
    }

    /// Returns the waiting start call. Does nothing if none is waiting.
    func resumeStart(_ result: Result<String, Error>) {
        let call = startCall
        startCall = nil
        call?.resume(with: result)
    }

    /// Returns the waiting startTurn call. Does nothing if none is waiting.
    func resumeTurn(_ result: Result<String, Error>) {
        let call = turnCall
        turnCall = nil
        call?.resume(with: result)
    }

    /// Returns requestedModes once it has count modes, or as it is if the client closed first.
    func waitForModes(_ count: Int) async -> [String] {
        if requestedModes.count >= count || isClosed { return requestedModes }
        return await withCheckedContinuation { modeWaiters.append((count, $0)) }
    }

    /// Returns the setPermissionMode call that has waited longest. Does nothing if none is waiting.
    func resumeMode(_ result: Result<Void, Error>) {
        guard !modeCalls.isEmpty else { return }
        modeCalls.removeFirst().resume(with: result)
    }

    nonisolated func emit(_ event: AgentEvent) {
        stream.yield(event)
    }

    nonisolated func finish(throwing error: Error?) {
        stream.finish(throwing: error)
    }

    func close() async {
        isClosed = true
        resumeStart(.failure(CancellationError()))
        resumeTurn(.failure(CancellationError()))
        while !modeCalls.isEmpty { resumeMode(.failure(CancellationError())) }
        for waiter in modeWaiters { waiter.call.resume(returning: requestedModes) }
        modeWaiters.removeAll()
        for waiter in startWaiters { waiter.resume(returning: nil) }
        startWaiters.removeAll()
        for waiter in turnWaiters { waiter.resume(returning: nil) }
        turnWaiters.removeAll()
        stream.finish()
    }
}
