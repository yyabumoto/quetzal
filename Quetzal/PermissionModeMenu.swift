import SwiftUI

/// Chooses the Claude Code permission mode. Choosing the current mode again also sets selection, because a change to
/// another mode can still be waiting for the CLI.
struct PermissionModeMenu: View {
    @Binding var selection: String?

    var body: some View {
        Menu {
            ForEach(ClaudePermissionMode.choices, id: \.self) { mode in
                Toggle(isOn: Binding(get: { mode == selection }, set: { _ in selection = mode })) {
                    Text(verbatim: ClaudePermissionMode.name(mode))
                }
            }
        } label: {
            // One Text, because macOS 26 can leave the second of two out of the menu's accessibility label.
            Group {
                if let selection {
                    Text("Mode \(ClaudePermissionMode.name(selection))")
                } else {
                    Text("Mode")
                }
            }
            .lineLimit(1)
        }
    }
}
