import SwiftUI

/// Chooses the Claude Code permission mode. Choosing the current mode again also sets selection, because a change to
/// another mode can still be waiting for the CLI.
struct PermissionModeMenu: View {
    @Binding var selection: String?

    var body: some View {
        Menu {
            ForEach(ClaudePermissionMode.choices, id: \.self) { mode in
                Button {
                    selection = mode
                } label: {
                    if mode == selection {
                        Label {
                            Text(verbatim: ClaudePermissionMode.name(mode))
                        } icon: {
                            Image(systemName: "checkmark")
                        }
                    } else {
                        Text(verbatim: ClaudePermissionMode.name(mode))
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text("Mode")
                if let selection { Text(verbatim: ClaudePermissionMode.name(selection)) }
            }
            .lineLimit(1)
        }
    }
}
