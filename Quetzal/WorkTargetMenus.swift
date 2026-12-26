import AppKit
import SwiftUI

/// The folder and worktree menus above the setup screen's composer.
struct WorkTargetMenus: View {
    let repositories: RepositoryList
    let target: WorkTarget?
    let onSelect: (WorkTarget) -> Void
    let onOpen: (URL) -> Void

    var body: some View {
        HStack {
            Menu {
                ForEach(repositories.entries, content: folderItem)
                if !repositories.entries.isEmpty { Divider() }
                Button("Open Folder…") {
                    if let folder = FolderPanel.choose() { onOpen(folder) }
                }
            } label: {
                label(folderTitle, systemImage: "folder")
            }
            .help("Folder")
            if let target, target.repository.isRepository {
                Menu {
                    item("New Worktree", detail: nil, item: .newWorktree(target.repositoryID))
                    Divider()
                    ForEach(target.repository.entries) { worktree in
                        item(worktree.directory.lastPathComponent,
                             detail: worktree.isPrunable ? "Unavailable" : worktree.directory.path,
                             item: .worktree(target.repositoryID, worktree.id))
                    }
                } label: {
                    label(worktreeTitle(target), systemImage: "arrow.triangle.branch")
                }
                .help("Worktree")
            }
            Spacer(minLength: 0)
        }
    }

    private var folderTitle: String {
        guard let target else { return "Choose a Folder" }
        return repositories.entry(target.repositoryID)?.title ?? target.repository.openedFolder.lastPathComponent
    }

    private func worktreeTitle(_ target: WorkTarget) -> String {
        switch target {
        case .existing(let selection, _): selection.worktree.directory.lastPathComponent
        case .newWorktree: "New Worktree"
        }
    }

    private func label(_ title: String, systemImage: String) -> some View {
        Label {
            Text(verbatim: title)
        } icon: {
            Image(systemName: systemImage)
        }
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
    }

    private func folderItem(_ entry: RepositoryEntry) -> some View {
        let opening = repositories.openingTarget(of: entry.id)
        return Toggle(isOn: Binding(
            get: { entry.id == target?.repositoryID },
            set: { _ in
                // Choosing the current folder again keeps the chosen worktree.
                if entry.id != target?.repositoryID, let opening { onSelect(opening) }
            }
        )) {
            Text(verbatim: entry.title)
            switch entry.contents {
            case .loading: Text("Loading worktrees…")
            case .failed: Text("Unavailable")
            case .loaded: EmptyView()
            }
        }
        .disabled(opening == nil)
    }

    private func item(_ title: String, detail: String?, item: WorktreeListItem) -> some View {
        let next = target?.repository.target(for: item, in: item.repository)
        return Toggle(isOn: Binding(
            get: { item == target?.item },
            set: { _ in
                if let next { onSelect(next) }
            }
        )) {
            Text(verbatim: title)
            if let detail { Text(verbatim: detail) }
        }
        .disabled(next == nil)
    }
}

/// The panel of Open Folder….
enum FolderPanel {
    /// nil when canceled.
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.prompt = "Open Folder"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
