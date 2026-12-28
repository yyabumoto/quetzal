import AppKit
import SwiftUI

struct SettingsView: View {
    /// The chosen folder whose alert is open when the view appears.
    var pendingFolder: NewWorktreeFolderChoice? = nil
    @Environment(\.commandKeyboard) private var commandKeyboard

    var body: some View {
        Form {
            ForEach(Provider.allCases) { provider in
                ProviderSettings(provider: provider)
            }
            NamingSettingsSection()
            WorktreeSettingsSection(pending: pendingFolder)
            AppearanceSettingsSection()
            UpdateSettingsSection()
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(alignment: .topLeading) {
            if let commandKeyboard {
                CommandWindowAnchor(keyboard: commandKeyboard, kind: .settingsWindow, focus: commandFocus)
                    .frame(width: 0, height: 0)
            }
        }
    }

    private func commandFocus(_ responder: NSResponder?) -> KeyFocus? {
        let text = responder is NSTextInputClient
        return KeyFocus(context: KeyContext(scene: .settingsWindow, surface: text ? .settingsField : .other,
                                            target: text ? .preferenceField : .none))
    }
}

private struct ProviderSettings: View {
    let provider: Provider
    @AppStorage private var model: String
    @AppStorage private var effort: String

    init(provider: Provider) {
        self.provider = provider
        _model = AppStorage(wrappedValue: "", provider.key("model"))
        _effort = AppStorage(wrappedValue: "", provider.key("effort"))
    }

    var body: some View {
        Section(provider.rawValue) {
            TextField("Model", text: $model)
            TextField("Effort", text: $effort)
        }
    }
}
