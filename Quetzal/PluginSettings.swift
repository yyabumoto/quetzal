import SwiftUI

/// The Plugins tab of Settings.
struct PluginSettings: View {
    let list: PluginList
    let reload: () -> Void
    /// Creates the plugins folder if needed and opens it in Finder.
    let openFolder: () throws -> Void
    /// Why the last Open Plugins Folder failed.
    @State private var openError: String?

    var body: some View {
        VStack(spacing: 0) {
            if list.plugins.isEmpty {
                ContentUnavailableView {
                    Label("No Plugins", systemImage: "puzzlepiece.extension")
                } description: {
                    Text(verbatim: "Put each plugin in its own folder, such as ~/.quetzal/plugins/review/init.lua, "
                         + "then choose Reload.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(list.plugins) { PluginRow(plugin: $0) }
            }
            Divider()
            VStack(alignment: .leading) {
                if let error = list.folderError {
                    ErrorText("Couldn't read the plugins folder: \(error)")
                }
                if let openError {
                    ErrorText("Couldn't open the plugins folder: \(openError)")
                }
                HStack {
                    Spacer()
                    Button("Open Plugins Folder", action: open)
                    Button("Reload", action: reload)
                }
            }
            .padding()
        }
        .frame(width: 440, height: 480)
    }

    private func open() {
        openError = nil
        do {
            try openFolder()
        } catch {
            openError = error.localizedDescription
        }
    }
}

private struct PluginRow: View {
    let plugin: PluginStatus

    var body: some View {
        VStack(alignment: .leading) {
            Text(verbatim: plugin.name).font(.headline)
            switch plugin.state {
            case .loading:
                ProgressView("Loading plugin…").controlSize(.small)
            case .failed(let failure):
                ErrorText("Couldn't load this plugin.\n\(failure.text)")
            case .loaded(let commands, let conflicts):
                ForEach(commands) { command in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading) {
                            Text(verbatim: command.title)
                            Text(verbatim: command.id.rawValue).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: command.keys.map(\.text).joined(separator: ", "))
                            .multilineTextAlignment(.trailing)
                    }
                }
                ForEach(conflicts, id: \.index) { ErrorText($0.text) }
            }
        }
    }
}

private struct ErrorText: View {
    private let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Text(verbatim: message).foregroundStyle(.red).textSelection(.enabled)
    }
}

struct ReloadPluginsButton: View {
    /// nil when no plugins are loaded.
    let plugins: PluginHost?

    var body: some View {
        Button("Reload Plugins") { plugins?.invokeReload() }.disabled(plugins == nil)
    }
}
