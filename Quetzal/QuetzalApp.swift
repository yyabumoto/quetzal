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
                ContentView().environment(repositories).environment(delegate.sessions)
            }
#else
            ContentView().environment(repositories).environment(delegate.sessions)
#endif
        }
#if DEBUG
        .windowResizability(fixture == nil ? .automatic : .contentSize)
#endif
        Settings { SettingsView() }
    }
}

/// Owns the sessions, which outlive windows.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let sessions: SessionStore

    override init() {
        let process = ProcessInfo.processInfo
        sessions = SessionStore(index: Self.sessionIndex(arguments: process.arguments, environment: process.environment)) {
            ChatSession(restoring: $0, settings: .defaults(for: $0.provider), namer: .live)
        }
        super.init()
    }

    /// nil, so nothing reads or writes the user's index, for UI fixtures and when hosting unit tests.
    nonisolated static func sessionIndex(arguments: [String], environment: [String: String]) -> SessionIndex? {
        guard !arguments.contains("--ui-fixture"), environment["XCTestConfigurationFilePath"] == nil,
              let url = try? SessionIndex.defaultURL() else { return nil }
        return SessionIndex(url: url)
    }
}
