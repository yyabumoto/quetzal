import Foundation
import Synchronization

nonisolated struct NameGenerator: Sendable {
    private let environment: [String: String]

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.environment = environment
    }

    /// Runs the CLI once and returns its name proposal. If the task is canceled, stops the child process and throws CancellationError.
    func propose(_ request: NamingRequest) async throws -> NameProposal {
        try Task.checkCancellation()
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        // Use an empty working folder, separate from the prompt and output files, so the CLI has no files to read.
        let work = folder.appendingPathComponent("work", isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let prompt = folder.appendingPathComponent("prompt")
        try Data(request.prompt.utf8).write(to: prompt)
        let schema = folder.appendingPathComponent("schema.json")
        try Data(NameFormat.schema.utf8).write(to: schema)
        let output = folder.appendingPathComponent("last-message.json")
        let environment = NamingCLI.environment(environment, executable: request.executable)

        var disabledServers: [String] = []
        if request.provider == .codex {
            do {
                let list = try await run(request.executable, NamingCLI.codexServerListArguments, input: nil,
                                         folder: folder, work: work, environment: environment)
                if list.status == 0 { disabledServers = NamingCLI.enabledServers(in: list.stdout) }
            } catch is NamingFailure {}
        }
        let arguments = NamingCLI.arguments(for: request, schema: schema, output: output, disabledServers: disabledServers)
        let result = try await run(request.executable, arguments, input: prompt,
                                   folder: folder, work: work, environment: environment)
        guard result.status == 0 else { throw NamingFailure.exit(result.status) }
        return try NamingCLI.proposal(provider: request.provider, stdout: result.stdout,
                                      output: try? Data(contentsOf: output))
    }

    private func run(
        _ executable: URL, _ arguments: [String], input: URL?, folder: URL, work: URL, environment: [String: String]
    ) async throws -> (status: Int32, stdout: Data) {
        let outputURL = folder.appendingPathComponent(UUID().uuidString)
        try Data().write(to: outputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        let stdin = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? stdin?.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = work
        process.environment = environment
        process.standardInput = stdin ?? FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let gate = ProcessGate()
        try await withTaskCancellationHandler {
            try gate.launch(process)
            await gate.waitForExit()
        } onCancel: {
            gate.cancel()
        }
        if gate.isCancelled { throw CancellationError() }
        return (process.terminationStatus, try Data(contentsOf: outputURL))
    }
}

/// Orders launching, canceling, and waiting for the exit of a child process.
/// Canceling before launch prevents the launch, canceling after launch always stops the process, and the waiter does not return until the child has been reaped.
nonisolated private final class ProcessGate: Sendable {
    private struct State {
        var cancelled = false
        var process: Process?
        var exited = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    var isCancelled: Bool { state.withLock { $0.cancelled } }

    func launch(_ process: Process) throws {
        process.terminationHandler = { [self] _ in
            let waiter = state.withLock { state in
                state.exited = true
                defer { state.waiter = nil }
                return state.waiter
            }
            waiter?.resume()
        }
        try state.withLock { state throws in
            if state.cancelled { throw CancellationError() }
            do {
                try process.run()
            } catch {
                throw NamingFailure.launch
            }
            state.process = process
        }
    }

    func cancel() {
        let pid: pid_t? = state.withLock { state in
            state.cancelled = true
            guard let process = state.process, !state.exited else { return nil }
            kill(process.processIdentifier, SIGTERM)
            return process.processIdentifier
        }
        guard let pid else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in
            state.withLock { state in
                if !state.exited { kill(pid, SIGKILL) }
            }
        }
    }

    /// Does not return until the child process exits, even inside a canceled task.
    func waitForExit() async {
        await withCheckedContinuation { continuation in
            let exited = state.withLock { state in
                if !state.exited { state.waiter = continuation }
                return state.exited
            }
            if exited { continuation.resume() }
        }
    }
}

nonisolated enum NamingCLI {
    /// Environment for the child process: prepends the executable's folder to PATH in environment, as the existing clients do.
    static func environment(_ environment: [String: String], executable: URL) -> [String: String] {
        var env = environment
        env["PATH"] = ([executable.deletingLastPathComponent().path]
            + (env["PATH"] ?? "").split(separator: ":").map(String.init)).joined(separator: ":")
        return env
    }

    /// Arguments that list MCP servers, run before naming with Codex.
    static let codexServerListArguments = ["--disable", "plugins", "--disable", "apps", "mcp", "list", "--json"]

    /// Returns the enabled MCP servers named `[A-Za-z0-9_-]+` from `codex mcp list --json` output. Empty if the output cannot be read.
    static func enabledServers(in json: Data) -> [String] {
        guard let servers = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else { return [] }
        return servers.compactMap { server in
            guard server["enabled"] as? Bool == true, let name = server["name"] as? String, !name.isEmpty,
                  name.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("a"..."z").contains($0)
                      || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }) else { return nil }
            return name
        }
    }

    /// schema and output are files in the temporary folder. output is where Codex writes with -o.
    /// disabledServers get `-c mcp_servers.<name>.enabled=false` for Codex. Unused for Claude Code.
    static func arguments(for request: NamingRequest, schema: URL, output: URL, disabledServers: [String]) -> [String] {
        var arguments: [String]
        switch request.provider {
        case .claudeCode:
            arguments = ["-p", "--output-format", "json", "--json-schema", NameFormat.schema,
                         "--tools", "", "--safe-mode", "--strict-mcp-config", "--no-session-persistence",
                         "--permission-prompts", "none"]
            if let model = request.model { arguments += ["--model", model] }
        case .codex:
            arguments = ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only", "--color", "never",
                         "--ignore-rules", "--disable", "hooks", "--disable", "plugins", "--disable", "apps"]
            for server in disabledServers { arguments += ["-c", "mcp_servers.\(server).enabled=false"] }
            arguments += ["--output-schema", schema.path, "-o", output.path,
                          "-c", #"approval_policy="never""#, "-c", "features.shell_tool=false",
                          "-c", "project_doc_max_bytes=0", "-c", #"model_reasoning_effort="low""#]
            if let model = request.model { arguments += ["-m", model] }
            arguments.append("-")
        }
        return arguments
    }

    /// Reads structured_output from the stdout JSON for Claude Code, and the output file for Codex.
    static func proposal(provider: Provider, stdout: Data, output: Data?) throws -> NameProposal {
        struct ClaudeResult: Decodable { let structured_output: NameProposal }
        do {
            switch provider {
            case .claudeCode:
                return try JSONDecoder().decode(ClaudeResult.self, from: stdout).structured_output
            case .codex:
                guard let output else { throw NamingFailure.malformed }
                return try JSONDecoder().decode(NameProposal.self, from: output)
            }
        } catch {
            throw NamingFailure.malformed
        }
    }
}

nonisolated enum NamingFailure: Error, Equatable {
    case launch, exit(Int32), malformed, timedOut
}
