import AppKit
import SwiftUI

enum SettingsTab: Hashable { case general, plugins }

/// The content of the Settings window.
struct SettingsTabs: View {
    private struct FolderNotOpened: LocalizedError {
        var errorDescription: String? { "Finder didn't open it." }
    }

    /// nil when no plugins are loaded.
    private let plugins: PluginHost?
    private let pendingFolder: NewWorktreeFolderChoice?
    private let fixtureList: PluginList?
    @State private var tab: SettingsTab
    @Environment(\.commandKeyboard) private var commandKeyboard

    /// tab is the one shown first. fixtureList is shown instead of what plugins loaded, for UI fixtures.
    init(plugins: PluginHost?, tab: SettingsTab = .general, pendingFolder: NewWorktreeFolderChoice? = nil,
         fixtureList: PluginList? = nil) {
        self.plugins = plugins
        self.pendingFolder = pendingFolder
        self.fixtureList = fixtureList
        _tab = State(initialValue: tab)
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("General", systemImage: "gearshape", value: .general) {
                SettingsView(pendingFolder: pendingFolder)
            }
            Tab("Plugins", systemImage: "puzzlepiece.extension", value: .plugins) {
                PluginSettings(list: list, reload: { plugins?.invokeReload() }, openFolder: openFolder)
            }
        }
        // Outside the tabs, so that it stays in the window when the tab changes.
        .background(alignment: .topLeading) {
            if let commandKeyboard {
                CommandWindowAnchor(keyboard: commandKeyboard, kind: .settingsWindow, focus: commandFocus)
                    .frame(width: 0, height: 0)
            }
        }
    }

    private var list: PluginList {
        fixtureList ?? plugins.map { PluginList(plugins: $0.statuses, folderError: $0.folderError) } ?? PluginList()
    }

    private func openFolder() throws {
        guard let plugins else { return }
        guard NSWorkspace.shared.open(try plugins.createFolder()) else { throw FolderNotOpened() }
    }

    private func commandFocus(_ responder: NSResponder?) -> KeyFocus? {
        let text = responder is NSTextInputClient
        return KeyFocus(context: KeyContext(scene: .settingsWindow, surface: text ? .settingsField : .other,
                                            target: text ? .preferenceField : .none))
    }
}
