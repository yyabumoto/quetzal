import SwiftUI

struct WorktreeSettingsSection: View {
    @Environment(RepositoryList.self) private var repositories
    @AppStorage(NewWorktreeLocation.key) private var savedFolder = ""
    /// The chosen folder whose alert is open.
    @State private var pending: NewWorktreeFolderChoice?

    init(pending: NewWorktreeFolderChoice? = nil) {
        _pending = State(initialValue: pending)
    }

    var body: some View {
        let location = NewWorktreeLocation(saved: savedFolder)
        Section {
            VStack(alignment: .leading) {
                Text("Folder for New Worktrees")
                Text(verbatim: location.folder.abbreviatedPath)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack {
                    Spacer()
                    Button("Use Default") { savedFolder = "" }
                        .disabled(!location.isChosen)
                        .help(location.isChosen ? "" : "New worktrees already go to the default location.")
                    Button("Choose…", action: choose)
                }
            }
            .alert(Text(pending?.warning.title ?? ""), isPresented: isAsking, presenting: pending) { choice in
                Button("Use Folder") { savedFolder = choice.folder.path }
                    .keyboardShortcut(.defaultAction)
                Button("Cancel", role: .cancel) {}
            } message: { choice in
                Text(choice.warning.message)
            }
            .task { repositories.loadSaved() }
        } header: {
            Text("Worktrees")
        } footer: {
            Text(location.isChosen
                 ? "Worktrees of all repositories are created directly in this folder. Existing worktrees stay where they are."
                 : "Each repository gets its own folder, such as github.com/yyabumoto/quetzal. Existing worktrees stay where they are.")
        }
    }

    private var isAsking: Binding<Bool> {
        Binding { pending != nil } set: { if !$0 { pending = nil } }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        if let warning = repositories.newWorktreeFolderWarning(for: folder) {
            pending = NewWorktreeFolderChoice(folder: folder, warning: warning)
        } else {
            savedFolder = folder.path
        }
    }
}
