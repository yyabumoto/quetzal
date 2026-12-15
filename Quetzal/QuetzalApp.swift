import AppKit
import SwiftUI

@main
struct QuetzalApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var repositories = RepositoryList()
#if DEBUG
    private let fixture = UIFixture(arguments: ProcessInfo.processInfo.arguments)
#endif

    var body: some Scene {
        WindowGroup {
#if DEBUG
            if let fixture {
                UIFixtureRoot(fixture: fixture)
            } else {
                ContentView().environment(repositories).environment(delegate.sessions).environment(delegate.terminals)
            }
#else
            ContentView().environment(repositories).environment(delegate.sessions).environment(delegate.terminals)
#endif
        }
#if DEBUG
        .windowResizability(fixture == nil ? .automatic : .contentSize)
#endif
        .commands { TerminalCommands() }
        Settings { SettingsView() }
    }
}

/// Owns the sessions and terminals, which outlive windows.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let sessions: SessionStore
    let terminals = TerminalStore { ShellConnection() }

    override init() {
        let process = ProcessInfo.processInfo
        sessions = SessionStore(index: Self.sessionIndex(arguments: process.arguments, environment: process.environment)) {
            ChatSession(restoring: $0, settings: .defaults(for: $0.provider), namer: .live)
        }
        super.init()
    }

    /// Asks first while a session runs a request or waits for approval, then stops every CLI before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let busy = sessions.busyCount
        if busy > 0 {
            // An alert of its own, because every window may be closed while sessions keep running.
            let alert = NSAlert()
            alert.messageText = "Quit Quetzal?"
            alert.informativeText = busy == 1
                ? "A session is running or waiting for approval. Quitting stops it."
                : "\(busy) sessions are running or waiting for approval. Quitting stops them."
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        Task {
            await sessions.closeAll()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// nil, so nothing reads or writes the user's index, for UI fixtures and when hosting unit tests.
    nonisolated static func sessionIndex(arguments: [String], environment: [String: String]) -> SessionIndex? {
        guard !arguments.contains("--ui-fixture"), environment["XCTestConfigurationFilePath"] == nil,
              let url = try? SessionIndex.defaultURL() else { return nil }
        return SessionIndex(url: url)
    }
}
