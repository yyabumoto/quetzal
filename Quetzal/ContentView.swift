import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(RepositoryList.self) private var repositories
    @Environment(SessionStore.self) private var sessions
    @Environment(TerminalStore.self) private var terminals
    @Environment(\.commandKeyboard) private var commandKeyboard
    /// The session the setup screen starts. Replaced once its first request is accepted and the store takes it.
    @State private var session: ChatSession
    @State private var worktreeStart: WorktreeSessionStart
    @SceneStorage("Sidebar.selection") private var savedSelection = ""
    @State private var windowID = UUID()
    /// The repository whose removal waits for confirmation.
    @State private var removing: RepositoryID?
    /// The session whose Close Session waits for confirmation.
    @State private var closing: SessionID?
    /// The worktree whose Close Terminal waits for confirmation.
    @State private var closingTerminal: GitWorktree?
    private let makeSession: () -> ChatSession
    private let startProvider: Provider

    init() {
        self.init(session: ChatSession(namer: .live), makeSession: { ChatSession(namer: .live) },
                  worktreeStart: WorktreeSessionStart(namer: .live))
    }

    /// makeSession creates the setup screen's next session after session starts. startProvider is the provider the setup
    /// screen shows first.
    init(session: ChatSession, makeSession: @escaping () -> ChatSession, worktreeStart: WorktreeSessionStart,
         removing: RepositoryID? = nil, closing: SessionID? = nil, closingTerminal: GitWorktree? = nil,
         startProvider: Provider = .codex) {
        self.makeSession = makeSession
        self.startProvider = startProvider
        _session = State(initialValue: session)
        _worktreeStart = State(initialValue: worktreeStart)
        _removing = State(initialValue: removing)
        _closing = State(initialValue: closing)
        _closingTerminal = State(initialValue: closingTerminal)
    }

    var body: some View {
        NavigationSplitView {
            WorktreeSidebar(repositories: repositories, sessions: sessions, selectedItem: worktreeStart.selectedItem,
                            onStartNew: { worktreeStart.requestNewSession(in: repositories) },
                            onSelectSession: { worktreeStart.selectSession($0, in: $1) },
                            onNewSession: { worktreeStart.request($0) },
                            onCloseSession: closeSession,
                            onOpen: open, onRemove: remove)
                .disabled(worktreeStart.isStarting)
                .navigationSplitViewColumnWidth(min: 200, ideal: 260)
        } detail: {
            VSplitView {
                // One pane whatever it shows. Without the stack, another session's view is a new pane, which moves the
                // divider.
                VStack(spacing: 0) {
                    if let id = worktreeStart.selectedSession, let selected = sessions.session(id) {
                        ChatView(session: selected, onResume: { resume(id) }, onOpenCommand: openCommand)
                            .id(id)
                    } else {
                        StartView(state: worktreeStart, session: session, startProvider: startProvider,
                                  repositories: repositories, onOpen: open,
                                  isInUseElsewhere: { repositories.isUsing($0, otherThan: windowID) || sessions.isUsing($0) },
                                  onWorktreesChanged: { repositories.show($1, in: $0) },
                                  onStarted: started)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
                if let worktree = shownTerminal {
                    TerminalPanel(worktree: worktree, window: windowID, onClose: { closeTerminal(worktree) })
                        // VSplitView opens a new pane at its minimum height and ignores idealHeight.
                        .frame(maxWidth: .infinity, minHeight: 200, maxHeight: .infinity)
                }
            }
            // Keeps the split view from extending under the title bar. There, the terminal of a window that opens with
            // one shown gets a gap of the title bar's height above it.
            .padding(.top, 1)
            // With a terminal, room for both panes at their minimum, the divider, and the padding above.
            .frame(minWidth: 520, minHeight: shownTerminal == nil ? 380 : 402)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(terminalToggle.title, systemImage: "terminal", action: terminalToggle.toggle)
                        .labelStyle(.iconOnly)
                        .disabled(!terminalToggle.isAvailable)
                        .help(terminalToggle.isAvailable ? terminalToggle.title : "Select a worktree or folder to open its terminal.")
                }
            }
        }
        .background(alignment: .topLeading) {
            if let commandKeyboard {
                CommandWindowAnchor(keyboard: commandKeyboard, kind: .mainWindow, conversation: commandConversation,
                                    focus: commandFocus)
                    .frame(width: 0, height: 0)
            }
        }
        .focusedSceneValue(\.terminalToggle, terminalToggle)
        .alert(Text(removeTitle), isPresented: removeAlert, presenting: removing) { id in
            Button("Remove", role: .destructive) { removeRepository(id) }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            Text(removeMessage(id))
        }
        .alert(Text(closeTitle), isPresented: closeAlert, presenting: closing) { id in
            Button("Close Session", role: .destructive) { Task { await sessions.close(id) } }
            Button("Cancel", role: .cancel) {}
        } message: { id in
            let session = sessions.session(id)
            Text(Self.closeMessage(provider: session?.provider.rawValue ?? "the CLI",
                                   runsRequest: session?.hasRequest != false,
                                   runsCommand: session?.hasRunningCommand == true))
        }
        .alert(Text(closeTerminalTitle), isPresented: closeTerminalAlert, presenting: closingTerminal) { worktree in
            Button("Close Terminal", role: .destructive) { Task { await terminals.close(worktree) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("A command is running in this terminal. Closing it ends the shell and the command.")
        }
        .onChange(of: shownTerminal?.resolvedDirectory, initial: true) {
            terminals.display(shownTerminal, in: windowID)
        }
        .onChange(of: worktreeStart.sessionPlace(), initial: true) { _, place in
            repositories.setSession(place, window: windowID)
        }
        .onChange(of: repositories.version, initial: true) {
            worktreeStart.repositoriesChanged(repositories, sessions: sessions)
        }
        .onChange(of: worktreeStart.selectionToSave) { _, selection in
            guard let selection else { return }
            savedSelection = selection.json
        }
        .onChange(of: worktreeStart.lastChoice) { _, choice in
            guard let choice else { return }
            repositories.saveLastSelection(choice.selection)
        }
        .task {
            repositories.loadSaved()
            worktreeStart.beginRestoring(SavedSelection(sceneValue: savedSelection, repositories: repositories),
                                         in: repositories, sessions: sessions)
        }
        .onDisappear {
            // Started sessions and terminals belong to their stores and keep running. Only this window's startup stops.
            worktreeStart.cancel()
            repositories.setSession(nil, window: windowID)
            terminals.display(nil, in: windowID)
            Task { await session.close() }
        }
    }

    private func commandConversation() -> CommandConversation? {
        worktreeStart.selectedSession.flatMap(sessions.session).map { CommandConversation($0) }
    }

    private func commandFocus(_ responder: NSResponder?) -> KeyFocus? {
        // The composer is the main window's only editable text.
        var surface = (responder as? NSTextView)?.isEditable == true ? KeySurface.composer : .other
        var view = responder as? NSView
        while let ancestor = view {
            if ancestor is TerminalContainer { surface = .terminal }
            view = ancestor.superview
        }

        let phase: KeyPhase
        if let id = worktreeStart.selectedSession, let selected = sessions.session(id) {
            switch selected.phase {
            case .setup: phase = .setup
            case .connecting, .resuming: phase = .launching
            case .ready: phase = .activeIdle
            case .sending, .running, .interrupting: phase = .activeTurn
            case .disconnected, .closed: phase = .disconnected
            }
        } else {
            phase = worktreeStart.isStarting ? .launching : .setup
        }
        // Feature adapters opt their other responders into a named surface as their commands migrate.
        return KeyFocus(context: KeyContext(scene: .mainWindow, surface: surface, phase: phase))
    }

    /// The store takes the session whose first request was accepted, and the setup screen gets a new one.
    private func started(_ started: ChatSession, at target: WorkTarget) -> (target: WorkTarget?, session: SessionID?) {
        let selection = sessions.adoptStarted(started, at: target, in: repositories)
        session = makeSession()
        return selection
    }

    /// Shows a running command of the selected session in the terminal panel.
    private func openCommand(_ run: CommandRun) {
        guard let (worktree, repository) = terminalWorktree else { return }
        terminals.showCommand(run, in: worktree, from: repository, window: windowID)
    }

    /// Records the repository of the selected row before a closed or disconnected session resumes or runs a command.
    private func resume(_ id: SessionID) {
        guard let repository = worktreeStart.target?.repositoryID else { return }
        sessions.beginResume(id, in: repository)
    }

    /// Adds the folder to the list and, once it loads, selects its New Worktree or, outside Git, the folder, unless
    /// this window chose something else in the meantime.
    private func open(_ folder: URL) {
        let token = worktreeStart.beginOpening()
        let opening = repositories.open(folder)
        Task {
            guard let id = await opening.value, let target = repositories.openingTarget(of: id) else { return }
            worktreeStart.finishOpening(token, target: target)
        }
    }

    /// Removes the repository from the list, asking first when a window is starting a session in it, a session's CLI or
    /// command started from it is running, or a command is running in a terminal opened from it.
    private func remove(_ id: RepositoryID) {
        if hasSession(in: id) || terminals.hasRunningCommand(in: id) {
            removing = id
        } else {
            removeRepository(id)
        }
    }

    private func removeRepository(_ id: RepositoryID) {
        sessions.closeSessions(in: id)
        terminals.closeTerminals(in: id)
        repositories.remove(id)
    }

    /// Whether a window is starting a session in the repository or a session's CLI or command started from it is running.
    private func hasSession(in id: RepositoryID) -> Bool {
        repositories.hasSession(in: id) || sessions.hasLiveSession(in: id)
    }

    private func removeMessage(_ id: RepositoryID) -> String {
        Self.removeMessage(isRepository: isRepository(id), hasSession: hasSession(in: id),
                           sessionRunsCommand: sessions.hasRunningCommand(in: id),
                           hasTerminals: terminals.hasTerminals(in: id),
                           terminalRunsCommand: terminals.hasRunningCommand(in: id))
    }

    /// false when id is known to be a folder outside Git.
    private func isRepository(_ id: RepositoryID) -> Bool {
        guard case .loaded(let repository) = repositories.entry(id)?.contents else { return true }
        return repository.isRepository
    }

    /// What removing a repository or a folder outside Git stops, for its confirmation.
    nonisolated static func removeMessage(isRepository: Bool, hasSession: Bool, sessionRunsCommand: Bool,
                                          hasTerminals: Bool, terminalRunsCommand: Bool) -> String {
        if terminalRunsCommand, !hasSession {
            return "A command is running in a terminal of this \(isRepository ? "repository" : "folder"). Removing it "
                + "closes its terminals and ends those commands. The folder isn't changed."
        }
        var message = isRepository
            ? "A session is running or starting in this repository. Removing it stops those sessions. They return "
                + "with their history when you open the repository again. The folder isn't changed, except that a startup "
                + "that is stopped removes the branch and worktree it created."
            : "A session is running or starting in this folder. Removing it stops those sessions. They return with "
                + "their history when you open the folder again before quitting Quetzal. The folder isn't changed."
        if sessionRunsCommand { message += " Commands running in those sessions are stopped too." }
        if terminalRunsCommand {
            message += " Removing it also closes its terminals and ends the commands running in them."
        } else if hasTerminals {
            message += " Removing it also closes its terminals."
        }
        return message
    }

    /// What Close Session stops, for its confirmation.
    nonisolated static func closeMessage(provider: String, runsRequest: Bool, runsCommand: Bool) -> String {
        if runsCommand, !runsRequest {
            return "A command is running in this session. Closing it stops the command, and its result isn't sent. The "
                + "session stays in the sidebar, and sending a message resumes it."
        }
        let message = "This session is running a request or waiting for approval. Closing it stops \(provider) and ends "
            + "that request. The session stays in the sidebar, and sending a message resumes it."
        return runsCommand ? message + " Closing it also stops the command running in this session." : message
    }

    /// Asks first only while the session runs a request or a command or waits for approval.
    private func closeSession(_ id: SessionID) {
        if sessions.needsConfirmationToClose(id) {
            closing = id
        } else {
            Task { await sessions.close(id) }
        }
    }

    /// The selected worktree, or the selected session's, and its repository. nil when neither is selected.
    private var terminalWorktree: (worktree: GitWorktree, repository: RepositoryID)? {
        guard case .existing(let selection, let repository) = worktreeStart.target else { return nil }
        return (selection.worktree, repository)
    }

    /// The worktree whose terminal the panel shows. nil when there is no panel.
    private var shownTerminal: GitWorktree? {
        terminalWorktree.flatMap { terminals.isShown($0.worktree) ? $0.worktree : nil }
    }

    private var terminalToggle: TerminalToggle {
        TerminalToggle(isShown: shownTerminal != nil, isAvailable: terminalWorktree != nil) {
            guard let (worktree, repository) = terminalWorktree else { return }
            if terminals.isShown(worktree) {
                terminals.hide(worktree)
            } else {
                terminals.show(worktree, from: repository, window: windowID)
            }
        }
    }

    /// Asks first only while a command runs in the terminal.
    private func closeTerminal(_ worktree: GitWorktree) {
        if terminals.needsConfirmationToClose(worktree) {
            closingTerminal = worktree
        } else {
            Task { await terminals.close(worktree) }
        }
    }

    private var closeTerminalTitle: String {
        "Close the terminal for “\(closingTerminal?.directory.lastPathComponent ?? "")”?"
    }

    private var closeTerminalAlert: Binding<Bool> {
        Binding(
            get: { closingTerminal != nil },
            set: { if !$0 { closingTerminal = nil } }
        )
    }

    private var closeTitle: String {
        let record = closing.flatMap { sessions.record($0) }
        return "Close “\(record?.name ?? record?.provider.rawValue ?? "")”?"
    }

    private var closeAlert: Binding<Bool> {
        Binding(
            get: { closing != nil },
            set: { if !$0 { closing = nil } }
        )
    }

    private var removeTitle: String {
        "Remove “\(removing.flatMap { repositories.entry($0)?.title } ?? "")” from the sidebar?"
    }

    private var removeAlert: Binding<Bool> {
        Binding(
            get: { removing != nil },
            set: { if !$0 { removing = nil } }
        )
    }
}

struct StartView: View {
    @Bindable var state: WorktreeSessionStart
    let session: ChatSession
    let repositories: RepositoryList
    /// Open Folder… in the folder menu.
    let onOpen: (URL) -> Void
    let isInUseElsewhere: (URL) -> Bool
    let onWorktreesChanged: (RepositoryID, RepositoryWorktrees) -> Void
    let onStarted: (ChatSession, WorkTarget) -> (target: WorkTarget?, session: SessionID?)
    @State private var provider: Provider
    @State private var codexDraft = SessionSettingsDraft()
    @State private var claudeDraft = SessionSettingsDraft()

    init(state: WorktreeSessionStart, session: ChatSession, startProvider: Provider = .codex,
         repositories: RepositoryList, onOpen: @escaping (URL) -> Void,
         isInUseElsewhere: @escaping (URL) -> Bool,
         onWorktreesChanged: @escaping (RepositoryID, RepositoryWorktrees) -> Void,
         onStarted: @escaping (ChatSession, WorkTarget) -> (target: WorkTarget?, session: SessionID?)) {
        self.state = state
        self.session = session
        self.repositories = repositories
        self.onOpen = onOpen
        self.isInUseElsewhere = isInUseElsewhere
        self.onWorktreesChanged = onWorktreesChanged
        self.onStarted = onStarted
        _provider = State(initialValue: startProvider)
    }

    var body: some View {
        GeometryReader { pane in
            // Scrolls when the pane is too short, as in a small window with a terminal.
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    WorkTargetMenus(repositories: repositories, target: state.target, onSelect: state.request, onOpen: onOpen)
                        .disabled(state.isStarting)
                    MessageInput(provider: provider, text: $state.draft, isEditable: !state.isStarting,
                                 action: .send(enabled: state.canSend, help: state.unavailableReason ?? "Send", perform: send))
                    SessionStatusLine(
                        provider: provider, providerSelection: $provider, settings: statusSettings,
                        saved: ModelSettings(model: defaultModel, effort: defaultEffort),
                        permissionMode: provider == .claudeCode ? $claudeDraft.permissionMode : nil
                    )
                    .id(provider)
                    .disabled(state.isStarting)
                    if let step = state.step {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(step.label)
                            Spacer()
                            if step.canCancel { Button("Cancel", action: state.cancel) }
                        }
                    } else {
                        if let error = state.error {
                            Text(error).foregroundStyle(.red)
                        }
                        switch state.removal {
                        case .failed(let reason): Text(reason).foregroundStyle(.red)
                        case .kept(let reason): Text(reason).foregroundStyle(.secondary)
                        case .removed, nil: EmptyView()
                        }
                        targetDescription.foregroundStyle(.secondary)
                        ForEach(worktreeNotes, id: \.self) { Text($0).foregroundStyle(.secondary) }
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, minHeight: pane.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// Where sending starts the session, or why it can't.
    @ViewBuilder
    private var targetDescription: some View {
        if let reason = state.unavailableReason {
            Text(reason)
        } else {
            switch state.target {
            case nil:
                EmptyView()
            case .existing(let selection, _):
                let directory = selection.worktree.directory
                Text(verbatim: selection.repository.isRepository ? directory.path : directory.abbreviatedPath)
                    .textSelection(.enabled)
            case .newWorktree(let repository, _):
                Text(newWorktreeDescription(repository.newWorktree))
                if case .available(_, let path) = repository.newWorktree {
                    Text(verbatim: location.folder(for: path).abbreviatedPath)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    /// What the worktree menu can't show, other than the reason in the target's description.
    private var worktreeNotes: [String] {
        guard let repository = state.target?.repository else { return [] }
        var notes: [String] = []
        if !repository.entries.contains(where: { !$0.isPrunable }) {
            notes.append("This repository has no available worktrees.")
        }
        switch repository.mainLocation {
        case .gitCandidate:
            notes.append("The worktree menu uses the main path reported by Git. If the main checkout is elsewhere, "
                         + "open that folder directly.")
        case .unavailable where state.unavailableReason == nil:
            notes.append("Git could not locate the main worktree. To select it, open its folder directly.")
        case .unavailable, .bare, .confirmed, .notGit:
            break
        }
        return notes
    }

    private func newWorktreeDescription(_ support: NewWorktreeSupport) -> String {
        guard case .available(let branch?, _) = support else {
            return "Sending the first message creates a branch and worktree from origin's default branch, named from the message."
        }
        return "Sending the first message creates a branch and worktree from origin/\(branch), named from the message."
    }

    @AppStorage(Provider.codex.key("model")) private var codexModel = ""
    @AppStorage(Provider.codex.key("effort")) private var codexEffort = ""
    @AppStorage(Provider.claudeCode.key("model")) private var claudeModel = ""
    @AppStorage(Provider.claudeCode.key("effort")) private var claudeEffort = ""
    @AppStorage(NewWorktreeLocation.key) private var worktreeFolder = ""

    private var settingsDraft: SessionSettingsDraft { provider == .codex ? codexDraft : claudeDraft }
    private var defaultModel: String { provider == .codex ? codexModel : claudeModel }
    private var defaultEffort: String { provider == .codex ? codexEffort : claudeEffort }
    private var location: NewWorktreeLocation { NewWorktreeLocation(saved: worktreeFolder) }

    private var statusSettings: Binding<ModelSettings> {
        let selectedDraft = provider == .codex ? $codexDraft : $claudeDraft
        return Binding(
            get: { selectedDraft.wrappedValue.settings(defaultModel: defaultModel, defaultEffort: defaultEffort) },
            set: { updated in
                var draft = selectedDraft.wrappedValue
                let current = draft.settings(defaultModel: defaultModel, defaultEffort: defaultEffort)
                if current.model != updated.model { draft.model = updated.model ?? "" }
                if current.effort != updated.effort { draft.effort = updated.effort ?? "" }
                selectedDraft.wrappedValue = draft
            }
        )
    }

    private func send() {
        let provider = self.provider
        let settings = settingsDraft.settings(defaultModel: defaultModel, defaultEffort: defaultEffort)
        state.start(SessionLaunch(provider: provider, settings: settings, location: location), session: session,
                    executable: { ExecutableChooser.choose(provider) }, isInUseElsewhere: isInUseElsewhere,
                    onWorktreesChanged: onWorktreesChanged, onStarted: onStarted)
    }
}

/// Finds the CLI, or asks for it with a file panel when it isn't installed in a known place.
enum ExecutableChooser {
    /// The CLI in a known place. nil when it isn't installed in one.
    static func find(_ provider: Provider) -> URL? {
        provider == .codex ? CodexClient.findExecutable() : ClaudeCodeClient.findExecutable()
    }

    static func choose(_ provider: Provider) -> ExecutableChoice {
        if let found = find(provider) { return .found(found) }
        let panel = NSOpenPanel()
        panel.message = "Choose the \(provider.rawValue) CLI executable to start this session."
        panel.prompt = "Use \(provider.rawValue)"
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let chosen = panel.url else { return .canceled }
        return ChildProcess.isExecutable(chosen) ? .found(chosen) : .notExecutable
    }
}
