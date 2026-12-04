import Foundation
import Synchronization

nonisolated enum ChildProcess {
    static func find(_ name: String) -> URL? {
        let manager = FileManager.default
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let dirs = path.split(separator: ":").map(String.init) + [
            manager.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin"
        ]
        return dirs.lazy.filter { $0.hasPrefix("/") }.map {
            URL(fileURLWithPath: $0).appendingPathComponent(name)
        }.first(where: { isExecutable($0) })
    }

    static func isExecutable(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
    }

    static func readChunk(_ output: FileHandle, child: Process, queue: DispatchQueue) async -> Data? {
        await withCheckedContinuation { continuation in
            queue.async {
                var descriptor = pollfd(fd: output.fileDescriptor, events: Int16(POLLIN), revents: 0)
                let ready = poll(&descriptor, 1, 200)
                if ready == 0 {
                    // 子孫が stdout を継承していても、直接の子が終了したら読み取りを終える。
                    return continuation.resume(returning: child.isRunning ? Data() : nil)
                }
                if ready < 0 { return continuation.resume(returning: errno == EINTR ? Data() : nil) }
                var bytes = [UInt8](repeating: 0, count: 16384)
                let count = Darwin.read(output.fileDescriptor, &bytes, bytes.count)
                if count < 0 && errno == EINTR { return continuation.resume(returning: Data()) }
                continuation.resume(returning: count > 0 ? Data(bytes.prefix(count)) : nil)
            }
        }
    }
}

/// Orders launching, canceling, and waiting for the exit of a child process.
/// Canceling before launch prevents the launch, canceling after launch always stops the process, and the waiter does not return until the child has been reaped.
nonisolated final class ProcessGate: Sendable {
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
            try process.run()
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
