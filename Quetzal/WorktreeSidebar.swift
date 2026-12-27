import SwiftUI

nonisolated enum WorktreeListItem: Hashable, Sendable {
    case worktree(RepositoryID, URL)
    case newWorktree(RepositoryID)
    /// A session. The URL is its worktree's GitWorktree.id.
    case session(RepositoryID, URL, SessionID)

    var repository: RepositoryID {
        switch self {
        case .worktree(let id, _), .newWorktree(let id), .session(let id, _, _): id
        }
    }
}

struct WorktreeSidebar: View {
    let repositories: RepositoryList
    let sessions: SessionStore
    let selectedItem: WorktreeListItem?
    /// The New Session row at the top.
    let onStartNew: () -> Void
    let onSelectSession: (SessionID, WorkTarget) -> Void
    /// The + button of a header.
    let onNewSession: (WorkTarget) -> Void
    let onCloseSession: (SessionID) -> Void
    let onOpen: (URL) -> Void
    let onRemove: (RepositoryID) -> Void
    @State private var width: CGFloat = 0

    var body: some View {
        if repositories.entries.isEmpty {
            ContentUnavailableView {
                Label("No Folder", systemImage: "folder")
            } description: {
                Text("Open a Git repository to list its worktrees, or any other folder to work in it.")
            } actions: {
                openButton
            }
        } else {
            List(selection: selection) {
                Label("New Session", systemImage: "square.and.pencil")
                    .tag(Row.newSession)
                ForEach(repositories.entries) { entry in
                    Section(isExpanded: isExpanded(entry)) {
                        contents(of: entry)
                    } header: {
                        header(entry)
                    }
                }
            }
            .listStyle(.sidebar)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .safeAreaInset(edge: .bottom) {
                openButton
                    .padding()
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .dropDestination(for: String.self) { items, _ in move(items, before: nil) }
            }
        }
    }

    private enum Row: Hashable {
        /// Selected while the setup screen is shown.
        case newSession
        case session(WorktreeListItem)
    }

    // List が選択を nil にする操作（⌘ クリックなど）は渡さず、作業先を残す。
    private var selection: Binding<Row?> {
        Binding(
            get: {
                if let selectedItem, case .session = selectedItem { return .session(selectedItem) }
                return .newSession
            },
            set: { row in
                switch row {
                case .newSession:
                    onStartNew()
                case .session(let item):
                    guard case .session(_, _, let id) = item, let target = repositories.target(for: item),
                          case .existing(let selection, _) = target,
                          sessions.records(in: selection.worktree, repositoryIdentity: selection.repository.identity)
                              .contains(where: { $0.id == id }) else { return }
                    onSelectSession(id, target)
                case nil:
                    return
                }
            }
        )
    }

    private func isExpanded(_ entry: RepositoryEntry) -> Binding<Bool> {
        Binding(
            get: { entry.isExpanded },
            set: { repositories.setExpanded(entry.id, $0) }
        )
    }

    private var openButton: some View {
        Button("Open Folder…", action: chooseFolder)
    }

    private func header(_ entry: RepositoryEntry) -> some View {
        let opening = repositories.openingTarget(of: entry.id)
        return SidebarHeader(title: entry.title, sidebarWidth: width) {
            Button("New Session", systemImage: "plus") { startSession(in: entry) }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(opening == nil)
            .help(newSessionHelp(entry))
        }
        // The List makes one accessibility element of a header, so the button is an action of it.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: entry.title))
        .accessibilityActions {
            if opening != nil { Button("New Session") { startSession(in: entry) } }
        }
        .contentShape(Rectangle())
        .draggable(entry.id.rawValue.uuidString)
        .dropDestination(for: String.self) { items, _ in drop(items, on: entry) }
        .contextMenu {
            Button("Remove from Sidebar") { onRemove(entry.id) }
        }
    }

    private func startSession(in entry: RepositoryEntry) {
        guard let opening = repositories.openingTarget(of: entry.id) else { return }
        repositories.setExpanded(entry.id, true)
        onNewSession(opening)
    }

