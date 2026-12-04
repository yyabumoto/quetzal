import SwiftUI

struct ContentView: View {
    @Environment(RepositoryList.self) private var repositories
    @State private var session: ChatSession
    @State private var worktreeStart: WorktreeSessionStart

    init() {
        self.init(session: ChatSession(namer: .live), worktreeStart: WorktreeSessionStart(namer: .live))
    }

    init(session: ChatSession, worktreeStart: WorktreeSessionStart) {
        _session = State(initialValue: session)
        _worktreeStart = State(initialValue: worktreeStart)
    }

    var body: some View {
        NavigationSplitView {
            WorktreeSidebar(repositories: repositories, selectedItem: worktreeStart.selectedItem,
                            onSelect: { worktreeStart.request($0, sessionActive: session.phase != .setup) },
                            onOpen: open)
                .disabled(worktreeStart.isStarting)
                .navigationSplitViewColumnWidth(min: 200, ideal: 260)
        } detail: {
            Group {
                if session.phase == .setup || worktreeStart.isStarting {
                    StartView(state: worktreeStart, session: session,
                              onWorktreeCreated: { repositories.show($1, in: $0) })
                } else {
                    ChatView(session: session)
                }
            }
            .frame(minWidth: 520, minHeight: 380)
        }
        .alert("End the current session?", isPresented: switchAlert, presenting: worktreeStart.pendingTarget) { target in
            Button("End Session", role: .destructive) {
                // 先に作業先を切り替える。close() を先に待つと、その間に古い作業先の開始画面が出る。
                worktreeStart.confirmSwitch(to: target)
                Task { await session.close() }
            }
            Button("Cancel", role: .cancel) { worktreeStart.cancelSwitch() }
        } message: { target in
            Text(switchMessage(target))
        }
        .onChange(of: repositories.version, initial: true) {
            worktreeStart.repositoriesChanged(repositories, session: session)
        }
        .task { repositories.loadSaved() }
        .onDisappear {
            worktreeStart.cancel()
            Task { await session.close() }
        }
    }

    /// Adds the folder to the list and selects its New Worktree once it loads, unless this window chose
    /// something else in the meantime.
    private func open(_ folder: URL) {
        let token = worktreeStart.beginOpening()
        let opening = repositories.open(folder)
        Task {
            guard let id = await opening.value, let target = repositories.target(for: .newWorktree(id)) else { return }
            worktreeStart.finishOpening(token, target: target, sessionActive: session.phase != .setup)
        }
    }

    private func switchMessage(_ target: WorkTarget) -> String {
        switch target {
        case .existing(let selection, _):
            "Switch to \(selection.worktree.directory.path). The current conversation will close and can't be restored."
        case .newWorktree:
            "Switch to a new worktree. The current conversation will close and can't be restored."
        }
    }

    private var switchAlert: Binding<Bool> {
        Binding(
            get: { worktreeStart.pendingTarget != nil },
            set: { if !$0 { worktreeStart.cancelSwitch() } }
        )
    }
}

struct StartView: View {
    @Bindable var state: WorktreeSessionStart
    let session: ChatSession
    let onWorktreeCreated: (RepositoryID, RepositoryWorktrees) -> Void
    @State private var provider = Provider.codex
    @State private var codexDraft = SessionSettingsDraft()
    @State private var claudeDraft = SessionSettingsDraft()

    var body: some View {
        VStack(spacing: 0) {
            Form {
                worktree
                if let step = state.step {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(step.label)
                        Spacer()
                        Button("Cancel", action: state.cancel)
                    }
                } else if let error = state.error {
                    Text(error).foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                MessageInput(provider: provider, text: $state.draft, isEditable: !state.isStarting,
                             action: .send(enabled: state.canSend, help: state.unavailableReason ?? "Send", perform: send))
                SessionStatusLine(
                    provider: provider, providerSelection: $provider, settings: statusSettings,
                    saved: ModelSettings(model: defaultModel, effort: defaultEffort)
                )
                .id(provider)
                .disabled(state.isStarting)
            }
            .padding()
        }
    }

    @ViewBuilder
    private var worktree: some View {
        if !state.hasRepository {
            Text("Open a repository in the sidebar to start a session.").foregroundStyle(.secondary)
        } else {
            switch state.target {
            case nil:
                Text("Select a worktree in the sidebar.").foregroundStyle(.secondary)
            case .existing(let selection, _):
                LabeledContent("Worktree") {
                    Text(verbatim: selection.worktree.directory.path).textSelection(.enabled)
                }
            case .newWorktree(let repository, _):
                LabeledContent("Worktree") { Text("New Worktree") }
                Text(repository.newWorktree.unavailableReason ?? newWorktreeDescription(repository.newWorktree))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func newWorktreeDescription(_ support: NewWorktreeSupport) -> String {
        guard case .available(let branch?) = support else {
            return "Sending the first message creates a branch and worktree from origin's default branch, named from the message."
        }
        return "Sending the first message creates a branch and worktree from origin/\(branch), named from the message."
    }

    @AppStorage(Provider.codex.key("model")) private var codexModel = ""
    @AppStorage(Provider.codex.key("effort")) private var codexEffort = ""
    @AppStorage(Provider.claudeCode.key("model")) private var claudeModel = ""
    @AppStorage(Provider.claudeCode.key("effort")) private var claudeEffort = ""

    private var settingsDraft: SessionSettingsDraft { provider == .codex ? codexDraft : claudeDraft }
    private var defaultModel: String { provider == .codex ? codexModel : claudeModel }
    private var defaultEffort: String { provider == .codex ? codexEffort : claudeEffort }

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
        state.start(SessionLaunch(provider: provider, settings: settings), session: session,
                    executable: { Self.chooseExecutable(provider) }, onWorktreeCreated: onWorktreeCreated)
    }

    private static func chooseExecutable(_ provider: Provider) -> ExecutableChoice {
        if let found = provider == .codex ? CodexClient.findExecutable() : ClaudeCodeClient.findExecutable() {
            return .found(found)
        }
        let panel = NSOpenPanel()
        panel.message = "Choose the \(provider.rawValue) CLI executable to start this session."
        panel.prompt = "Use \(provider.rawValue)"
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let chosen = panel.url else { return .canceled }
        return ChildProcess.isExecutable(chosen) ? .found(chosen) : .notExecutable
    }
}
