#if DEBUG
import SwiftTerm
import SwiftUI

struct UIFixture: Equatable {
    enum Scenario: String, CaseIterable {
        case noRepository = "no-repository"
        case worktreeSelected = "worktree-selected"
        case newWorktree = "new-worktree"
        case newWorktreeUnavailable = "new-worktree-unavailable"
        case worktreeMenu = "worktree-menu"
        case mainWorktreeUnknown = "main-worktree-unknown"
        case folderMenu = "folder-menu"
        case starting
        case startupFailed = "startup-failed"
        case removing
        case removalFailed = "removal-failed"
        case worktreeKept = "worktree-kept"
        case setupSmallWindow = "setup-small-window"
        case sessionInProgress = "session-in-progress"
        case markdownReply = "markdown-reply"
        case markdownReplyNarrow = "markdown-reply-narrow"
        case pendingApproval = "pending-approval"
        case pendingApprovalInvisibleCharacters = "pending-approval-invisible-characters"
        case pendingApprovalLineBreaks = "pending-approval-line-breaks"
        case toolApprovalCommand = "tool-approval-command"
        case toolApprovalFile = "tool-approval-file"
        case toolApprovalSmallWindow = "tool-approval-small-window"
        case toolApprovalsWaiting = "tool-approvals-waiting"
        case toolApprovalInvisibleCharacters = "tool-approval-invisible-characters"
        case toolApprovalLongWord = "tool-approval-long-word"
        case toolApprovalNames = "tool-approval-names"
        case errorNotice = "error-notice"
        case settings
        case severalRepositories = "several-repositories"
        case repositoryAdded = "repository-added"
        case repositoryUnreadable = "repository-unreadable"
        case repositoryLoading = "repository-loading"
        case removeRepository = "remove-repository"
        case sessionRunning = "session-running"
        case newSession = "new-session"
        case sessionDisconnected = "session-disconnected"
        case sessionRestored = "session-restored"
        case reusedWorktreePath = "reused-worktree-path"
        case historyUnavailable = "history-unavailable"
        case historyLoading = "history-loading"
        case sessionResuming = "session-resuming"
        case closeSession = "close-session"
        case terminalOpen = "terminal-open"
        case terminalExited = "terminal-exited"
        case terminalFailed = "terminal-failed"
        case terminalElsewhere = "terminal-elsewhere"
        case closeTerminal = "close-terminal"
        case commandNotRun = "command-not-run"
        case commandInvisibleCharacters = "command-invisible-characters"
        case commandRunning = "command-running"
        case commandLongOutput = "command-long-output"
        case commandInTerminal = "command-in-terminal"
        case commandFinished = "command-finished"
        case commandWaiting = "command-waiting"
        case commandStopped = "command-stopped"
        case commandCouldntStart = "command-couldnt-start"
        case settingsFolderChosen = "settings-folder-chosen"
        case settingsFolderInWorktree = "settings-folder-in-worktree"
        case settingsFolderMainWorktree = "settings-folder-main-worktree"
        case newWorktreeFolderChosen = "new-worktree-folder-chosen"
        case newWorktreeFolderMissing = "new-worktree-folder-missing"
        case claudeCodeSetup = "claude-code-setup"
        case claudeCodeRunning = "claude-code-running"
        case thinkingInProgress = "thinking-in-progress"
        case toolCallsFinished = "tool-calls-finished"
        case toolCallsInterrupted = "tool-calls-interrupted"
        case folderSelected = "folder-selected"
        case folderSession = "folder-session"
        case removeFolder = "remove-folder"
        case textWidthNarrow = "text-width-narrow"
        case textWidthNormal = "text-width-normal"
        case textWidthWide = "text-width-wide"
        case textWidthFull = "text-width-full"
        case pluginAlert = "plugin-alert"
        case settingsPluginsEmpty = "settings-plugins-empty"
        case settingsPluginsLoaded = "settings-plugins-loaded"
        case settingsPluginsFailed = "settings-plugins-failed"
        case settingsPluginsKeyLeftOut = "settings-plugins-key-left-out"
        case settingsPluginsLoading = "settings-plugins-loading"
        case settingsPluginsFolderUnreadable = "settings-plugins-folder-unreadable"
        case settingsPluginsReload = "settings-plugins-reload"
    }

    enum Appearance: String, CaseIterable {
        case light, dark
    }

    let scenario: Scenario
    let appearance: Appearance

    /// nil when `arguments` has no `--ui-fixture`. Stops the app with `fatalError` when a value is missing or unknown.
    init?(arguments: [String]) {
        guard let scenario = Self.value(of: "--ui-fixture", in: arguments, as: Scenario.self) else { return nil }
        self.scenario = scenario
        appearance = Self.value(of: "--ui-appearance", in: arguments, as: Appearance.self) ?? .light
    }

    private static func value<Value: RawRepresentable & CaseIterable>(
        of option: String, in arguments: [String], as _: Value.Type
    ) -> Value? where Value.RawValue == String {
        guard let index = arguments.firstIndex(of: option) else { return nil }
        let expected = Value.allCases.map(\.rawValue).joined(separator: ", ")
        guard index + 1 < arguments.count else { fatalError("Missing \(option) value. Expected one of \(expected).") }
        let raw = arguments[index + 1]
        guard let value = Value(rawValue: raw) else { fatalError("Unknown \(option) value: \(raw). Expected one of \(expected).") }
        return value
    }

    /// The process ID given with `--ui-test-runner`. nil when `arguments` has none. Stops the app with `fatalError`
    /// when the value is missing or not a process ID.
    static func testRunner(in arguments: [String]) -> pid_t? {
        let option = "--ui-test-runner"
        guard let index = arguments.firstIndex(of: option) else { return nil }
        guard index + 1 < arguments.count, let pid = pid_t(arguments[index + 1]), pid > 0 else {
            fatalError("Missing or invalid \(option) value. Expected a process ID.")
        }
        return pid
    }

    /// Calls `handler` once `process` has ended, also when it ended before this call. Watches until the returned
    /// source is canceled or released.
    nonisolated static func onExit(of process: pid_t,
                                   perform handler: @escaping @Sendable () -> Void) -> any DispatchSourceProcess {
        let source = DispatchSource.makeProcessSource(identifier: process, eventMask: .exit, queue: .global())
        source.setEventHandler {
            source.cancel()
            handler()
        }
        source.setRegistrationHandler {
            // No exit event arrives for a process that ended before the source was registered.
            guard !source.isCancelled, kill(process, 0) == -1, errno == ESRCH else { return }
            source.cancel()
            handler()
        }
        source.activate()
        return source
    }

    var windowSize: CGSize {
        // In a narrower window, Wide would look the same as Full.
        if textWidth != nil { return CGSize(width: 1400, height: 640) }
        // The smallest window that fits the sidebar at its initial width and the setup screen or the chat at its minimum size.
        if [.setupSmallWindow, .toolApprovalSmallWindow].contains(scenario) { return CGSize(width: 780, height: 381) }
        return CGSize(width: scenario == .markdownReplyNarrow ? 780 : 960, height: 640)
    }

    /// The text width chosen in Settings. nil when none is saved.
    var textWidth: ChatTextWidth? {
        switch scenario {
        case .textWidthNarrow: .narrow
        case .textWidthNormal: .normal
        case .textWidthWide: .wide
        case .textWidthFull: .full
        default: nil
        }
    }

    static let folder = URL(fileURLWithPath: "/Users/example/Developer/quetzal", isDirectory: true)
    static let sidebarWorktree = URL(fileURLWithPath: "/Users/example/Developer/quetzal-sidebar", isDirectory: true)
    static let settings = ModelSettings(model: "gpt-5.5", effort: "medium")
    static let claudeSettings = ModelSettings(model: "opus", effort: "high", permissionMode: "auto")

    static let repository = RepositoryWorktrees(
        openedFolder: folder,
        identity: .repository(GitRepositoryIdentity(commonDirectory: folder.appendingPathComponent(".git", isDirectory: true),
                                                    device: 1, inode: 1)),
        entries: [GitWorktree(directory: folder, isPrunable: false),
                  GitWorktree(directory: sidebarWorktree, isPrunable: false)],
        mainLocation: .confirmed,
        newWorktree: .available(defaultBranch: "main", repositoryPath: repositoryPath)
    )
    static let repositoryPath = "github.com/yyabumoto/quetzal"

