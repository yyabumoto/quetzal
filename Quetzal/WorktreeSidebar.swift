import AppKit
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
    let selectedItem: WorktreeListItem?
    let onSelect: (WorkTarget) -> Void
    let onSelectSession: (SessionID, WorkTarget) -> Void
    let onOpen: (URL) -> Void
    let onRemove: (RepositoryID) -> Void

    var body: some View {
        if repositories.entries.isEmpty {
            ContentUnavailableView {
                Label("No Repository", systemImage: "folder")
            } description: {
                Text("Open a Git repository to list its worktrees.")
            } actions: {
                openButton
            }
        } else {
            List(selection: selection) {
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
                if case .session(_, _, let id) = item { onSelectSession(id, target) } else { onSelect(target) }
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
        Button("Open Repository…", action: chooseRepository)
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
        Label("New Worktree", systemImage: "plus")
            .tag(WorktreeListItem.newWorktree(id))
        ForEach(repository.entries) { worktree in
            VStack(alignment: .leading) {
                Text(verbatim: worktree.directory.lastPathComponent)
                Text(verbatim: worktree.directory.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if worktree.isPrunable {
                    Text("Unavailable").font(.caption)
                }
            }
            .foregroundStyle(worktree.isPrunable ? .secondary : .primary)
            .help(worktree.directory.path)
            .tag(WorktreeListItem.worktree(id, worktree.id))
            .selectionDisabled(worktree.isPrunable)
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
        case .bare, .confirmed:
            EmptyView()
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

    private func chooseRepository() {
        let panel = NSOpenPanel()
        panel.prompt = "Open Repository"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        onOpen(folder)
    }
}
