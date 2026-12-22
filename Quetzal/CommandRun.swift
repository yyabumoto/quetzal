import Foundation
import Observation

/// The end of a command's output, as the terminal shows it.
nonisolated struct CommandOutput: Equatable, Sendable {
    static let limit = 30_000
    var text = ""
    /// Whether earlier output is left out.
    var isShortened = false
}

/// One execution of a command block.
@MainActor @Observable
final class CommandRun: Identifiable {
    enum State: Equatable {
        case running
        case finished(ShellExit)
        /// Ended by Quetzal: with Stop, or because its session closed.
        case stopped
        case failed(reason: String)
    }

    /// What happens to the result of a finished command.
    enum Delivery: Equatable {
        case none, afterRequest, withNextMessage, sent
    }

    /// How often output is read while the command writes.
    private static let updateInterval = Duration.milliseconds(250)

    let id = UUID()
    let block: CommandBlock
    private(set) var state = State.running
    /// Stop was clicked and the processes are still ending.
    private(set) var isStopping = false
    /// Set only by ChatSession.
    var delivery = Delivery.none
    /// Counts the session's finished commands in the order they ended. Set only by ChatSession.
    @ObservationIgnored var endOrder = 0
    private(set) var output = CommandOutput()
    /// nil once the command ended.
    private(set) var terminal: WorktreeTerminal?
    @ObservationIgnored private let onEnd: (CommandRun) -> Void
    @ObservationIgnored private var stopping: Task<Void, Never>?
    @ObservationIgnored private var update: Task<Void, Never>?
    @ObservationIgnored private var lastUpdate: ContinuousClock.Instant?

    /// Starts the command. onEnd is called once when it ended by itself.
    init(block: CommandBlock, worktree: URL, connection: any TerminalConnection, onEnd: @escaping (CommandRun) -> Void) {
        self.block = block
        self.onEnd = onEnd
        let terminal = WorktreeTerminal(worktree: worktree, repository: nil, connection: connection,
                                        onOutput: { [weak self] in self?.scheduleUpdate() },
                                        onExit: { [weak self] in self?.end($0) })
        if case .failed(let error) = terminal.state {
            state = .failed(reason: error.reason)
        } else {
            self.terminal = terminal
        }
    }

    /// Ends the command and the processes it started, and returns the task that does so. Does nothing after it ended.
    @discardableResult
    func stop() -> Task<Void, Never> {
        if let stopping { return stopping }
        guard state == .running, let terminal else { return Task {} }
        isStopping = true
        readLastOutput()
        let task = Task {
            await terminal.close()
            self.terminal = nil
            isStopping = false
            state = .stopped
        }
        stopping = task
        return task
    }

    /// nil while running and when it couldn't start.
    var statusText: String? {
        switch state {
        case .running, .failed: return nil
        case .stopped: return "Stopped. The result wasn't sent."
        case .finished(let exit):
            switch delivery {
            case .none, .sent: return exit.resultText
            case .afterRequest: return exit.resultText + ". The result will be sent after the current request."
            case .withNextMessage: return exit.resultText + ". The result will be sent with your next message."
            }
        }
    }

    /// What the agent is told. nil unless the command finished.
    var result: CommandResultMessage.Result? {
        guard case .finished(let exit) = state else { return nil }
        return CommandResultMessage.Result(script: block.script, title: block.title, exit: exit, output: output)
    }

    private func end(_ exit: ShellExit) {
        guard state == .running, stopping == nil else { return }
        readLastOutput()
        terminal = nil
        state = .finished(exit)
        onEnd(self)
    }

    private func scheduleUpdate() {
        guard update == nil, state == .running, stopping == nil else { return }
        update = Task { [weak self, lastUpdate] in
            if let lastUpdate { try? await Task.sleep(until: lastUpdate + Self.updateInterval) }
            guard !Task.isCancelled, let self else { return }
            readOutput()
            update = nil
        }
    }

    private func readLastOutput() {
        update?.cancel()
        readOutput()
    }

    private func readOutput() {
        guard let terminal else { return }
        let output = terminal.view.output(limit: CommandOutput.limit)
        if output != self.output { self.output = output }
        lastUpdate = .now
    }
}

nonisolated enum CommandResultMessage {
    struct Result: Equatable, Sendable {
        let script: String
        let title: String
        let exit: ShellExit
        let output: CommandOutput
    }

    /// The message the agent receives. text is what the user typed, if anything.
    static func message(_ results: [Result], text: String?) -> String {
        (results.map(message) + [text].compactMap { $0 }).joined(separator: "\n\n")
    }

    /// The lines the chat shows for it.
    static func summary(_ results: [Result], text: String?) -> String {
        let lines = results.map { result in
            let exit = switch result.exit {
            case .status(let status): "exit code \(status)"
            case .signal(let signal): "signal \(signal)"
            }
            return "Sent the result of “\(result.title)” (\(exit))."
        }.joined(separator: "\n")
        return [lines.isEmpty ? nil : lines, text].compactMap { $0 }.joined(separator: "\n\n")
    }

    private static func message(_ result: Result) -> String {
        "I ran this command in the worktree, outside your sandbox:\n\n\(fenced(result.script, tag: "bash"))\n\n"
            + "\(result.exit.resultText). \(message(result.output))"
    }

    private static func message(_ output: CommandOutput) -> String {
        guard output.isShortened else {
            return output.text.isEmpty ? "It printed no output." : "Output:\n\n\(fenced(output.text))"
        }
        // The terminal's scrollback can leave out earlier output below the limit.
        let part = output.text.count < CommandOutput.limit ? ""
            : "only the last \(CommandOutput.limit.formatted(.number.locale(Locale(identifier: "en_US")))) characters; "
        return "Output (\(part)earlier output was left out):\n\n\(fenced(output.text))"
    }

    /// text in a code block that nothing in text can close.
    private static func fenced(_ text: String, tag: String = "") -> String {
        var longest = 0, run = 0
        for character in text.utf8 {
            run = character == UInt8(ascii: "`") ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\(tag)\n\(text)\n\(fence)"
    }
}
