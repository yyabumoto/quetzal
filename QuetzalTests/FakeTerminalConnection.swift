import Foundation
@testable import Quetzal

/// A TerminalConnection whose output and exit the test decides.
final class FakeTerminalConnection: TerminalConnection {
    var startError: TerminalStartError?
    var hasRunningCommand = false
    /// Keeps close from returning until release is called.
    var holdsClose = false
    private(set) var directory: URL?
    private(set) var isClosed = false
    private(set) var sent: [UInt8] = []
    private var output: ((ArraySlice<UInt8>) -> Void)?
    private var exit: ((ShellExit) -> Void)?
    private var held: CheckedContinuation<Void, Never>?

    func start(in directory: URL, size: TerminalSize, output: @escaping (ArraySlice<UInt8>) -> Void,
               exit: @escaping (ShellExit) -> Void) throws(TerminalStartError) {
        self.directory = directory
        if let startError { throw startError }
        self.output = output
        self.exit = exit
    }

    func write(_ text: String) { output?(ArraySlice(Data(text.utf8))) }
    func end(_ result: ShellExit) { exit?(result) }
    func send(_ data: ArraySlice<UInt8>) { sent += data }
    func resize(_ size: TerminalSize) {}

    func close() async {
        if holdsClose { await withCheckedContinuation { held = $0 } }
        isClosed = true
    }

    func release() {
        held?.resume()
        held = nil
    }
}
