import SwiftUI

/// The widest the conversation and the composer can grow.
nonisolated enum ChatTextWidth: String, CaseIterable, Identifiable {
    case narrow, normal, wide, full

    /// The UserDefaults key of the chosen width. A missing or unknown value means normal.
    static let key = "ChatTextWidth"

    var id: Self { self }

    var title: String {
        switch self {
        case .narrow: "Narrow"
        case .normal: "Normal"
        case .wide: "Wide"
        case .full: "Full"
        }
    }

    /// Without the padding around it.
    var maxWidth: CGFloat {
        switch self {
        case .narrow: 640
        case .normal: 800
        case .wide: 1040
        case .full: .infinity
        }
    }
}

struct AppearanceSettingsSection: View {
    @AppStorage(ChatTextWidth.key) private var textWidth = ChatTextWidth.normal

    var body: some View {
        Section("Appearance") {
            Picker("Text width", selection: $textWidth) {
                ForEach(ChatTextWidth.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        }
    }
}
