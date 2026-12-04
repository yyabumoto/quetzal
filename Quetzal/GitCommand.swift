import Foundation

nonisolated struct GitOutput: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data

    /// The first stderr line that starts with "fatal: " or "error: ", or else the last non-empty line, trimmed. nil if stderr has no text.
    var errorLine: String? {
        let lines = String(decoding: stderr, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return lines.first { $0.hasPrefix("fatal: ") || $0.hasPrefix("error: ") } ?? lines.last
    }
}

nonisolated enum GitCommandError: LocalizedError, Equatable {
    case unavailable

    var errorDescription: String? {
        "Could not run Git. Check that Command Line Tools are installed."
    }
}

nonisolated enum GitCommand {
    enum Cancellation: Sendable {
        /// When canceled, waits for the child to exit and then throws CancellationError. For local writes.
        case finish
        /// When canceled, stops the child through ProcessGate. For fetch.
        case terminate
    }

    /// Runs `/usr/bin/git -C <folder> <arguments>` off the caller's actor. Throws GitCommandError.unavailable when Git can't be launched.
    /// A nonzero exit status does not throw; the caller decides what it means.
    static func run(
        _ arguments: [String], in folder: URL, environment extra: [String: String] = [:],
        cancellation: Cancellation = .finish
    ) async throws -> GitOutput {
        try Task.checkCancellation()
        let gate = ProcessGate()
        let worker = Task.detached(priority: .userInitiated) {
            try await execute(arguments, in: folder, environment: extra, gate: gate)
        }
        let output = try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            if cancellation == .terminate { gate.cancel() }
        }
        try Task.checkCancellation()
        return output
    }

    private static func execute(
        _ arguments: [String], in folder: URL, environment extra: [String: String], gate: ProcessGate
    ) async throws -> GitOutput {
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temporary) }

        let outputURL = temporary.appendingPathComponent("stdout")
        let errorURL = temporary.appendingPathComponent("stderr")
        try Data().write(to: outputURL)
        try Data().write(to: errorURL)
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        let error = try FileHandle(forWritingTo: errorURL)
        defer { try? error.close() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
            .merging(extra) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        do {
            try gate.launch(process)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GitCommandError.unavailable
        }
        await gate.waitForExit()
        if gate.isCancelled { throw CancellationError() }
        return GitOutput(status: process.terminationStatus,
                         stdout: try Data(contentsOf: outputURL), stderr: try Data(contentsOf: errorURL))
    }
}