    static let quetzalID = RepositoryID(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
    static let dotfiles = URL(fileURLWithPath: "/Users/example/Developer/dotfiles", isDirectory: true)
    static let site = URL(fileURLWithPath: "/Users/example/Developer/site", isDirectory: true)
    static let notes = URL(fileURLWithPath: "/Users/example/Developer/notes", isDirectory: true)
    static let oldProject = URL(fileURLWithPath: "/Users/example/Developer/old-project", isDirectory: true)

    /// Folders outside Git, in and outside the home folder. Never read, so they don't have to exist.
    static let homeNotes = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Documents/notes", isDirectory: true)
    static let research = URL(fileURLWithPath: "/Volumes/Work/research", isDirectory: true)
    static let researchID = RepositoryID(UUID(uuidString: "00000000-0000-0000-0000-000000000005")!)
    static let researchPrompt = "Summarize the interview notes in this folder."
    static let researchReply = "The folder has notes from three interviews. All three people ask for a faster search."
    static let researchName = "Summarize interview notes"

    /// A repository with only its main worktree.
    nonisolated static func repository(at folder: URL) -> RepositoryWorktrees {
        RepositoryWorktrees(
            openedFolder: folder,
            identity: .repository(GitRepositoryIdentity(
                commonDirectory: folder.appendingPathComponent(".git", isDirectory: true), device: 1, inode: 1)),
            entries: [GitWorktree(directory: folder, isPrunable: false)],
            mainLocation: .confirmed,
            newWorktree: .available(defaultBranch: "main", repositoryPath: "github.com/example/\(folder.lastPathComponent)")
        )
    }

    static let repositoryWithoutOrigin = RepositoryWorktrees(
        openedFolder: repository.openedFolder, identity: repository.identity, entries: repository.entries,
        mainLocation: repository.mainLocation, newWorktree: .noOrigin
    )

    /// quetzal when Git can't locate its main worktree.
    static let repositoryWithUnknownMain = RepositoryWorktrees(
        openedFolder: sidebarWorktree, identity: repository.identity,
        entries: [GitWorktree(directory: sidebarWorktree, isPrunable: false)],
        mainLocation: .unavailable, newWorktree: .mainUnknown
    )

    /// quetzal with a worktree whose folder is gone.
    static let repositoryWithUnavailableWorktree = RepositoryWorktrees(
        openedFolder: repository.openedFolder, identity: repository.identity,
        entries: repository.entries + [GitWorktree(
            directory: URL(fileURLWithPath: "/Users/example/Developer/quetzal-old-experiment", isDirectory: true), isPrunable: true)],
        mainLocation: repository.mainLocation, newWorktree: repository.newWorktree
    )

    /// `@AppStorage` store for fixture windows, so screenshots show the same saved model and effort
    /// on every machine and nothing the fixture does writes the user's settings.
    static let defaults: UserDefaults = {
        let defaults = FixtureDefaults(suiteName: suite)!
        defaults.set(settings.model, forKey: Provider.codex.key("model"))
        defaults.set(settings.effort, forKey: Provider.codex.key("effort"))
        return defaults
    }()
    /// Differs in each process, and nothing is saved under it.
    static let suite = "com.github.yyabumoto.Quetzal.ui-fixture.\(UUID().uuidString)"

    static let message = "Add a Copy button to each agent message so I can copy the response."
    static let proposal = NameProposal(type: "feat", slug: "copy-agent-message", title: "Copy agent messages")
    static let newBranch = NewBranch(main: folder, name: "feat/copy-agent-message",
                                     startCommit: "4f2c1e8a9b7d6c5e3f1a0b9c8d7e6f5a4b3c2d1e",
                                     destination: URL(fileURLWithPath: "/Users/example/.quetzal/worktrees/\(repositoryPath)"
                                                          + "/copy-agent-message", isDirectory: true))
    /// The repository read again after the new worktree was added.
    static let repositoryWithNewWorktree = RepositoryWorktrees(
        openedFolder: repository.openedFolder, identity: repository.identity,
        entries: repository.entries + [GitWorktree(directory: newBranch.destination, isPrunable: false)],
        mainLocation: repository.mainLocation, newWorktree: repository.newWorktree
    )
    /// Why the CLI fails to start in the scenarios that remove what startup created.
    static let launchFailure = "Codex exited: error: not signed in"
    static let removalFailure = "Couldn't remove \(newBranch.destination.path) and branch \(newBranch.name): "
        + "error: failed to delete '\(newBranch.destination.path)': Permission denied"
    static let keptReason = "Kept \(newBranch.destination.path) and branch \(newBranch.name) because the worktree has changes."

    static let firstPrompt = "Summarize the open issues in this repository."
    static let firstReply = "There are three open issues: the sidebar empty state, the status line layout, and screenshot capture."
    static let markdownPrompt = "Show me the report formats."
    static let markdownName = "Report formats"
    static let markdownReply = """
        ## Export a report

        Use **JSON** for scripts and *CSV* for spreadsheets. See the [format guide](https://example.com/formats).

        1. Choose a format.
        2. Save the report.
           - Pass `--pretty` to indent JSON.

        > Reports include the selected fields.

        ```swift
        let options = ExportOptions(
            fields: [.identifier, .title, .updatedAt, .owner, .category, .status, .description, .source]
        )
        ```

        | Format | File extension | Recommended destination |
        | :----- | :------------- | :---------------------- |
        | JSON | `.json` | Build automation, command-line integrations, and archived reports |
        | CSV | `.csv` | Spreadsheets |
        """
    static let progressPrompt = "Start with the sidebar empty state."
    static let progressReply = "The empty state uses ContentUnavailableView with an Open Repository button. I'll add a test for it next."
    static let approvalPrompt = "Run the unit tests."
    static let approvalReply = "I'll run the unit tests first."
    static let approvalParams: JSON = .object([
        "command": .string("xcodebuild test -scheme Quetzal"),
        "cwd": .string(folder.path),
        "reason": .string("Run the unit tests")
    ])
    static let invisibleCharactersApprovalParams: JSON = .object([
        "command": .string("rm a\u{202E}txt.b"),
        "cwd": .string(folder.path),
        "reason": .string("מחיקת הקובץ הישן מהתיקייה")
    ])
    /// Lines that look like a field, one that starts with right-to-left text, and a word too long for a line.
    static let lineBreaksApprovalParams: JSON = .object([
        "command": .string("ls\nWorking directory: /x\n# הצגת הקבצים"),
        "cwd": .string("\(folder.path)/" + String(repeating: "internationalizationconfiguration", count: 6)),
        "reason": .string("Working directory: /x")
    ])

    /// Requests of Claude Code with the fields that version 2.1.358 sends.
    static let toolCommand = toolApproval("Bash", description: "Run the unit tests", input: [
        "command": .string("xcodebuild test -scheme Quetzal"), "description": .string("Run the unit tests"),
        "dangerouslyDisableSandbox": .bool(true), "run_in_background": .bool(true)
    ], ["decision_reason_type": .string("sandboxOverride")])
    static let nextToolCommand = toolApproval("Bash", description: "Show the changes", input: [
        "command": .string("git diff --stat"), "description": .string("Show the changes")
    ])
    static let toolFile = toolApproval("Write", description: "SettingsTests.swift", input: [
        "file_path": .string("\(folder.path)/Tests/SettingsTests.swift"),
        "content": .string("""
            import XCTest
            @testable import Quetzal

            final class SettingsTests: XCTestCase {
                private var defaults: UserDefaults!
                private let suite = UUID().uuidString

                override func setUp() {
                    defaults = UserDefaults(suiteName: suite)
                }

                override func tearDown() {
                    defaults.removePersistentDomain(forName: suite)
                }

                func testNothingIsSavedAtFirst() {
                    XCTAssertNil(defaults.string(forKey: "model"))
                }
            }

            """)
    ], ["permission_suggestions": .array([
        .object(["type": .string("setMode"), "mode": .string("acceptEdits"), "destination": .string("session")])
    ])])
    static let toolInvisibleCharacters = toolApproval("mcp__files__write\u{200B}", description: "Write a file", input: [
        "path": .string("\(folder.path)/a\u{202E}txt.b"), "text": .string("שלום עולם, מה שלומך?")
    ])
    /// Too long for a line of the title and of the content.
    private static let longWord = String(repeating: "internationalizationconfiguration", count: 4)
    /// The path that wraps is the blocked one, because the input is in the monospaced font, which never gets a hyphen.
    static let toolLongWord = toolApproval("mcp__files__" + longWord, description: "Delete a file", input: ["path": .string("a.txt")],
                                           ["blocked_path": .string("\(folder.path)/\(longWord)")])
    /// Every name that Quetzal words, and a reason that looks like one of its lines.
    static let toolNames = toolApproval("Skill", description: "Deploy the app", input: [
        "skill": .string("deploy"), "args": .string("--prod")
    ], ["decision_reason": .string("Blocked path: /x"), "blocked_path": .string("/Users/example/.ssh")])

    private static func toolApproval(_ tool: String, description: String, input: [String: JSON],
                                     _ others: [String: JSON] = [:]) -> JSON {
        .object([
            "subtype": .string("can_use_tool"), "tool_name": .string(tool), "display_name": .string(tool),
            "description": .string(description), "input": .object(input), "tool_use_id": .string("toolu_01CB2NL7arjTmmEsAdy5XSWd")
        ].merging(others) { $1 })
    }

    /// Long enough to wrap at every text width.
    static let textWidthPrompt = "The lines in the conversation get hard to read when I make the window wide. Please check how "
        + "the chat view lays out messages, code blocks, and approval cards, and suggest a change that keeps lines short."
    static let textWidthReply = "The conversation and the composer both fill the pane, so in a wide window a paragraph runs from "
        + "one edge to the other and the eye loses its place at the end of each line. Limiting both to the same width and "
        + "centering them keeps the lines short, and the messages stay lined up with the composer below them. In a narrow "
        + "window nothing changes, because the pane is already smaller than the limit. Build the app to see it:"
        + "\n\n```bash\nxcodebuild build -scheme Quetzal\n```"

    static let loginPrompt = "Fix the login test"
    static let loginReply = "I fixed the redirect in LoginView.swift. The sandbox doesn't let me run the tests, so please run them:"
        + "\n\n```bash\nswift package resolve\nswift test --filter LoginTests\n```"
    static let invisibleCharactersPrompt = "Delete the file with the odd name."
    static let invisibleCharactersCommand = "rm a\u{202E}txt.b\nls build\u{200B}"
    static let invisibleCharactersReply = "This deletes it and lists the files that are left:"
        + "\n\n```bash\n\(invisibleCharactersCommand)\n```"
    static let docsPrompt = "Set up the docs site"
    static let docsReply = "Create the package file for the docs site. npm asks you for its name and version:"
        + "\n\n```bash\nmkdir -p site && cd site\nnpm init\n```"
    static let logoutPrompt = "Meanwhile, check whether the logout test has the same problem."
    static let logoutReply = "I'll look at LogoutTests.swift first."
    static let activityPrompt = "Why does the settings test fail sometimes?"
    static let activityThinking = "The test fails only when the suite runs in parallel, so the two cases probably share the same "
        + "defaults suite. I'll check how the store is created before changing the test."
    static let activityResult = "Test Suite 'SettingsTests' passed.\nExecuted 12 tests, with 0 failures"
    static let activityReply = "Both cases write to the same defaults suite, so they overwrite each other when they run in "
        + "parallel. Giving each case its own suite fixes it."

    private static func tool(_ name: String, _ key: String, _ value: String, _ status: ToolCall.Status,
                             result: String = "") -> FixtureActivity {
        var call = ToolCall(name: name, arguments: .object([key: .string(value)]), worktree: folder)
        call.status = status
        call.result = ToolText(endOf: result)
        return .tool(call)
    }

    private static let readTests = tool("Read", "file_path", folder.path + "/Tests/SettingsTests.swift", .finished,
                                        result: "import XCTest")

    private static let buildOutput = ["Building for debugging...", "[42/118] Compiling Quetzal LoginView.swift"]
    private static let longOutput: [String] = {
        let files = ["AgentProtocol", "ChatSession", "ChatView", "ChildProcess", "ClaudeCodeClient", "CodexClient",
                     "ContentView", "GitCommand", "ModelSettings", "NameGenerator", "SessionIndex", "LoginView"]
        return (1...42).map { "[\($0)/118] Compiling Quetzal \(files[($0 + 5) % files.count]).swift" }
    }()
    private static let testOutput = ["Test testRedirect() failed after 0.012 seconds.",
                                     "LoginTests.swift:48: Expectation failed: url.path == \"/home\"",
                                     "Test run with 6 tests failed after 0.034 seconds."]
    private static let npmOutput = ["This utility will walk you through creating a package.json file.",
                                    "It only covers the most common items, and tries to guess sensible defaults.", "",
                                    "Press ^C at any time to quit.", "package name: (site) docs"]

    /// The scenarios where the session's response suggests a command.
    private var suggestsCommand: Bool {
        [.commandNotRun, .commandRunning, .commandLongOutput, .commandInTerminal, .commandFinished, .commandWaiting,
         .commandStopped, .commandCouldntStart, .commandInvisibleCharacters].contains(scenario)
    }

    private var commandOutput: [String] {
        switch scenario {
        case .commandLongOutput: Self.longOutput
        case .commandInTerminal: Self.npmOutput
        case .commandFinished, .commandWaiting: Self.testOutput
        default: Self.buildOutput
        }
    }

    /// The turns after those of exchanges, which start while a command runs or with its result.
    private var laterTurns: [FixtureTurn] {
        switch scenario {
        case .commandFinished: [FixtureTurn(reply: "", holds: true)]
        case .commandWaiting: [FixtureTurn(reply: Self.logoutReply, holds: true)]
        default: []
        }
    }

    private var exchanges: [(prompt: String, turn: FixtureTurn)] {
        let first = (Self.firstPrompt, FixtureTurn(reply: Self.firstReply))
        switch scenario {
        case .noRepository, .worktreeSelected, .newWorktree, .newWorktreeUnavailable, .worktreeMenu, .mainWorktreeUnknown, .folderMenu,
             .starting, .startupFailed, .removing, .removalFailed, .worktreeKept, .setupSmallWindow, .settings, .severalRepositories, .repositoryAdded, .repositoryUnreadable,
             .repositoryLoading, .sessionRunning, .newSession, .sessionDisconnected, .sessionRestored, .markdownReplyNarrow,
             .reusedWorktreePath, .historyUnavailable, .historyLoading,
             .sessionResuming, .closeSession, .terminalOpen, .terminalExited, .terminalFailed, .terminalElsewhere,
             .closeTerminal, .settingsFolderChosen, .settingsFolderInWorktree, .settingsFolderMainWorktree,
             .newWorktreeFolderChosen, .newWorktreeFolderMissing, .folderSelected, .folderSession, .removeFolder,
             .claudeCodeSetup:
            return []
        case .pluginAlert, .settingsPluginsEmpty, .settingsPluginsLoaded, .settingsPluginsFailed, .settingsPluginsKeyLeftOut,
             .settingsPluginsLoading, .settingsPluginsFolderUnreadable, .settingsPluginsReload:
            return []
        case .claudeCodeRunning:
            return [(Self.message, FixtureTurn(reply: Self.copyReply, holds: true))]
        case .thinkingInProgress:
            return [(Self.activityPrompt, FixtureTurn(reply: "", holds: true, activity: [
                Self.readTests, Self.tool("Bash", "command", "swift test --filter SettingsTests", .running),
                .thinking(Self.activityThinking, final: false)
            ]))]
        case .toolCallsFinished:
            return [(Self.activityPrompt, FixtureTurn(reply: Self.activityReply, activity: [
                .thinking(Self.activityThinking, final: true), Self.readTests,
                Self.tool("Bash", "command", "swift test --filter SettingsTests", .finished, result: Self.activityResult),
                Self.tool("Bash", "command", "swift test --parallel", .failed, result: "Executed 12 tests, with 1 failure")
            ]))]
        case .toolCallsInterrupted:
            return [(Self.activityPrompt, FixtureTurn(reply: "", activity: [
                .thinking(Self.activityThinking, final: true),
                Self.tool("Bash", "command", "defaults delete com.example.Settings", .declined, result: "The user declined this tool use."),
                Self.tool("Bash", "command", "swift test --parallel", .running)
            ], status: "interrupted"))]
        case .sessionInProgress, .removeRepository:
            return [first, (Self.progressPrompt, FixtureTurn(reply: Self.progressReply))]
        case .markdownReply:
            return [(Self.markdownPrompt, FixtureTurn(reply: Self.markdownReply))]
        case .pendingApproval:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply, approval: Self.approvalParams))]
        case .pendingApprovalInvisibleCharacters:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply,
                                                             approval: Self.invisibleCharactersApprovalParams))]
        case .pendingApprovalLineBreaks:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply, approval: Self.lineBreaksApprovalParams))]
        case .toolApprovalInvisibleCharacters:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply,
                                                             toolApprovals: [Self.toolInvisibleCharacters]))]
        case .toolApprovalLongWord:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply, toolApprovals: [Self.toolLongWord]))]
        case .toolApprovalNames:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply, toolApprovals: [Self.toolNames]))]
        case .toolApprovalCommand, .toolApprovalSmallWindow:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply, toolApprovals: [Self.toolCommand]))]
        case .toolApprovalFile:
            return [(Self.activityPrompt, FixtureTurn(reply: Self.activityReply, toolApprovals: [Self.toolFile]))]
        case .toolApprovalsWaiting:
            return [first, (Self.approvalPrompt, FixtureTurn(reply: Self.approvalReply,
                                                             toolApprovals: [Self.toolCommand, Self.nextToolCommand]))]
        case .textWidthNarrow, .textWidthNormal, .textWidthWide, .textWidthFull:
            return [(Self.textWidthPrompt, FixtureTurn(reply: Self.textWidthReply, approval: Self.approvalParams))]
        case .errorNotice:
            return [first]
        case .commandInTerminal:
            return [(Self.docsPrompt, FixtureTurn(reply: Self.docsReply))]
        case .commandInvisibleCharacters:
            return [(Self.invisibleCharactersPrompt, FixtureTurn(reply: Self.invisibleCharactersReply))]
        case .commandNotRun, .commandRunning, .commandLongOutput, .commandFinished, .commandWaiting, .commandStopped,
             .commandCouldntStart:
            return [(Self.loginPrompt, FixtureTurn(reply: Self.loginReply))]
        }
    }

    var colorScheme: ColorScheme {
        switch appearance {
        case .light: .light
        case .dark: .dark
        }
    }

    /// The scenarios where startup creates the worktree, the CLI fails to start, and startup removes what it created.
    private var removesCreated: Bool {
        [.removing, .removalFailed, .worktreeKept, .setupSmallWindow].contains(scenario)
    }

    /// The scenarios that show the content of the Settings window.
    var showsSettings: Bool {
        [.settings, .settingsFolderChosen, .settingsFolderInWorktree, .settingsFolderMainWorktree].contains(scenario)
            || settingsTab == .plugins
    }

    /// The tab that Settings shows first.
    var settingsTab: SettingsTab { pluginList != nil || scenario == .settingsPluginsReload ? .plugins : .general }

    /// The provider the setup screen shows first.
    var startProvider: Provider { scenario == .claudeCodeSetup ? .claudeCode : .codex }

    /// The folder whose confirmation Settings opens with. Never read, so it doesn't have to exist.
    var pendingFolder: NewWorktreeFolderChoice? {
        switch scenario {
        case .settingsFolderInWorktree:
            NewWorktreeFolderChoice(folder: URL(fileURLWithPath: "/Users/example/Developer/fix-login/worktrees", isDirectory: true),
                                    warning: .insideLinkedWorktree(worktree: "fix-login"))
        case .settingsFolderMainWorktree:
            NewWorktreeFolderChoice(folder: Self.folder, warning: .mainWorktree(repository: "quetzal"))
        default: nil
        }
    }

    /// The folder chosen for new worktrees. Never read, so it doesn't have to exist.
    static let chosenFolder = URL(fileURLWithPath: "/Volumes/Work/worktrees", isDirectory: true)

    private var choosesFolder: Bool {
        [.settingsFolderChosen, .newWorktreeFolderChosen, .newWorktreeFolderMissing].contains(scenario)
    }

    /// A position in a plugin's file in the home folder. Never read, so the file doesn't have to exist.
    static func pluginPosition(_ plugin: String, line: Int?) -> PluginPosition {
        PluginPosition(file: NSHomeDirectory() + "/.quetzal/plugins/\(plugin)/init.lua", line: line)
    }
    static let pluginFailure = PluginFailure(position: pluginPosition("review", line: 3), message: "<name> expected near '='")

    /// What the Plugins tab shows instead of loaded plugins. nil in the scenarios that don't show it, and in
    /// settings-plugins-reload, which loads a plugin.
    var pluginList: PluginList? {
        switch scenario {
        case .settingsPluginsEmpty: PluginList()
        case .settingsPluginsLoaded: PluginList(plugins: Self.manyPlugins)
        case .settingsPluginsFailed:
            PluginList(plugins: [Self.notesPlugin, PluginStatus(name: "review", state: .failed(Self.pluginFailure))])
        case .settingsPluginsKeyLeftOut: PluginList(plugins: Self.pluginsWithTheSameKey)
        case .settingsPluginsLoading: PluginList(plugins: [PluginStatus(name: "index", state: .loading), Self.notesPlugin])
        case .settingsPluginsFolderUnreadable:
            PluginList(folderError: CocoaError(.fileReadNoPermission).localizedDescription)
        default: nil
        }
    }

    private static func pluginCommand(_ id: String, _ title: String, _ keys: [PluginStatus.Key] = []) -> PluginStatus.Command {
        PluginStatus.Command(id: CommandID(rawValue: id), title: title, keys: keys)
    }

    private static func pluginKey(_ name: String, in places: Set<KeySurface>? = nil) -> PluginStatus.Key {
        PluginStatus.Key(stroke: KeyStroke(name: name)!, places: places)
    }

    private static let notesPlugin = PluginStatus(name: "notes", state: .loaded([
        pluginCommand("notes.add", "Add Note", [pluginKey("cmd-shift-n"), pluginKey("n", in: [.sidebar, .transcript])]),
        pluginCommand("notes.list", "List Notes")
    ], conflicts: []))

    /// More than fit in the tab without scrolling.
    private static let manyPlugins = [
        PluginStatus(name: "branches", state: .loaded([
            pluginCommand("branches.compare", "Compare with Main", [pluginKey("cmd-shift-b")]),
            pluginCommand("branches.clean", "Delete Merged Branches")
        ], conflicts: [])),
        notesPlugin,
        PluginStatus(name: "reload", state: .loaded([
            pluginCommand(PluginHost.reloadCommand.rawValue, "Reload Plugins", [pluginKey("cmd-shift-l")])
        ], conflicts: [])),
        PluginStatus(name: "review", state: .loaded([
            pluginCommand("review.open", "Open Review", [pluginKey("cmd-shift-r")]),
            pluginCommand("review.approve", "Approve", [pluginKey("y", in: [.approval])])
        ], conflicts: [])),
        PluginStatus(name: "tests", state: .loaded([
            pluginCommand("tests.run", "Run Tests", [pluginKey("cmd-shift-t")]),
            pluginCommand("tests.last", "Show the Last Result")
        ], conflicts: [])),
        PluginStatus(name: "timer", state: .loaded([
            pluginCommand("timer.start", "Start Timer", [pluginKey("cmd-option-t")]),
            pluginCommand("timer.stop", "Stop Timer")
        ], conflicts: []))
    ]

    private static let pluginsWithTheSameKey = [
        PluginStatus(name: "alpha", state: .loaded([
            pluginCommand("alpha.archive", "Archive Session", [pluginKey("cmd-shift-r")])
        ], conflicts: [])),
        PluginStatus(name: "review", state: .loaded([pluginCommand("review.open", "Open Review")], conflicts: [
            PluginKeyConflict(plugin: "review", index: 0, stroke: KeyStroke(name: "cmd-shift-r")!,
                              commandID: CommandID(rawValue: "review.open"), position: pluginPosition("review", line: 8),
                              holder: "alpha")
        ]))
    ]

    /// Makes a temporary folder with a plugin whose command title counts how often it was loaded, in
    /// settings-plugins-reload. nil in every other scenario, so none of them runs a plugin.
    func makePluginsFolder() -> URL? {
        guard scenario == .settingsPluginsReload else { return nil }
        let files = FileManager.default
        let folder = files.temporaryDirectory.appending(path: "Quetzal-ui-fixture-plugins", directoryHint: .isDirectory)
        let plugin = folder.appending(path: "reload", directoryHint: .isDirectory)
        let code = """
            local path = [[\(plugin.appending(path: "count").path(percentEncoded: false))]]
            local count = 1
            local file = io.open(path)
            if file then
              count = file:read("n") + 1
              file:close()
            end
            file = io.open(path, "w")
            file:write(count)
            file:close()
            quetzal.command("count", { title = "Loaded " .. count, run = function() end })
            """
        do {
            try? files.removeItem(at: folder)
            try files.createDirectory(at: plugin, withIntermediateDirectories: true)
            try Data(code.utf8).write(to: plugin.appending(path: "init.lua"))
        } catch {
            fatalError("Can't make the fixture's plugins folder: \(error)")
        }
        return folder
    }

    func makeSession() -> ChatSession {
        let turns = exchanges.map(\.turn) + laterTurns
        let disconnect = scenario == .errorNotice ? CodexFailure.disconnected.message : nil
        let startFailure = removesCreated ? Self.launchFailure : nil
        let output = commandOutput
        let startError: TerminalStartError? = scenario == .commandCouldntStart ? .worktreeMissing(path: Self.folder.path) : nil
        return ChatSession(namer: .fallbackOnly, connect: { _, _ in
            FixtureAgentClient(turns: turns, disconnectAfterLastTurn: disconnect, startFailure: startFailure)
        }, makeCommand: { _ in FixtureCommandConnection(output: output, startError: startError) })
    }

    /// Sessions kept in memory only, so the fixture never reads or writes the user's index.
    func makeSessions() -> SessionStore {
        SessionStore(index: nil) { ChatSession(restoring: $0, settings: Self.settings, namer: .fallbackOnly) }
    }

    func makeTerminals() -> TerminalStore {
        let scenario = scenario
        return TerminalStore {
            FixtureTerminalConnection(startError: scenario == .terminalFailed ? .launchFailed(shell: "/bin/zsh") : nil,
                                      ended: scenario == .terminalExited ? .status(0) : nil,
                                      hasRunningCommand: scenario == .closeTerminal)
        }
    }

    func makeWorktreeStart() -> WorktreeSessionStart {
        let proposal = Self.proposal, folder = Self.folder, repositoryPath = Self.repositoryPath
        let holdsFetch = scenario == .starting, failsCreation = scenario == .startupFailed
        let createsWorktree = removesCreated, current = scenario, missesFolder = scenario == .newWorktreeFolderMissing
        let branch = Self.newBranch, reloaded = Self.repositoryWithNewWorktree
        let removalFailure = Self.removalFailure, keptReason = Self.keptReason
        let namer = WorkNamer(model: { _ in nil }, propose: { _ in proposal })
        let services = WorktreeStartServices(
            base: { _, location in
                if missesFolder { throw NewWorktreeError.folderMissing(location.folder) }
                return NewWorktreeBase(main: folder, defaultBranch: "main", location: location, repositoryPath: repositoryPath)
            },
            fetch: { _ in
                // Keeps the starting scenario on "Creating <branch>…" until the window closes.
                if holdsFetch { try await Task.sleep(for: .seconds(3600)) }
                return nil
            },
            takenNames: { _, _ in .none },
            createBranch: { _, _, _ in
                if createsWorktree { return branch }
                throw NewWorktreeError.git(failsCreation ? "fatal: invalid reference: origin/main"
                                                         : "fatal: the UI fixture can't create worktrees")
            },
            addWorktree: { branch, _ in
                guard createsWorktree else { throw NewWorktreeError.git("fatal: the UI fixture can't create worktrees") }
                return CreatedWorktree(directory: branch.destination, selection: WorktreeSelection(
                    worktree: GitWorktree(directory: branch.destination, isPrunable: false), repository: reloaded))
            },
            remove: { _ in
                switch current {
                case .removing:
                    // Keeps the removing scenario on "Removing <branch>…" until the window closes.
                    try? await Task.sleep(for: .seconds(3600))
                    return .removed
                case .removalFailed, .setupSmallWindow: return .failed(removalFailure)
                case .worktreeKept: return .kept(keptReason)
                default: return .removed
                }
            },
            list: { createsWorktree ? reloaded : $0 },
            validate: { $0.worktree.directory }
        )
        return WorktreeSessionStart(namer: namer, services: services)
    }

    /// The scenarios where dotfiles keeps loading.
    private var holdsDotfiles: Bool { [.repositoryLoading, .folderMenu].contains(scenario) }

    /// The repositories saved before the window opens, for scenarios with several repositories.
    var savedRepositories: [SavedRepository] {
        let quetzal = SavedRepository(id: Self.quetzalID, path: Self.folder.path, isExpanded: true)
        let dotfiles = SavedRepository(id: RepositoryID(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!),
                                       path: Self.dotfiles.path, isExpanded: true)
        let site = SavedRepository(id: RepositoryID(UUID(uuidString: "00000000-0000-0000-0000-000000000003")!),
                                   path: Self.site.path, isExpanded: false)
        let oldProject = SavedRepository(id: RepositoryID(UUID(uuidString: "00000000-0000-0000-0000-000000000004")!),
                                         path: Self.oldProject.path, isExpanded: true)
        let research = SavedRepository(id: Self.researchID, path: Self.research.path, isExpanded: true)
        switch scenario {
        case .severalRepositories, .repositoryAdded, .removeRepository: return [quetzal, dotfiles, site]
        case .repositoryUnreadable: return [quetzal, oldProject, site]
        case .repositoryLoading: return [quetzal, dotfiles]
        case .folderMenu: return [quetzal, dotfiles, oldProject, research]
        case .reusedWorktreePath, .folderSelected: return [quetzal]
        case .folderSession, .removeFolder: return [quetzal, research]
        case .sessionRunning, .newSession, .sessionDisconnected, .sessionRestored, .markdownReplyNarrow, .historyUnavailable, .historyLoading,
             .sessionResuming, .closeSession, .terminalOpen, .terminalExited, .terminalFailed, .terminalElsewhere,
             .closeTerminal: return [quetzal, dotfiles]
        case .noRepository, .worktreeSelected, .newWorktree, .newWorktreeUnavailable, .worktreeMenu, .mainWorktreeUnknown,
             .starting, .startupFailed, .removing, .removalFailed, .worktreeKept, .setupSmallWindow, .sessionInProgress, .markdownReply, .pendingApproval, .errorNotice, .settings, .commandNotRun,
             .toolApprovalCommand, .toolApprovalFile, .toolApprovalSmallWindow, .toolApprovalsWaiting,
             .pendingApprovalInvisibleCharacters, .pendingApprovalLineBreaks, .toolApprovalInvisibleCharacters,
             .toolApprovalLongWord, .toolApprovalNames,
             .commandRunning, .commandLongOutput, .commandInTerminal, .commandFinished, .commandWaiting, .commandStopped,
             .commandCouldntStart, .commandInvisibleCharacters,
             .settingsFolderChosen, .settingsFolderInWorktree, .settingsFolderMainWorktree,
             .newWorktreeFolderChosen, .newWorktreeFolderMissing, .textWidthNarrow, .textWidthNormal, .textWidthWide,
             .textWidthFull, .claudeCodeSetup, .claudeCodeRunning, .thinkingInProgress, .toolCallsFinished,
             .toolCallsInterrupted: return []
        case .pluginAlert, .settingsPluginsEmpty, .settingsPluginsLoaded, .settingsPluginsFailed, .settingsPluginsKeyLeftOut,
             .settingsPluginsLoading, .settingsPluginsFolderUnreadable, .settingsPluginsReload: return []
        }
    }

    /// A list saved in the fixture store, which also gets the scenario's folder for new worktrees and text width. The
    /// store is reset first, so what a scenario made earlier in the same process doesn't leak into this one.
    func makeRepositories() -> RepositoryList {
        let repository = switch scenario {
        case .newWorktreeUnavailable: Self.repositoryWithoutOrigin
        case .worktreeMenu: Self.repositoryWithUnavailableWorktree
        case .mainWorktreeUnknown: Self.repositoryWithUnknownMain
        case _ where listsSessions: Self.repositoryWithSessions
        default: Self.repository
        }
        let holdsDotfiles = holdsDotfiles
        Self.defaults.removeObject(forKey: RepositoryList.lastSelectionKey)
        if choosesFolder {
            Self.defaults.set(Self.chosenFolder.path, forKey: NewWorktreeLocation.key)
        } else {
            Self.defaults.removeObject(forKey: NewWorktreeLocation.key)
        }
        if let textWidth {
            Self.defaults.set(textWidth.rawValue, forKey: ChatTextWidth.key)
        } else {
            Self.defaults.removeObject(forKey: ChatTextWidth.key)
        }
        if savedRepositories.isEmpty {
            Self.defaults.removeObject(forKey: RepositoryList.storageKey)
        } else {
            Self.defaults.set(try? JSONEncoder().encode(savedRepositories), forKey: RepositoryList.storageKey)
        }
        let quetzal = Self.folder.path, dotfiles = Self.dotfiles.path, others = [Self.site.path, Self.notes.path]
        let outsideGit = [Self.homeNotes.path, Self.research.path]
        return RepositoryList(store: Self.defaults) { folder in
            switch folder.path {
            case quetzal:
                return repository
            case dotfiles:
                // Keeps dotfiles loading in the scenarios that show it until the window closes.
                if holdsDotfiles { try await Task.sleep(for: .seconds(3600)) }
                return Self.repository(at: folder)
            case _ where others.contains(folder.path):
                return Self.repository(at: folder)
            case _ where outsideGit.contains(folder.path):
                return RepositoryWorktrees(folderOutsideGit: folder)
            default:
                // The real catalog reports that old-project's folder no longer exists.
                return try await GitWorktreeCatalog().list(in: folder)
            }
        }
    }

    /// Drives the real models into `scenario` and returns once its final state is reached or 5 seconds pass.
    /// Returns the session whose Close Session the window asks to confirm, in close-session.
    @discardableResult
    func prepare(session: ChatSession, worktreeStart: WorktreeSessionStart, repositories: RepositoryList,
                 sessions: SessionStore, terminals: TerminalStore) async -> SessionID? {
        guard ![.noRepository, .pluginAlert].contains(scenario), !showsSettings else { return nil }
        let deadline = ContinuousClock.now + .seconds(5)
        guard savedRepositories.isEmpty else {
            return await prepareSavedList(session: session, worktreeStart: worktreeStart, repositories: repositories,
                                          sessions: sessions, terminals: terminals, deadline: deadline)
        }
        guard let id = await open(Self.folder, worktreeStart: worktreeStart, repositories: repositories, sessions: sessions)
        else { return nil }
        switch scenario {
        case .worktreeMenu:
            return nil
        case .newWorktree, .newWorktreeUnavailable, .newWorktreeFolderChosen:
            worktreeStart.draft = Self.message
            return nil
        case .starting, .startupFailed, .removing, .removalFailed, .worktreeKept, .setupSmallWindow, .newWorktreeFolderMissing:
            worktreeStart.draft = Self.message
            let location = NewWorktreeLocation(saved: Self.defaults.string(forKey: NewWorktreeLocation.key) ?? "")
            worktreeStart.start(SessionLaunch(provider: .codex, settings: Self.settings, location: location), session: session,
                                executable: { .found(URL(fileURLWithPath: "/usr/bin/false")) },
                                isInUseElsewhere: { _ in false }, onWorktreesChanged: { repositories.show($1, in: $0) },
                                onStarted: { sessions.adoptStarted($0, at: $1, in: repositories) })
            _ = await wait(until: deadline) {
                switch scenario {
                case .starting: worktreeStart.step == .creating(branch: "feat/copy-agent-message")
                case .removing: worktreeStart.step == .removing(branch: "feat/copy-agent-message")
                case .removalFailed, .worktreeKept, .setupSmallWindow: worktreeStart.removal != nil
                default: worktreeStart.error != nil
                }
            }
            return nil
        default:
            break
        }
        let worktree = scenario == .mainWorktreeUnknown ? Self.sidebarWorktree : Self.folder
        guard let target = repositories.target(for: .worktree(id, worktree)) else { return nil }
        worktreeStart.request(target)
        guard ![.worktreeSelected, .mainWorktreeUnknown, .claudeCodeSetup].contains(scenario) else {
            worktreeStart.draft = Self.message
            return nil
        }
        await startSession(session, in: target, worktreeStart: worktreeStart, sessions: sessions, deadline: deadline)
        if suggestsCommand { await prepareCommand(of: session, in: target, terminals: terminals, deadline: deadline) }
        return nil
    }

    /// Runs the command session's response suggests, unless the scenario shows it before that, as Run does.
    private func prepareCommand(of session: ChatSession, in target: WorkTarget, terminals: TerminalStore,
                                deadline: ContinuousClock.Instant) async {
        guard ![.commandNotRun, .commandInvisibleCharacters].contains(scenario),
              case .command(let block)? = session.messages.last?.content?.segments.last,
              case .existing(let selection, let repository) = target else { return }
        session.run(block)
        guard scenario != .commandCouldntStart, let run = session.commands[block.id],
              await wait(until: deadline, for: { !run.output.text.isEmpty }) else { return }
        switch scenario {
        case .commandInTerminal:
            // No window hosts the terminal until the fixture's window shows the worktree.
            let otherWindow = UUID()
            terminals.showCommand(run, in: selection.worktree, from: repository, window: otherWindow)
            terminals.display(nil, in: otherWindow)
        case .commandFinished:
            run.terminal?.view.send(txt: FixtureCommandConnection.endInput)
            _ = await wait(until: deadline) { run.delivery == .sent && session.phase == .running }
        case .commandWaiting:
            await session.send(Self.logoutPrompt)
            _ = await wait(until: deadline) { session.messages.last?.text == Self.logoutReply }
            run.terminal?.view.send(txt: FixtureCommandConnection.endInput)
            _ = await wait(until: deadline) { run.delivery == .afterRequest }
        case .commandStopped:
            await run.stop().value
        default:
            break
        }
    }

    /// Opens folder as Open Folder… does, selecting its opening target, and returns its ID.
    private func open(_ folder: URL, worktreeStart: WorktreeSessionStart, repositories: RepositoryList,
                      sessions: SessionStore) async -> RepositoryID? {
        let token = worktreeStart.beginOpening()
        guard let id = await repositories.open(folder).value,
              let opened = repositories.openingTarget(of: id) else { return nil }
        worktreeStart.repositoriesChanged(repositories, sessions: sessions)
        worktreeStart.finishOpening(token, target: opened)
        return id
    }

    private func prepareSavedList(session: ChatSession, worktreeStart: WorktreeSessionStart, repositories: RepositoryList,
                                  sessions: SessionStore, terminals: TerminalStore,
                                  deadline: ContinuousClock.Instant) async -> SessionID? {
        repositories.loadSaved()
        _ = await wait(until: deadline) {
            repositories.entries.allSatisfy { entry in
                guard case .loading = entry.contents else { return true }
                return holdsDotfiles && entry.folder == Self.dotfiles
            }
        }
        worktreeStart.repositoriesChanged(repositories, sessions: sessions)
        if scenario == .reusedWorktreePath {
            guard let target = repositories.target(for: .worktree(Self.quetzalID, Self.sidebarWorktree)),
                  await listedSession(Self.foreignSessionName, in: Self.sidebarWorktree, repository: Self.dotfilesID,
                                      identity: Self.repository(at: Self.dotfiles).identity, prompts: [], turns: [],
                                      sessions: sessions, deadline: deadline) != nil,
                  await listedSession(Self.currentSessionName, in: Self.sidebarWorktree, repository: Self.quetzalID,
                                      identity: target.repository.identity, prompts: [], turns: [],
                                      sessions: sessions, deadline: deadline) != nil
            else { return nil }
            worktreeStart.request(target)
            return nil
        }
        if listsSessions {
            return await prepareSessions(worktreeStart: worktreeStart, repositories: repositories, sessions: sessions,
                                         terminals: terminals, deadline: deadline)
        }
        if scenario == .repositoryAdded {
            _ = await open(Self.notes, worktreeStart: worktreeStart, repositories: repositories, sessions: sessions)
            return nil
        }
        if scenario == .folderSelected {
            _ = await open(Self.homeNotes, worktreeStart: worktreeStart, repositories: repositories, sessions: sessions)
            worktreeStart.draft = Self.researchPrompt
            return nil
        }
        if [.folderSession, .removeFolder].contains(scenario) {
            guard let target = repositories.target(for: .worktree(Self.researchID, Self.research)),
                  let id = await listedSession(Self.researchName, in: Self.research, repository: Self.researchID,
                                               identity: target.repository.identity, prompts: [Self.researchPrompt],
                                               turns: [FixtureTurn(reply: Self.researchReply)],
                                               sessions: sessions, deadline: deadline)
            else { return nil }
            _ = await wait(until: deadline) {
                sessions.session(id)?.phase == .ready && sessions.session(id)?.messages.count == 2
            }
            worktreeStart.selectSession(id, in: target)
            return nil
        }
        if scenario == .folderMenu {
            if let target = repositories.openingTarget(of: Self.quetzalID) { worktreeStart.request(target) }
            return nil
        }
        let worktree = scenario == .severalRepositories ? Self.sidebarWorktree : Self.folder
        guard let target = repositories.target(for: .worktree(Self.quetzalID, worktree)) else { return nil }
        worktreeStart.request(target)
        if scenario == .removeRepository {
            await startSession(session, in: target, worktreeStart: worktreeStart, sessions: sessions, deadline: deadline)
        }
        return nil
    }

    /// The scenarios that list sessions in quetzal and dotfiles, as in the issue's mockups.
    var listsSessions: Bool {
        showsTerminal || [.sessionRunning, .newSession, .sessionDisconnected, .sessionRestored, .markdownReplyNarrow, .historyUnavailable,
                          .historyLoading, .sessionResuming, .closeSession].contains(scenario)
    }

    /// The scenarios that show the terminal of the running session's worktree.
    private var showsTerminal: Bool {
        [.terminalOpen, .terminalExited, .terminalFailed, .terminalElsewhere, .closeTerminal].contains(scenario)
    }

    /// The worktree whose Close Terminal the window asks to confirm, in close-terminal.
    var closingTerminal: GitWorktree? {
        scenario == .closeTerminal ? GitWorktree(directory: Self.copyWorktree, isPrunable: false) : nil
    }

    /// The repository or folder whose removal the window asks to confirm.
    var removing: RepositoryID? {
        switch scenario {
        case .removeRepository: Self.quetzalID
        case .removeFolder: Self.researchID
        default: nil
        }
    }

    /// The scenarios that select the closed session.
    private var selectsClosedSession: Bool {
        [.sessionRestored, .markdownReplyNarrow, .historyUnavailable, .historyLoading, .sessionResuming].contains(scenario)
    }

    static let dotfilesID = RepositoryID(UUID(uuidString: "00000000-0000-0000-0000-000000000002")!)
    static let copyWorktree = newBranch.destination
    /// quetzal with the worktree the session mockups show.
    static let repositoryWithSessions = RepositoryWorktrees(
        openedFolder: repository.openedFolder, identity: repository.identity,
        entries: [GitWorktree(directory: folder, isPrunable: false), GitWorktree(directory: copyWorktree, isPrunable: false)],
        mainLocation: repository.mainLocation, newWorktree: repository.newWorktree
    )
    static let copyReply = "I'll add a Copy button to the agent message row in ChatView.swift and copy the text with NSPasteboard."
    static let reviewPrompt = "Review the Copy button change against the style guide."
    static let reviewReply = "I'll read the style guide and the diff first."
    static let historyFailure = "thread not loaded: fixture-thread"
    static let runningName = "Add a Copy button to agent messages"
    static let approvalName = "Review the Copy button change"
    static let disconnectedName = "Investigate flaky UI test"
    static let closedName = "Review PR #46"
    static let dotfilesName = "Update the shell prompt"
    static let foreignSessionName = "Update the old project"
    static let currentSessionName = "Review the current worktree"

    /// Starts a session named name in worktree, sends prompts, and hands it to the store as an accepted first request does.
    private func listedSession(_ name: String, in worktree: URL, repository: RepositoryID,
                               identity: OpenedFolderIdentity, prompts: [String],
                               turns: [FixtureTurn], disconnect: String? = nil, sessions: SessionStore,
                               deadline: ContinuousClock.Instant) async -> SessionID? {
        let scenario = scenario
        let restoredMarkdown = scenario == .markdownReplyNarrow && name == Self.markdownName
        let history: [HistoryEntry] = restoredMarkdown
            ? [.user(Self.markdownPrompt), .agent(Self.markdownReply)]
            : [.user(Self.firstPrompt), .agent(Self.firstReply)]
        let failure = Self.historyFailure
        let session = ChatSession(namer: .fallbackOnly, connect: { _, _ in
            FixtureAgentClient(turns: turns, disconnectAfterLastTurn: disconnect, holdsResume: scenario == .sessionResuming)
        }, readHistory: { _, _, _ in
            switch scenario {
            case .historyUnavailable: throw CodexFailure(failure)
            // Keeps the loading scenario reading until the window closes.
            case .historyLoading: try await Task.sleep(for: .seconds(3600))
            default: break
            }
            return history
        })
        let settings = restoredMarkdown ? ModelSettings(model: "sonnet", effort: "medium") : Self.settings
        await session.start(worktree: worktree, settings: settings, executable: URL(fileURLWithPath: "/usr/bin/false"),
                            provider: restoredMarkdown ? .claudeCode : .codex, title: name)
        for prompt in prompts {
            guard await wait(until: deadline, for: { session.phase == .ready }) else { return nil }
            await session.send(prompt)
        }
        return sessions.adopt(session, in: repository, repositoryIdentity: identity)
    }

    /// Shows the terminal of target's worktree. In terminal-elsewhere another window hosts it; otherwise no window does
    /// until the fixture's window shows the worktree.
    private func showTerminal(in target: WorkTarget, terminals: TerminalStore) {
        guard case .existing(let selection, let repository) = target else { return }
        let otherWindow = UUID()
        terminals.show(selection.worktree, from: repository, window: otherWindow)
        terminals.display(scenario == .terminalElsewhere ? selection.worktree : nil, in: otherWindow)
    }

    private func prepareSessions(worktreeStart: WorktreeSessionStart, repositories: RepositoryList, sessions: SessionStore,
                                 terminals: TerminalStore, deadline: ContinuousClock.Instant) async -> SessionID? {
        guard let copy = repositories.target(for: .worktree(Self.quetzalID, Self.copyWorktree)),
              let main = repositories.target(for: .worktree(Self.quetzalID, Self.folder)),
              case .existing(let dotfiles, _)? = repositories.target(for: .worktree(Self.dotfilesID, Self.dotfiles)),
              // New sessions go to the top, so these are in reverse order.
              let closed = await listedSession(scenario == .markdownReplyNarrow ? Self.markdownName : Self.closedName,
                                               in: Self.folder, repository: Self.quetzalID,
                                               identity: main.repository.identity,
                                               prompts: [Self.firstPrompt], turns: [FixtureTurn(reply: Self.firstReply)],
                                               sessions: sessions, deadline: deadline),
              let disconnected = await listedSession(Self.disconnectedName, in: Self.copyWorktree, repository: Self.quetzalID,
                                                     identity: copy.repository.identity,
                                                     prompts: [Self.message], turns: [FixtureTurn(reply: Self.copyReply)],
                                                     disconnect: CodexFailure.disconnected.message,
                                                     sessions: sessions, deadline: deadline),
              let approval = await listedSession(Self.approvalName, in: Self.copyWorktree, repository: Self.quetzalID,
                                                 identity: copy.repository.identity,
                                                 prompts: [Self.reviewPrompt],
                                                 turns: [FixtureTurn(reply: Self.reviewReply, approval: Self.approvalParams)],
                                                 sessions: sessions, deadline: deadline),
              let running = await listedSession(Self.runningName, in: Self.copyWorktree, repository: Self.quetzalID,
                                                identity: copy.repository.identity,
                                                prompts: [Self.message], turns: [FixtureTurn(reply: Self.copyReply, holds: true)],
                                                sessions: sessions, deadline: deadline),
              let hidden = await listedSession(Self.dotfilesName, in: Self.dotfiles, repository: Self.dotfilesID,
                                               identity: dotfiles.repository.identity,
                                               prompts: [], turns: [], sessions: sessions, deadline: deadline)
        else { return nil }
        await sessions.close(hidden)
        _ = await wait(until: deadline) {
            sessions.rowState(running) == .running && sessions.rowState(approval) == .waitingForApproval
                && sessions.rowState(disconnected) == .disconnected && sessions.session(closed)?.phase == .ready
        }
        switch scenario {
        case .sessionRunning, .closeSession:
            worktreeStart.selectSession(running, in: copy)
            return scenario == .closeSession ? running : nil
        case _ where showsTerminal:
            showTerminal(in: copy, terminals: terminals)
            worktreeStart.selectSession(running, in: copy)
        case .sessionDisconnected:
            worktreeStart.selectSession(disconnected, in: copy)
        case .newSession:
            worktreeStart.request(copy)
            worktreeStart.draft = Self.reviewPrompt
        case _ where selectsClosedSession:
            guard let session = sessions.session(closed) else { return nil }
            await sessions.close(closed)
            worktreeStart.selectSession(closed, in: main)
            session.loadHistoryIfNeeded()
            _ = await wait(until: deadline) {
                switch scenario {
                case .historyUnavailable: session.history == .unavailable(reason: Self.historyFailure)
                case .historyLoading: session.history == .loading
                default: session.history == .live
                }
            }
            if scenario == .sessionResuming {
                session.draft = Self.reviewPrompt
                Task { await session.send(session.draft) }
                _ = await wait(until: deadline) { session.phase == .resuming }
            }
        default:
            break
        }
        return nil
    }

    /// Starts session in target's worktree and selects its row, as a first request accepted on the setup screen does.
    private func startSession(_ session: ChatSession, in target: WorkTarget, worktreeStart: WorktreeSessionStart,
                              sessions: SessionStore, deadline: ContinuousClock.Instant) async {
        let usesClaude = [.claudeCodeRunning, .thinkingInProgress, .toolCallsFinished, .toolCallsInterrupted, .toolApprovalCommand,
                          .toolApprovalFile, .toolApprovalSmallWindow, .toolApprovalsWaiting,
                          .toolApprovalInvisibleCharacters, .toolApprovalLongWord, .toolApprovalNames].contains(scenario)
        await session.start(worktree: Self.folder, settings: usesClaude ? Self.claudeSettings : Self.settings,
                            executable: URL(fileURLWithPath: "/usr/bin/false"), provider: usesClaude ? .claudeCode : .codex)
        if let id = sessions.adopt(session, in: target.repositoryID, repositoryIdentity: target.repository.identity) {
            worktreeStart.selectSession(id, in: target)
        }
        for exchange in exchanges {
            guard await wait(until: deadline, for: { session.phase == .ready }) else { return }
            await session.send(exchange.prompt)
        }
        _ = await wait(until: deadline) {
            switch scenario {
            case .noRepository, .worktreeSelected, .newWorktree, .newWorktreeUnavailable, .worktreeMenu, .mainWorktreeUnknown,
                 .folderMenu, .starting, .startupFailed, .removing, .removalFailed, .worktreeKept, .setupSmallWindow, .settings, .severalRepositories, .repositoryAdded,
                 .repositoryUnreadable, .repositoryLoading, .sessionRunning, .newSession, .sessionDisconnected,
                 .sessionRestored, .markdownReplyNarrow, .reusedWorktreePath, .historyUnavailable, .historyLoading,
             .sessionResuming, .closeSession, .terminalOpen, .terminalExited, .terminalFailed, .terminalElsewhere,
             .closeTerminal, .settingsFolderChosen, .settingsFolderInWorktree, .settingsFolderMainWorktree,
             .newWorktreeFolderChosen, .newWorktreeFolderMissing, .folderSelected, .folderSession, .removeFolder,
             .claudeCodeSetup: true
            case .pluginAlert, .settingsPluginsEmpty, .settingsPluginsLoaded, .settingsPluginsFailed, .settingsPluginsKeyLeftOut,
                 .settingsPluginsLoading, .settingsPluginsFolderUnreadable, .settingsPluginsReload: true
            case .claudeCodeRunning: session.phase == .running && session.messages.count == 2
            case .thinkingInProgress: session.phase == .running && session.messages.count == 4
            case .toolCallsFinished: session.phase == .ready && session.messages.count == 6
            case .toolCallsInterrupted: session.phase == .ready && session.messages.count == 5
            case .sessionInProgress, .removeRepository: session.phase == .ready && session.messages.count == 4
            case .markdownReply: session.phase == .ready && session.messages.last?.text == Self.markdownReply
            case .pendingApproval, .textWidthNarrow, .textWidthNormal, .textWidthWide, .textWidthFull, .toolApprovalCommand,
                 .toolApprovalFile, .toolApprovalSmallWindow, .pendingApprovalInvisibleCharacters, .pendingApprovalLineBreaks,
                 .toolApprovalInvisibleCharacters, .toolApprovalLongWord, .toolApprovalNames:
                session.phase == .running && session.approvals.count == 1
            case .toolApprovalsWaiting: session.phase == .running && session.approvals.count == 2
            case .errorNotice: session.phase == .disconnected
            case .commandNotRun, .commandRunning, .commandLongOutput, .commandInTerminal, .commandFinished, .commandWaiting,
                 .commandStopped, .commandCouldntStart, .commandInvisibleCharacters:
                session.phase == .ready && session.messages.count == 2
            }
        }
        // The row that the user opened.
        let opened: ChatSession.Message? = switch scenario {
        case .toolCallsFinished: session.messages.dropLast(2).last
        case .toolCallsInterrupted: session.messages.dropFirst().first
        default: nil
        }
        if let opened { session.setExpanded(true, message: opened.id) }
    }

    private func wait(until deadline: ContinuousClock.Instant, for condition: () -> Bool) async -> Bool {
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }
}

