import SwiftUI

struct UpdateSettingsSection: View {
    @Environment(AppUpdates.self) private var updates

    var body: some View {
        @Bindable var updates = updates
        Section("Updates") {
            Toggle("Automatically check for updates", isOn: $updates.checksAutomatically)
                .disabled(!updates.isAvailable)
                .help(updates.unavailableHelp)
        }
    }
}
