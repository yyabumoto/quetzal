import AppKit
import SwiftUI

struct ChatView: View {
    @Bindable var session: ChatSession
    /// Called right before a message resumes a closed or disconnected session, or a command runs in one.
    let onResume: () -> Void
    /// Open in Terminal.
    let onOpenCommand: (CommandRun) -> Void
    @State private var following = EndFollowing()
    @Environment(\.commandRegistry) private var commandRegistry
    @AppStorage private var savedModel: String
    @AppStorage private var savedEffort: String
    @AppStorage(ChatTextWidth.key) private var textWidth = ChatTextWidth.normal

    init(session: ChatSession, onResume: @escaping () -> Void = {}, onOpenCommand: @escaping (CommandRun) -> Void = { _ in }) {
        self.session = session
        self.onResume = onResume
        self.onOpenCommand = onOpenCommand
        _savedModel = AppStorage(wrappedValue: "", session.provider.key("model"))
        _savedEffort = AppStorage(wrappedValue: "", session.provider.key("effort"))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(session.title ?? session.provider.rawValue).font(.headline)
                    Text(session.worktree?.path ?? "").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
            }
            .padding()
            Divider()
            switch session.history {
            case .loading:
                ProgressView("Loading history…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable(let reason):
                ContentUnavailableView {
                    Label("History Unavailable", systemImage: "clock.badge.exclamationmark")
                } description: {
                    Text("Quetzal couldn't read this session's history from \(session.provider.rawValue). "
                         + "Sending a message resumes the conversation.\n\(reason)")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .live, .notLoaded:
                GeometryReader { conversation(paneWidth: $0.size.width) }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                let toolApprovals = session.approvalSnapshots.filter { $0.request.kind == .tool }
                if let snapshot = toolApprovals.first {
                    ToolApprovalCard(snapshot: snapshot, waiting: toolApprovals.count - 1,
                                     isAnswering: session.answering.contains(snapshot.request.id)) { allow in
                        commandRegistry?.answer(snapshot, allow: allow, in: session)
                    }
                    .id(snapshot.request.id)
                }
                if let notice = session.notice {
                    Text(verbatim: notice).foregroundStyle(.red).textSelection(.enabled)
                }
                if session.phase == .disconnected {
                    Text("The CLI disconnected. Sending a message resumes this session.").foregroundStyle(.secondary)
                }
                if session.phase == .resuming { Text("Resuming…") }
                if session.phase == .sending { Text("Sending…") }
                if session.phase == .running {
                    ProgressView().controlSize(.small).accessibilityLabel("Running").accessibilityIdentifier("RequestRunning")
                }
                if session.phase == .interrupting { Text("Interrupting…") }
                MessageInput(provider: session.provider, text: $session.draft, isEditable: session.canEditDraft,
                             action: messageAction)
                SessionStatusLine(
                    provider: session.provider, providerSelection: nil,
                    settings: Binding(get: { session.settings }, set: session.updateSettings),
                    saved: ModelSettings(model: savedModel, effort: savedEffort),
                    permissionMode: session.provider == .claudeCode ? permissionMode : nil
                )
                .disabled(!session.canEditSettings)
            }
            .frame(maxWidth: textWidth.maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding()
            // A tool approval takes the height it needs from the conversation.
            .layoutPriority(1)
        }
        // Selecting a closed session, or closing the one shown, reads its history from the CLI.
        .onChange(of: session.history, initial: true) { _, history in
            if history == .notLoaded { session.loadHistoryIfNeeded() }
        }
    }

    private func conversation(paneWidth: CGFloat) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(session.messages) { message in
                        let isUser = message.author == .user
                        VStack(alignment: isUser ? .trailing : .leading, spacing: 4) {
                            if message.showsAuthor {
                                Text(message.author.rawValue).font(.caption.bold()).foregroundStyle(.secondary)
                            }
                            content(of: message)
                        }
                        .padding(.leading, isUser ? 32 : 0)
                        .frame(maxWidth: .infinity, alignment: isUser ? .trailing : .leading)
                    }
                    ForEach(session.approvalSnapshots.filter { $0.request.kind != .tool }, id: \.request.id) { snapshot in
                        approvalCard(snapshot)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: textWidth.maxWidth, alignment: .leading)
                // Centers the column in the pane, less the default padding. Centering it in the scroll view's content would
                // move it away from the composer's column when a scroll bar takes up space.
                .padding(.leading, max(0, (paneWidth - textWidth.maxWidth) / 2 - 16))
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Keeps thinking, tool calls, and the output of a command in view. defaultScrollAnchor for size changes doesn't
            // follow them.
            .onScrollGeometryChange(for: ConversationGeometry.self, of: { ConversationGeometry($0) }) { old, new in
                if following.update(from: old, to: new) { scroll.scrollTo("bottom", anchor: .bottom) }
            }
            // Thinking and tool calls would pull back a user who scrolled up to read, so they only follow the end.
            .onChange(of: session.messages.last { $0.activity == nil }?.text) { scrollToEnd(scroll) }
            .onChange(of: session.approvals.filter { $0.kind != .tool }.map(\.id)) { scrollToEnd(scroll) }
            // Only when the card appears or goes. When one request takes the place of another, the conversation can be at its
            // end and stay the same, and scrolling to the end then makes SwiftUI scroll too little for the next rows.
            .onChange(of: session.approvals.contains { $0.kind == .tool }) { scrollToEnd(scroll) }
        }
    }

    private func scrollToEnd(_ scroll: ScrollViewProxy) {
        following.scrolledToEnd()
        scroll.scrollTo("bottom", anchor: .bottom)
    }

    @ViewBuilder
    private func content(of message: ChatSession.Message) -> some View {
        switch message.activity {
        case .thinking: ThinkingView(text: message.text, isExpanded: isExpanded(message))
        case .tool(let call): ToolCallView(call: call, isExpanded: isExpanded(message))
        case nil: messageContent(of: message)
        }
    }

    private func isExpanded(_ message: ChatSession.Message) -> Binding<Bool> {
        Binding(get: { message.isExpanded }, set: { isExpanded in
            following.userSetExpanded(isExpanded)
            session.setExpanded(isExpanded, message: message.id)
        })
    }

    private func messageContent(of message: ChatSession.Message) -> some View {
        let isUser = message.author == .user
        return VStack(alignment: isUser ? .trailing : .leading, spacing: 12) {
            if let text = message.content {
                ReplyMarkdownView(text: text) { block in
                    commandBlock(block, run: session.commands[block.id])
                }
            } else {
                Text(verbatim: message.text)
                    .multilineTextAlignment(isUser ? .trailing : .leading)
                    .textSelection(.enabled)
            }
            // Keeps Stop reachable when the final text of a response changed a command that runs.
            ForEach(session.detachedRuns(of: message)) { commandBlock($0.block, run: $0) }
        }
    }

    private func commandBlock(_ block: CommandBlock, run: CommandRun?) -> CommandBlockView {
        CommandBlockView(block: block, run: run, onRun: {
            if session.phase == .closed || session.phase == .disconnected { onResume() }
            session.run(block)
        }, onOpen: onOpenCommand)
    }

    private var permissionMode: Binding<String?> {
        Binding(
            get: { session.settings.permissionMode },
            set: { mode in
                if let mode { Task { await session.selectPermissionMode(mode) } }
            }
        )
    }

    private var messageAction: MessageInput.Action {
        if session.phase == .sending || session.phase == .running || session.phase == .interrupting {
            .interrupt(enabled: session.canInterrupt, perform: { Task { await session.interrupt() } })
        } else {
            .send(enabled: session.canSend, help: "Send", perform: send)
        }
    }

    private func send() {
        if session.phase == .closed || session.phase == .disconnected { onResume() }
        Task { await session.send(session.draft) }
    }

    private func approvalCard(_ snapshot: ApprovalSnapshot) -> some View {
        let request = snapshot.request
        return GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text(request.title).font(.headline)
                CodexRequestText(request: request)
                HStack {
                    Button("Decline") { commandRegistry?.answer(snapshot, allow: false, in: session) }
                    Button("Allow") { commandRegistry?.answer(snapshot, allow: true, in: session) }
                        .disabled(!request.canAllow)
                }
                .disabled(session.answering.contains(request.id))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MessageInput: View {
    enum Action {
        case send(enabled: Bool, help: String, perform: () -> Void)
        case interrupt(enabled: Bool, perform: () -> Void)
    }

    let provider: Provider
    @Binding var text: String
    let isEditable: Bool
    let action: Action
    @State private var anchor = NSView()

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message \(provider.rawValue)", text: $text, axis: .vertical)
                .onKeyPress(keys: [.return, Self.keypadEnter], action: insertNewline)
                .background(ViewAnchor(view: anchor))
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...6)
                .disabled(!isEditable)

            switch action {
            case let .send(enabled, help, perform):
                Button("Send", systemImage: "paperplane.fill", action: perform)
                    .labelStyle(.iconOnly)
                    .help(help)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!enabled)
            case let .interrupt(enabled, perform):
                Button("Interrupt", systemImage: "stop.fill", action: perform)
                    .labelStyle(.iconOnly)
                    .help("Interrupt")
                    .disabled(!enabled)
            }
        }
    }

    private static let keypadEnter = KeyEquivalent("\u{3}")

    private func insertNewline(_ press: KeyPress) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]),
              let editor = anchor.window?.firstResponder as? NSTextView else { return .ignored }
        if editor.hasMarkedText() {
            // The input method hasn't seen the key yet and may use it to confirm a conversion. If it doesn't, as with an
            // inline prediction, Return must not end editing, because that selects all of the text.
            editor.isFieldEditor = false
            DispatchQueue.main.async { editor.isFieldEditor = true }
            return .ignored
        }
        editor.insertNewlineIgnoringFieldEditor(nil)
        return .handled
    }
}