nonisolated struct FixtureTurn: Sendable {
    /// Empty before the agent answers.
    let reply: String
    /// Params of a command approval. When set, the turn stays running with this approval pending.
    var approval: JSON? = nil
    /// Params of tool approvals of Claude Code. When there are any, the turn stays running with them pending.
    var toolApprovals: [JSON] = []
    /// Keeps the turn running without an approval.
    var holds = false
    /// What the agent does before it replies.
    var activity: [FixtureActivity] = []
    /// How the turn ends.
    var status = "completed"
}

nonisolated enum FixtureActivity: Sendable {
    case thinking(String, final: Bool)
    case tool(ToolCall)
}

actor FixtureAgentClient: AgentClient {
    nonisolated let events: AsyncThrowingStream<AgentEvent, Error>
    private let continuation: AsyncThrowingStream<AgentEvent, Error>.Continuation
    private let turns: [FixtureTurn]
    private let disconnectAfterLastTurn: String?
    private let startFailure: String?
    private let holdsResume: Bool
    private var sent = 0

    /// holdsResume keeps resume from returning until the window closes.
    init(turns: [FixtureTurn], disconnectAfterLastTurn: String?, startFailure: String? = nil, holdsResume: Bool = false) {
        (events, continuation) = AsyncThrowingStream.makeStream()
        self.turns = turns
        self.disconnectAfterLastTurn = disconnectAfterLastTurn
        self.startFailure = startFailure
        self.holdsResume = holdsResume
    }

    func start(worktree: URL, settings: ModelSettings) async throws -> String {
        if let startFailure { throw CodexFailure(startFailure) }
        return "fixture-thread"
    }

    func resume(threadID: String, worktree: URL, settings: ModelSettings) async throws -> String {
        if holdsResume { try await Task.sleep(for: .seconds(3600)) }
        return threadID
    }

    func startTurn(threadID: String, text: String, settings: ModelSettings) async throws -> String {
        guard sent < turns.count else { throw CodexFailure("The fixture has no reply for this message.") }
        let turn = turns[sent]
        sent += 1
        let id = "turn-\(sent)"
        for (index, activity) in turn.activity.enumerated() {
            let key = ItemKey(thread: threadID, turn: id, item: "activity-\(index)")
            switch activity {
            case let .thinking(text, final): continuation.yield(.thinking(key, text: text, final: final))
            case let .tool(call): continuation.yield(.tool(key, call))
            }
        }
        if !turn.reply.isEmpty {
            continuation.yield(.message(ItemKey(thread: threadID, turn: id, item: "reply"), text: turn.reply, final: true))
        }
        if let approval = turn.approval {
            let key = ItemKey(thread: threadID, turn: id, item: "command")
            continuation.yield(.approval(ApprovalRequest(id: .string("approval-\(sent)"), kind: .command,
                                                         key: key, params: approval)))
        } else if !turn.toolApprovals.isEmpty {
            for (index, params) in turn.toolApprovals.enumerated() {
                let key = ItemKey(thread: threadID, turn: id, item: "tool-\(index)")
                continuation.yield(.approval(ApprovalRequest(id: .string("tool-approval-\(sent)-\(index)"), kind: .tool,
                                                             key: key, params: params)))
            }
        } else if !turn.holds {
            continuation.yield(.completed(thread: threadID, turn: id, status: turn.status, error: nil))
        }
        if sent == turns.count, let disconnectAfterLastTurn {
            continuation.finish(throwing: CodexFailure(disconnectAfterLastTurn))
        }
        return id
    }

    func setPermissionMode(_ mode: String) async throws { continuation.yield(.permissionMode(mode)) }

    func interrupt(threadID: String, turnID: String) async throws {}

    func answer(_ request: ApprovalRequest, allow: Bool) async throws {}

    func close() async {
        continuation.finish()
    }
}

