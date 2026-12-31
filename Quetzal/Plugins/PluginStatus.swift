/// What the Plugins tab shows for one plugin.
struct PluginStatus: Identifiable, Equatable {
    struct Key: Equatable {
        let stroke: KeyStroke
        /// nil when the key works in the whole app.
        let places: Set<KeySurface>?

        /// Such as `cmd-shift-r` or `j (sidebar, transcript)`.
        var text: String {
            guard let places else { return stroke.name }
            let names = KeySurface.allCases.filter(places.contains).map(\.rawValue)
            return "\(stroke.name) (\(names.joined(separator: ", ")))"
        }
    }

    struct Command: Identifiable, Equatable {
        let id: CommandID
        let title: String
        /// Without the keys that another plugin has.
        let keys: [Key]
    }

    enum State: Equatable {
        case loading
        case failed(PluginFailure)
        /// The plugin's own commands, then the built-in ones that its keys run.
        case loaded([Command], conflicts: [PluginKeyConflict])
    }

    let name: String
    let state: State
    var id: String { name }
}

/// What the Plugins tab shows.
struct PluginList: Equatable {
    var plugins: [PluginStatus] = []
    /// Why the plugins folder can't be read.
    var folderError: String?
}
