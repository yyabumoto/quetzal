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
            Group {
                if let fixture {
                    UIFixtureRoot(fixture: fixture, plugins: delegate.plugins)
                } else {
                    mainContent
                }
            }
            .environment(\.commandKeyboard, delegate.commandKeyboard)
            .environment(\.commandRegistry, delegate.commands)
#else
            mainContent
                .environment(\.commandKeyboard, delegate.commandKeyboard)
                .environment(\.commandRegistry, delegate.commands)
#endif
        }
#if DEBUG
        .windowResizability(fixture == nil ? .automatic : .contentSize)
#endif
        .commands {
            TerminalCommands()
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updates: delegate.updates)
                ReloadPluginsButton(plugins: delegate.plugins)
            }
        }
        Settings {
            SettingsTabs(plugins: delegate.plugins)
                .environment(repositories)
                .environment(delegate.updates)
                .environment(\.commandKeyboard, delegate.commandKeyboard)
        }
    }

    private var mainContent: some View {
        ContentView().environment(repositories).environment(delegate.sessions).environment(delegate.terminals)
    }
}

/// Owns the sessions and terminals, which outlive windows.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let sessions: SessionStore
    let terminals = TerminalStore { ShellConnection() }
    let commands = CommandRegistry()
    /// nil when no plugins are loaded.
    let plugins: PluginHost?
    let updates = AppUpdates.forThisBuild()
    lazy var commandKeyboard = CommandKeyboard(registry: commands)
#if DEBUG
    private var testRunnerExit: (any DispatchSourceProcess)?
#endif

    override init() {
        let process = ProcessInfo.processInfo
        sessions = SessionStore(index: Self.sessionIndex(arguments: process.arguments, environment: process.environment)) {
            ChatSession(restoring: $0, settings: .defaults(for: $0.provider), namer: .live)
        }
        let commands = commands
        plugins = Self.pluginsFolder(for: process).map {
            PluginHost(folder: $0, registry: commands, alerts: PluginAlerts { $0.runModal() })
        }
        super.init()
        plugins?.receiveEvents(from: sessions)
    }

    private static func pluginsFolder(for process: ProcessInfo) -> URL? {
#if DEBUG
        if let fixture = UIFixture(arguments: process.arguments) { return fixture.makePluginsFolder() }
#endif
        return PluginHost.folder(arguments: process.arguments, environment: process.environment)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        commandKeyboard.start()
        updates.start()
        do {
            try commands.registerBuiltIns(CommandContribution(commands: Self.builtInCommands(plugins: plugins)))
        } catch {
            assertionFailure("The built-in commands are invalid: \(error)")
        }
        plugins?.reload()
#if DEBUG
        // An interrupted UI test run never terminates the app it launched. A fixture has nothing to save or stop, so
        // exit without the quit confirmation.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--ui-fixture"), let runner = UIFixture.testRunner(in: arguments) {
            testRunnerExit = UIFixture.onExit(of: runner) { exit(0) }
        }
#endif
    }

    /// Every built-in command. A plugin can invoke each of them.
    static func builtInCommands(plugins: PluginHost?) -> [RegisteredCommand] {
        ApprovalCommands.all + (plugins?.builtInCommands ?? [])
    }

    func applicationWillTerminate(_ notification: Notification) {
        commandKeyboard.stop()
    }

    /// Asks first while a session runs a request or waits for approval, or a command runs in a terminal, then stops
    /// every CLI and shell before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let message = Self.quitMessage(busySessions: sessions.busyCount, busyTerminals: terminals.busyCount) {
            // An alert of its own, because every window may be closed while sessions and terminals keep running.
            let alert = NSAlert()
            alert.messageText = "Quit Quetzal?"
            alert.informativeText = message
            alert.addButton(withTitle: "Quit").hasDestructiveAction = true
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        }
        Task {
            async let sessionsClosed: Void = sessions.closeAll()
            async let terminalsClosed: Void = terminals.closeAll()
            _ = await (sessionsClosed, terminalsClosed)
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// What quitting stops, for its confirmation. nil when it needs none.
    nonisolated static func quitMessage(busySessions: Int, busyTerminals: Int) -> String? {
        var sentences: [String] = []
        if busySessions > 0 {
            sentences.append(busySessions == 1
                ? "A session is running or waiting for approval. Quitting stops it."
                : "\(busySessions) sessions are running or waiting for approval. Quitting stops them.")
        }
        if busyTerminals > 0 {
            sentences.append(busyTerminals == 1
                ? "A command is running in a terminal. Quitting ends it."
                : "Commands are running in \(busyTerminals) terminals. Quitting ends them.")
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// nil, so nothing reads or writes the user's index, for UI fixtures and when hosting unit tests.
    nonisolated static func sessionIndex(arguments: [String], environment: [String: String]) -> SessionIndex? {
        guard !arguments.contains("--ui-fixture"), environment["XCTestConfigurationFilePath"] == nil,
              let url = try? SessionIndex.defaultURL() else { return nil }
        return SessionIndex(url: url)
    }
}