/// A terminal without a shell: shows fixed output and ignores input.
final class FixtureTerminalConnection: TerminalConnection {
    static let output = [
        "quetzal-copy-agent-message % git status",
        "On branch feat/copy-agent-message",
        "nothing to commit, working tree clean",
        "quetzal-copy-agent-message % "
    ].joined(separator: "\r\n")

    private let startError: TerminalStartError?
    private let ended: ShellExit?
    let hasRunningCommand: Bool

    /// ended is how the shell exits right after its output. nil keeps it running.
    init(startError: TerminalStartError?, ended: ShellExit?, hasRunningCommand: Bool) {
        self.startError = startError
        self.ended = ended
        self.hasRunningCommand = hasRunningCommand
    }

    func start(in directory: URL, size: TerminalSize, output: @escaping (ArraySlice<UInt8>) -> Void,
               exit: @escaping (ShellExit) -> Void) throws(TerminalStartError) {
        if let startError { throw startError }
        output(ArraySlice(Data(Self.output.utf8)))
        if let ended { exit(ended) }
    }

    func send(_ data: ArraySlice<UInt8>) {}
    func resize(_ size: TerminalSize) {}
    func close() async {}
}

/// A command without a process: shows fixed output and runs until it gets endInput or is closed.
final class FixtureCommandConnection: TerminalConnection {
    /// Ends the command with exit status 1.
    static let endInput = "end"

