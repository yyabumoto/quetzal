import Foundation
import os

struct PluginError: Equatable {
    let plugin: String
    let failure: PluginFailure
}

/// A key that a plugin doesn't get, because another plugin has it.
struct PluginKeyConflict: Equatable {
    let plugin: String
    /// The key's position among the plugin's quetzal.key calls.
    let index: Int
    let stroke: KeyStroke
    let commandID: CommandID
    let position: PluginPosition?
    /// The plugin that has the key.
    let holder: String

    var text: String {
        let reason = "“\(stroke.name)” doesn't run “\(commandID.rawValue)”, because the plugin “\(holder)” already uses this key."
        return [position?.text, reason].compactMap(\.self).joined(separator: "\n")
    }
}

/// Loads the plugins in a folder and registers their commands and keys.
@MainActor
final class PluginHost {
    static let reloadCommand = CommandID(rawValue: "quetzal.plugins.reload")

    /// One loaded copy of a plugin. A reload replaces it, and what the former copy still reports is ignored.
    private final class Plugin {
        let name: String
        var runtime: PluginRuntime?
        /// nil until init.lua has finished, and when the plugin failed to load.
        var definitions: PluginDefinitions?
        var conflicts: [PluginKeyConflict] = []

        init(name: String) { self.name = name }

        var owner: CommandOwner { CommandOwner(namespace: name) }
    }

    private let folder: URL
    private let registry: CommandRegistry
    private let alerts: PluginAlerts
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Quetzal", category: "plugins")
    /// In the order of their names, which decides who keeps a key.
    private var plugins: [Plugin] = []
    /// Load errors and errors in commands since the last reload.
    private(set) var errors: [PluginError] = []

    init(folder: URL, registry: CommandRegistry, alerts: PluginAlerts) {
        self.folder = folder
        self.registry = registry
        self.alerts = alerts
    }

    var conflicts: [PluginKeyConflict] { plugins.flatMap(\.conflicts) }

    var builtInCommands: [RegisteredCommand] {
        [RegisteredCommand(CommandDefinition<NoArguments>(
            id: Self.reloadCommand, title: "Reload Plugins", scene: .application
        ) { [weak self] _, _ in
            guard let self else { return .unavailable(.staleTarget) }
            reload()
            return .performed
        })]
    }

    /// Removes the plugins' registrations and reads their files again. Doesn't wait for running calls.
    func reload() {
        for plugin in plugins {
            registry.unregister(owner: plugin.owner)
            plugin.runtime?.stop()
        }
        errors = []
        alerts.discardWaiting()
        plugins = pluginNames().map(Plugin.init)
        for plugin in plugins { load(plugin) }
    }

