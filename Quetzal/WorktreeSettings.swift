import SwiftUI

struct WorktreeSettingsSection: View {
    @AppStorage(NewWorktreeLocation.key) private var savedFolder = ""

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
        } header: {
            Text("Worktrees")
        } footer: {
            Text(location.isChosen
                 ? "Worktrees of all repositories are created directly in this folder. Existing worktrees stay where they are."
                 : "Each repository gets its own folder, such as github.com/yyabumoto/quetzal. Existing worktrees stay where they are.")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.prompt = "Choose"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        savedFolder = folder.path
    }
}