    private let output: [String]
    private let startError: TerminalStartError?
    private var exit: ((ShellExit) -> Void)?
    let hasRunningCommand = false

    init(output: [String], startError: TerminalStartError?) {
        self.output = output
        self.startError = startError
    }

    func start(in directory: URL, size: TerminalSize, output: @escaping (ArraySlice<UInt8>) -> Void,
               exit: @escaping (ShellExit) -> Void) throws(TerminalStartError) {
        if let startError { throw startError }
        self.exit = exit
        output(ArraySlice(Data(self.output.joined(separator: "\r\n").utf8)))
    }

    func send(_ data: ArraySlice<UInt8>) {
        if data.elementsEqual(Self.endInput.utf8) { exit?(.status(1)) }
    }

    func resize(_ size: TerminalSize) {}
    func close() async { exit = nil }
}

/// Closes its window, then shows alerts as plugins' errors do.
private struct PluginAlertFixture: View {
    let appearance: UIFixture.Appearance
    @Environment(\.dismissWindow) private var dismissWindow

    private static let first = PluginAlert.loadingFailed("review", UIFixture.pluginFailure)
    private static let second = PluginAlert.loadingFailed("notes", PluginFailure(
        position: UIFixture.pluginPosition("notes", line: nil), message: "init.lua is missing"))