/// Puts view in the window that shows it, so that its window can be found.
private struct ViewAnchor: NSViewRepresentable {
    let view: NSView

    func makeNSView(context: Context) -> NSView { view }
    func updateNSView(_ view: NSView, context: Context) {}
}

struct SessionStatusLine: View {
    let provider: Provider
    let providerSelection: Binding<Provider>?
    @Binding var settings: ModelSettings
    let saved: ModelSettings
    /// nil hides the Mode menu.
    let permissionMode: Binding<String?>?

    var body: some View {
        HStack(spacing: 12) {
            if let providerSelection {
                Picker("Provider", selection: providerSelection) {
                    ForEach(Provider.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            } else {
                Text(provider.rawValue).foregroundStyle(.secondary)
            }

            settingMenu("Model", selection: settings.model,
                        options: provider.modelOptions(current: settings, saved: saved)) { model in
                settings = provider.selectingModel(model, in: settings)
            }
            settingMenu("Effort", selection: settings.effort,
                        options: provider.effortOptions(current: settings, saved: saved, isSessionSetup: providerSelection != nil)) { effort in
                settings = ModelSettings(model: settings.model, effort: effort)
            }
            if let permissionMode { PermissionModeMenu(selection: permissionMode) }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    private func settingMenu(_ title: LocalizedStringKey, selection: String?,
                             options: [String], select: @escaping (String) -> Void) -> some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Toggle(isOn: Binding(get: { option == selection }, set: { _ in select(option) })) {
                    Text(verbatim: option)
                }
            }
        } label: {
            // One Text, because a menu in an app built with the macOS 26 SDK shows only the first of two.
            Group {
                if let selection {
                    Text("\(Text(title)) \(selection)")
                } else {
                    Text(title)
                }
            }
            .lineLimit(1)
        }
    }
}