    /// A folder that doesn't exist has no plugins.
    private func pluginNames() -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .filter { try $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true }
                .map(\.lastPathComponent).sorted()
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            logger.error("Can't read the plugins folder: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func load(_ plugin: Plugin) {
        let folder = folder.appending(path: plugin.name, directoryHint: .notDirectory)
        guard Self.isSupported(plugin.name) else {
            let message = "“\(plugin.name)” can't be a plugin's name. A name starts with a lowercase letter, contains only "
                + "lowercase letters, digits, and hyphens, and isn't “quetzal”."
            let position = PluginPosition(file: folder.path(percentEncoded: false), line: nil)
            return failLoading(plugin, PluginFailure(position: position, message: message))
        }
        // The main queue keeps the order in which a plugin's thread reports.
        let runtime = PluginRuntime(folder: folder) { [weak self, weak plugin] result in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, let plugin { self.finishLoading(plugin, result) }
                }
            }
        } failed: { [weak self, weak plugin] failure in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, let plugin {
                        self.report(failure, of: plugin, alert: .commandFailed(of: plugin.name, failure))
                    }
                }
            }
        }
        plugin.runtime = runtime
        runtime.start()
    }

    static func isSupported(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil && name != CommandOwner.builtIn.namespace
    }

    private func finishLoading(_ plugin: Plugin, _ result: Result<PluginDefinitions, PluginFailure>) {
        guard let index = plugins.firstIndex(where: { $0 === plugin }) else { return }
        switch result {
        case .failure(let failure):
            failLoading(plugin, failure)
        case .success(let definitions):
            plugin.definitions = definitions
            // The registry gives a key to the plugin registered first, so the later-named ones go after this one.
            let later = plugins[(index + 1)...].filter { $0.definitions != nil }
            for other in later { registry.unregister(owner: other.owner) }
            register(plugin)
            for other in later { register(other) }
        }
    }

    private func register(_ plugin: Plugin) {
        guard let definitions = plugin.definitions, let runtime = plugin.runtime else { return }
        let commands = definitions.commands.map { command in
            RegisteredCommand(CommandDefinition<NoArguments>(
                id: CommandID(rawValue: "\(plugin.name).\(command.name)"), title: command.title, scene: .application
            ) { _, _ in
                runtime.call(command.function)
                return .scheduled
            })
        }
        let bindings = definitions.keys.map { key in
            KeyBinding(key.stroke, scope: KeyScope(scenes: [.mainWindow, .settingsWindow], surfaces: key.places),
                       command: Self.commandID(key.command, in: plugin)) { _ in NoArguments() }
        }
        do {
            let previous = plugin.conflicts
            plugin.conflicts = try registry.register(CommandContribution(commands: commands, bindings: bindings), owner: plugin.owner)
                .map { conflict in
                    PluginKeyConflict(plugin: plugin.name, index: conflict.index, stroke: conflict.binding.stroke,
                                      commandID: conflict.binding.commandID, position: definitions.keys[conflict.index].position,
                                      holder: conflict.owner.namespace)
                }
            for conflict in plugin.conflicts where !previous.contains(conflict) { report(conflict) }
        } catch {
            plugin.definitions = nil
            plugin.conflicts = []
            runtime.stop()
            let failure = error as? CommandRegistrationFailure
            let position: PluginPosition? = switch failure?.part {
            case .command(let index): definitions.commands[index].position
            case .binding(let index): definitions.keys[index].position
            case .owner, nil: nil
            }
            failLoading(plugin, PluginFailure(position: position, message: failure?.error.message ?? error.localizedDescription))
        }
    }

    /// A name that starts with `quetzal.` is a built-in command. Any other is the plugin's own.
    private static func commandID(_ name: String, in plugin: Plugin) -> CommandID {
        CommandID(rawValue: name.hasPrefix(CommandOwner.builtIn.namespace + ".") ? name : "\(plugin.name).\(name)")
    }

    private func failLoading(_ plugin: Plugin, _ failure: PluginFailure) {
        report(failure, of: plugin, alert: .loadingFailed(plugin.name, failure))
    }

    private func report(_ failure: PluginFailure, of plugin: Plugin, alert: PluginAlert) {
        guard plugins.contains(where: { $0 === plugin }) else { return }
        alerts.show(alert)
        errors.append(PluginError(plugin: plugin.name, failure: failure))
        logger.error("\(plugin.name, privacy: .public): \(Self.describe(failure.position), privacy: .public)\(failure.message, privacy: .public)")
    }

    private func report(_ conflict: PluginKeyConflict) {
        alerts.show(.keyLeftOut(conflict))
        logger.warning("\(conflict.plugin, privacy: .public): \(Self.describe(conflict.position), privacy: .public)“\(conflict.holder, privacy: .public)” already has the key “\(conflict.stroke.name, privacy: .public)”")
    }

    private static func describe(_ position: PluginPosition?) -> String {
        guard let position else { return "" }
        return position.line.map { "\(position.file):\($0): " } ?? "\(position.file): "
    }

    /// nil, so nothing runs the user's plugins, for UI fixtures and when hosting unit tests.
    nonisolated static func folder(arguments: [String], environment: [String: String]) -> URL? {
        guard !arguments.contains("--ui-fixture"), environment["XCTestConfigurationFilePath"] == nil else { return nil }
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: ".quetzal/plugins", directoryHint: .isDirectory)
    }
}