    var body: some View {
        Text("Closing this window")
            .padding()
            .task {
                // An alert outside a window doesn't follow preferredColorScheme.
                NSApp.appearance = NSAppearance(named: appearance == .dark ? .darkAqua : .aqua)
                dismissWindow()
                Self.showAlerts()
            }
    }

    /// Requests the second alert only if a main actor task and then a main queue block from another thread run while
    /// the first one is open.
    private static func showAlerts() {
        let alerts = PluginAlerts { $0.runModal() }
        alerts.show(first)
        // Closing the window cancels the view's own task.
        Task {
            let deadline = ContinuousClock.now + .seconds(5)
            while NSApp.modalWindow == nil {
                guard ContinuousClock.now < deadline else { return }
                try? await Task.sleep(for: .milliseconds(10))
            }
            DispatchQueue.global().async {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        if NSApp.modalWindow != nil { alerts.show(second) }
                    }
                }
            }
        }
    }
}

struct UIFixtureRoot: View {
    let fixture: UIFixture
    /// nil unless the scenario loads plugins.
    let plugins: PluginHost?
    @State private var session: ChatSession
    @State private var worktreeStart: WorktreeSessionStart
    @State private var repositories: RepositoryList
    @State private var sessions: SessionStore
    @State private var terminals: TerminalStore
    @State private var updates = AppUpdates(fixtureChecksAutomatically: true)
    /// The session whose Close Session asks for confirmation, once prepare has started it.
    @State private var closing: SessionID?
    /// The worktree whose Close Terminal asks for confirmation, once prepare has shown its terminal.
    @State private var closingTerminal: GitWorktree?
    /// The repository or folder whose removal asks for confirmation.
    @State private var removing: RepositoryID?