    private func newSessionHelp(_ entry: RepositoryEntry) -> LocalizedStringKey {
        switch entry.contents {
        case .loading: "Wait until the worktrees are loaded to start a session."
        case .failed: "This folder can't be read, so a session can't start in it."
        case .loaded: "New Session"
        }
    }

    @ViewBuilder
    private func contents(of entry: RepositoryEntry) -> some View {
        switch entry.contents {
        case .loading:
            ProgressView("Loading worktrees…")
        case .failed(let message):
            Text(verbatim: message)
                .foregroundStyle(.red)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
        case .loaded(let repository):
            ForEach(sessions.listed(in: repository)) { sessionRow($0, in: repository, id: entry.id) }
        }
    }

    private func sessionRow(_ session: ListedSession, in repository: RepositoryWorktrees, id: RepositoryID) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(verbatim: session.record.name ?? session.record.provider.rawValue)
                    .truncationMode(.tail)
                if repository.isRepository {
                    Text(verbatim: session.worktree.directory.lastPathComponent)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            switch sessions.rowState(session.id) {
            case .running:
                ProgressView().controlSize(.small).accessibilityLabel("Running")
            case .waitingForApproval:
                Image(systemName: "hand.raised.fill").accessibilityLabel("Waiting for Approval")
            case .disconnected:
                Image(systemName: "bolt.slash").accessibilityLabel("Disconnected")
            case .none:
                EmptyView()
            }
        }
        .contentShape(Rectangle())
        .draggable(Self.sessionPayload + session.id.rawValue.uuidString)
        .dropDestination(for: String.self) { items, _ in moveSession(items, before: session.id, in: repository) }
        .contextMenu {
            Button("Close Session") { onCloseSession(session.id) }
                .disabled(!sessions.canClose(session.id))
        }
        .tag(Row.session(.session(id, session.worktree.id, session.id)))
    }

    private static let sessionPayload = "session:"

    /// Moves a dropped session of the same list. Sessions of other lists and other text are ignored.
    private func moveSession(_ items: [String], before target: SessionID?, in repository: RepositoryWorktrees) {
        guard let item = items.first, item.hasPrefix(Self.sessionPayload),
              let uuid = UUID(uuidString: String(item.dropFirst(Self.sessionPayload.count))) else { return }
        sessions.move(SessionID(uuid), before: target, in: repository)
    }

    /// Dropping one of the entry's sessions on its header moves the session to the bottom. Dropping another header
    /// moves that repository before the entry.
    private func drop(_ items: [String], on entry: RepositoryEntry) {
        if items.first?.hasPrefix(Self.sessionPayload) == true {
            if case .loaded(let repository) = entry.contents { moveSession(items, before: nil, in: repository) }
        } else {
            move(items, before: entry.id)
        }
    }

    /// Moves the dropped repository. Only IDs of listed repositories are accepted, so text dropped from
    /// other apps is ignored.
    private func move(_ items: [String], before target: RepositoryID?) {
        guard let item = items.first, let uuid = UUID(uuidString: item) else { return }
        let id = RepositoryID(uuid)
        guard repositories.entry(id) != nil else { return }
        repositories.move(id, before: target)
    }

    private func chooseFolder() {
        if let folder = FolderPanel.choose() { onOpen(folder) }
    }
}

/// A section header with a button near its trailing edge.
private struct SidebarHeader<Button: View>: View {
    let title: String
    let sidebarWidth: CGFloat
    @ViewBuilder let button: Button
    @State private var width: CGFloat = 0

    /// From the button to the sidebar's trailing edge. Fits the disclosure control that the List shows there on hover.
    private static var buttonInset: CGFloat { 30 }
    /// From the header to the sidebar's leading edge.
    private static var leadingInset: CGFloat { 14 }

    var body: some View {
        HStack {
            Text(verbatim: title)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            button
        }
        // The List makes the header narrower while it shows the disclosure control. The button must not move away from
        // the pointer then.
        .padding(.trailing, max(0, Self.leadingInset + width - (sidebarWidth - Self.buttonInset)))
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }
}
