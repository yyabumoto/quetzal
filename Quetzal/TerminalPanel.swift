import AppKit
import SwiftUI

/// The selected worktree's terminal, or a command opened from the chat, below the chat.
struct TerminalPanel: View {
    @Environment(TerminalStore.self) private var terminals
    let worktree: GitWorktree
    let window: UUID
    /// Close Terminal. The window decides whether to confirm.
    let onClose: () -> Void

    var body: some View {
        if let terminal = terminals.panelTerminal(for: worktree) {
            VStack(spacing: 0) {
                if let command = terminals.command(for: worktree) { commandHeader(command) } else { header(terminal) }
                Divider()
                content(terminal).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func commandHeader(_ command: OpenCommand) -> some View {
        HStack {
            Text("Terminal").font(.headline)
            Group {
                Text(verbatim: command.run.block.title)
                if let status = command.run.statusText { Text(status).layoutPriority(1) }
            }
            .foregroundStyle(.secondary)
            .lineLimit(1)
            Spacer()
            Button("Show Shell") { terminals.showShell(worktree, from: command.repository, window: window) }
        }
        .padding()
    }

    private func header(_ terminal: WorktreeTerminal) -> some View {
        HStack {
            Text("Terminal").font(.headline)
            if case .exited(let exit) = terminal.state {
                Text(exit.message).foregroundStyle(.secondary)
            }
            Spacer()
            Group {
                if terminal.state != .running {
                    Button("Restart Shell", systemImage: "arrow.clockwise") { terminals.restart(worktree) }
                        .help("Restart Shell")
                }
                Button("Close Terminal", systemImage: "xmark", action: onClose)
                    .help("Close Terminal")
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)
        }
        .padding()
    }

    @ViewBuilder
    private func content(_ terminal: WorktreeTerminal) -> some View {
        if case .failed(let error) = terminal.state {
            Text(verbatim: error.message).foregroundStyle(.red).textSelection(.enabled).padding()
        } else if terminal.host == window {
            TerminalHost(terminal: terminal, window: window, focusRequest: terminal.pendingFocus,
                         onFocus: { terminals.focusTaken(terminal, request: $0) })
                // A different terminal, after Restart Shell or selecting another worktree, gets its own container.
                .id(ObjectIdentifier(terminal))
                // Aligns the text with the header.
                .padding(.leading)
                .background(Color(nsColor: .textBackgroundColor))
        } else if terminal.host != nil {
            ContentUnavailableView {
                Label("Terminal in Another Window", systemImage: "macwindow.on.rectangle")
            } description: {
                Text("This worktree's terminal is shown in another window.")
            } actions: {
                Button("Show Here") { terminals.showHere(worktree, window: window) }
            }
        } else {
            // No window shows it only until this window reports the panel to the store.
            Color.clear
        }
    }
}

/// Places a terminal's view in the window that hosts it.
struct TerminalHost: NSViewRepresentable {
    let terminal: WorktreeTerminal
    let window: UUID
    let focusRequest: UUID?
    /// Called with the request once the terminal's view became the first responder for it.
    let onFocus: (UUID) -> Void

    func makeNSView(context: Context) -> TerminalContainer {
        TerminalContainer(content: terminal.view)
    }

    func updateNSView(_ container: TerminalContainer, context: Context) {
        // After Show Here in another window, this container must not take the view back.
        guard terminal.host == window else { return }
        container.embed()
        container.takeFocus = { [weak container] in
            guard let focusRequest, terminal.pendingFocus == focusRequest, terminal.host == window,
                  let container, container.holdsContent, let hostWindow = container.window,
                  hostWindow.makeFirstResponder(terminal.view) else { return }
            onFocus(focusRequest)
        }
        container.scheduleFocus()
    }

    static func dismantleNSView(_ container: TerminalContainer, coordinator: ()) {
        container.release()
    }
}

final class TerminalContainer: NSView {
    private let content: NSView
    var takeFocus: (() -> Void)?

    init(content: NSView) {
        self.content = content
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var holdsContent: Bool { content.superview === self }

    func embed() {
        guard !holdsContent else { return }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    /// Removes the view unless another container already took it.
    func release() {
        takeFocus = nil
        if holdsContent { content.removeFromSuperview() }
    }

    /// Runs on the next turn of the main loop, because taking focus changes state that SwiftUI observes.
    func scheduleFocus() {
        DispatchQueue.main.async { [weak self] in self?.takeFocus?() }
    }

    /// makeFirstResponder has no effect before the view is in a window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { scheduleFocus() }
    }
}

/// What the Show Terminal menu item does in the focused window.
struct TerminalToggle {
    let isShown: Bool
    let isAvailable: Bool
    let toggle: () -> Void

    var title: String { isShown ? "Hide Terminal" : "Show Terminal" }
}

extension FocusedValues {
    @Entry var terminalToggle: TerminalToggle?
}

struct TerminalCommands: Commands {
    @FocusedValue(\.terminalToggle) private var terminal

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Button(terminal?.title ?? "Show Terminal") { terminal?.toggle() }
                .keyboardShortcut("`", modifiers: .control)
                .disabled(terminal?.isAvailable != true)
        }
    }
}