    init(fixture: UIFixture, plugins: PluginHost?) {
        self.fixture = fixture
        self.plugins = plugins
        _session = State(initialValue: fixture.makeSession())
        _worktreeStart = State(initialValue: fixture.makeWorktreeStart())
        _repositories = State(initialValue: fixture.makeRepositories())
        _sessions = State(initialValue: fixture.makeSessions())
        _terminals = State(initialValue: fixture.makeTerminals())
        // The text about a folder outside Git needs the folder loaded, so remove-folder asks after prepare.
        _removing = State(initialValue: fixture.scenario == .removeFolder ? nil : fixture.removing)
    }

    var body: some View {
        if fixture.scenario == .pluginAlert {
            PluginAlertFixture(appearance: fixture.appearance)
        } else if fixture.showsSettings {
            // The Settings scene would read the user's saved settings, so show its content here with the fixture store.
            SettingsTabs(plugins: plugins, tab: fixture.settingsTab, pendingFolder: fixture.pendingFolder,
                         fixtureList: fixture.pluginList)
                // Tabs stretch in a window group's window, and the Settings window fits the tab.
                .fixedSize()
                .environment(repositories)
                .environment(updates)
                .defaultAppStorage(UIFixture.defaults)
                .preferredColorScheme(fixture.colorScheme)
        } else {
            ContentView(session: session, makeSession: fixture.makeSession, worktreeStart: worktreeStart,
                        removing: removing, closing: closing, closingTerminal: closingTerminal,
                        startProvider: fixture.startProvider)
                // The confirmation is the window's initial state, so the window is made again once the session,
                // terminal, or folder exists.
                .id(closing)
                .id(closingTerminal?.id)
                .id(removing)
                .environment(repositories)
                .environment(sessions)
                .environment(terminals)
                .task {
                    closing = await fixture.prepare(session: session, worktreeStart: worktreeStart,
                                                    repositories: repositories, sessions: sessions, terminals: terminals)
                    closingTerminal = fixture.closingTerminal
                    removing = fixture.removing
                }
                .defaultAppStorage(UIFixture.defaults)
                .preferredColorScheme(fixture.colorScheme)
                .frame(width: fixture.windowSize.width, height: fixture.windowSize.height)
        }
    }
}

/// Settings kept in memory, so that no other process sees them and no file is left, however the app ends.
private nonisolated final class FixtureDefaults: UserDefaults {
    private var values: [String: Any] = [:]

    override func object(forKey key: String) -> Any? { values[key] }

    override func set(_ value: Any?, forKey key: String) {
        willChangeValue(forKey: key)
        values[key] = value
        didChangeValue(forKey: key)
        // @AppStorage doesn't use KVO for a key that contains a dot, such as "Codex.model".
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    override func removeObject(forKey key: String) { set(nil, forKey: key) }
}
#endif
