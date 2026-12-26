import SwiftUI

nonisolated enum WorktreeListItem: Hashable, Sendable {
    case worktree(RepositoryID, URL)
    case newWorktree(RepositoryID)
    /// A session row. The URL is its worktree row's GitWorktree.id.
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
    let onSelect: (WorkTarget) -> Void
    let onSelectSession: (SessionID, WorkTarget) -> Void
    /// The + button of a worktree row.
    let onNewSession: (WorkTarget) -> Void
    let onCloseSession: (SessionID) -> Void
    let onOpen: (URL) -> Void
    let onRemove: (RepositoryID) -> Void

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
                Button(action: onStartNew) {
                    Label("New Session", systemImage: "square.and.pencil")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                ForEach(repositories.entries) { entry in
                    Section(isExpanded: isExpanded(entry)) {
                        contents(of: entry)
                    } header: {
                        header(entry)
                    }
                }
            }
            .listStyle(.sidebar)
            .safeAreaInset(edge: .bottom) {
                openButton
                    .padding()
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .dropDestination(for: String.self) { items, _ in move(items, before: nil) }
            }
        }
    }

    // List が選択を nil にする操作（⌘ クリックなど）は渡さず、作業先を残す。
    private var selection: Binding<WorktreeListItem?> {
        Binding(
            get: { selectedItem },
            set: { item in
                guard let item, let target = repositories.target(for: item) else { return }
                if case .session(_, _, let id) = item {
                    guard case .existing(let selection, _) = target,
                          sessions.records(in: selection.worktree, repositoryIdentity: selection.repository.identity)
                              .contains(where: { $0.id == id }) else { return }
                    onSelectSession(id, target)
                } else {
                    onSelect(target)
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
        Text(verbatim: entry.title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .draggable(entry.id.rawValue.uuidString)
            .dropDestination(for: String.self) { items, _ in move(items, before: entry.id) }
            .contextMenu {
                Button("Remove from Sidebar") { onRemove(entry.id) }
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
            worktreeRows(repository, in: entry.id)
        }
    }

    @ViewBuilder
    private func worktreeRows(_ repository: RepositoryWorktrees, in id: RepositoryID) -> some View {
        if repository.isRepository {
            Label("New Worktree", systemImage: "plus")
                .tag(WorktreeListItem.newWorktree(id))
        }
        ForEach(repository.entries) { worktree in
            let records = sessions.records(in: worktree, repositoryIdentity: repository.identity)
            if records.isEmpty {
                worktreeRow(worktree, in: repository, id: id)
            } else {
                DisclosureGroup(isExpanded: isExpanded(worktree)) {
                    ForEach(records, id: \.id) { record in
                        sessionRow(record, worktree: worktree, in: id, identity: repository.identity)
                    }
                } label: {
                    worktreeRow(worktree, in: repository, id: id)
                }
            }
        }
        if !repository.entries.contains(where: { !$0.isPrunable }) {
            Text("This repository has no available worktrees.").foregroundStyle(.secondary)
        }
        switch repository.mainLocation {
        case .gitCandidate:
            Text("The list uses the main path reported by Git. If the main checkout is elsewhere, open that folder directly.")
                .foregroundStyle(.secondary)
        case .unavailable:
            Text("Git could not locate the main worktree. To select it, open its folder directly.")
                .foregroundStyle(.secondary)
        case .bare, .confirmed, .notGit:
            EmptyView()
        }
    }

    private func worktreeRow(_ worktree: GitWorktree, in repository: RepositoryWorktrees, id: RepositoryID) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(verbatim: worktree.directory.lastPathComponent)
                Text(verbatim: repository.isRepository ? worktree.directory.path : worktree.directory.abbreviatedPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if worktree.isPrunable {
                    Text("Unavailable").font(.caption)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !worktree.isPrunable {
                Button("New Session", systemImage: "plus") {
                    guard let target = repository.target(for: .worktree(id, worktree.id), in: id) else { return }
                    sessions.setExpanded(worktree, true)
                    onNewSession(target)
                }
                .labelStyle(.iconOnly)
                .help("New Session")
                .buttonStyle(.borderless)
            }
        }
        .foregroundStyle(worktree.isPrunable ? .secondary : .primary)
        .help(worktree.directory.path)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            moveSession(items, before: nil, in: worktree, identity: repository.identity)
        }
        .tag(WorktreeListItem.worktree(id, worktree.id))
        .selectionDisabled(worktree.isPrunable)
    }

    private func sessionRow(_ record: SessionRecord, worktree: GitWorktree, in id: RepositoryID,
                            identity: OpenedFolderIdentity) -> some View {
        HStack {
            Text(verbatim: record.name ?? record.provider.rawValue)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            switch sessions.rowState(record.id) {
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
        .draggable(Self.sessionPayload + record.id.rawValue.uuidString)
        .dropDestination(for: String.self) { items, _ in
            moveSession(items, before: record.id, in: worktree, identity: identity)
        }
        .contextMenu {
            Button("Close Session") { onCloseSession(record.id) }
                .disabled(!sessions.canClose(record.id))
        }
        .tag(WorktreeListItem.session(id, worktree.id, record.id))
    }

    private func isExpanded(_ worktree: GitWorktree) -> Binding<Bool> {
        Binding(
            get: { sessions.isExpanded(worktree) },
            set: { sessions.setExpanded(worktree, $0) }
        )
    }

    private static let sessionPayload = "session:"

    /// Moves a dropped session of the same worktree. Sessions of other worktrees and other text are ignored.
    private func moveSession(_ items: [String], before target: SessionID?, in worktree: GitWorktree,
                             identity: OpenedFolderIdentity) {
        guard let item = items.first, item.hasPrefix(Self.sessionPayload),
              let uuid = UUID(uuidString: String(item.dropFirst(Self.sessionPayload.count))) else { return }
        let id = SessionID(uuid)
        let records = sessions.records(in: worktree, repositoryIdentity: identity)
        guard records.contains(where: { $0.id == id }) else { return }
        if let target, !records.contains(where: { $0.id == target }) { return }
        sessions.move(id, before: target)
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
