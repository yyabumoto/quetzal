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

/// Loads the plugins in a folder, registers their commands and keys, and calls their functions for events.
@MainActor @Observable
final class PluginHost {
    static let reloadCommand = CommandID(rawValue: "quetzal.plugins.reload")

    /// One loaded copy of a plugin. A reload replaces it, and what the former copy still reports is ignored.
    @Observable
    fileprivate final class Plugin {
        let name: String
        var runtime: PluginRuntime?
        /// nil until init.lua has finished, and when the plugin failed to load.
        var definitions: PluginDefinitions?
        /// Why the plugin failed to load.
        var failure: PluginFailure?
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
    /// Load errors and errors in commands and functions for events since the last reload.
    private(set) var errors: [PluginError] = []
    /// Why the plugins folder can't be read. nil when it can, or doesn't exist.
    private(set) var folderError: String?
    private let scene = CommandScene(.application)

    init(folder: URL, registry: CommandRegistry, alerts: PluginAlerts) {
        self.folder = folder
        self.registry = registry
        self.alerts = alerts
    }

    var conflicts: [PluginKeyConflict] { plugins.flatMap(\.conflicts) }

    /// In the order of the plugins' names.
    var statuses: [PluginStatus] { plugins.map { PluginStatus(name: $0.name, state: state(of: $0)) } }

    private func state(of plugin: Plugin) -> PluginStatus.State {
        if let failure = plugin.failure { return .failed(failure) }
        guard let definitions = plugin.definitions else { return .loading }
        let lost = Set(plugin.conflicts.map(\.index))
        let keys = definitions.keys.indices.filter { !lost.contains($0) }.map { definitions.keys[$0] }
        var commands: [(id: CommandID, title: String)] = definitions.commands.map {
            (CommandID(rawValue: "\(plugin.name).\($0.name)"), $0.title)
        }
        for id in keys.map({ Self.commandID($0.command, in: plugin) }) where !commands.contains(where: { $0.id == id }) {
            commands.append((id, registry.title(of: id) ?? id.rawValue))
        }
        return .loaded(commands.map { command in
            PluginStatus.Command(id: command.id, title: command.title, keys: keys
                .filter { Self.commandID($0.command, in: plugin) == command.id }
                .map { PluginStatus.Key(stroke: $0.stroke, places: $0.places) })
        }, conflicts: plugin.conflicts)
    }

    var builtInCommands: [RegisteredCommand] {
        [RegisteredCommand(CommandDefinition<NoArguments>(
            id: Self.reloadCommand, title: "Reload Plugins", scene: .application
        ) { [weak self] _, _ in
            guard let self else { return .unavailable(.staleTarget) }
            reload()
            return .performed()
        })]
    }

    /// Runs the reload command, for the menu bar and Settings.
    func invokeReload() {
        _ = registry.invoke(CommandInvocation(id: Self.reloadCommand, arguments: NoArguments()), in: scene)
    }

    /// Calls the functions that plugins registered for the events of sessions.
    func receiveEvents(from sessions: SessionStore) {
        sessions.onEvent = { [weak self] in self?.notify($0, of: $1, conversation: $2) }
    }

    /// Doesn't wait for the functions. A plugin that is loading, or failed to, has none.
    private func notify(_ event: SessionEvent, of record: SessionRecord, conversation: CommandConversation) {
        let event = PluginEvent(event, of: record)
        for plugin in plugins {
            guard let definitions = plugin.definitions, let runtime = plugin.runtime else { continue }
            for handler in definitions.handlers where handler.event == event.name {
                runtime.call(PluginCall(function: handler.function, scene: scene, conversation: conversation, event: event))
            }
        }
    }

    /// Creates the plugins folder if it doesn't exist, and returns it.
    func createFolder() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Removes the plugins' registrations and reads their files again. Doesn't wait for running calls.
    func reload() {
        for plugin in plugins {
            registry.unregister(owner: plugin.owner)
            plugin.runtime?.stop()
        }
        errors = []
        folderError = nil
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
            folderError = error.localizedDescription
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
        } failed: { [weak self, weak plugin] failure, event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, let plugin {
                        let alert: PluginAlert = event.map { .eventFailed($0, of: plugin.name, failure) }
                            ?? .commandFailed(of: plugin.name, failure)
                        self.report(failure, of: plugin, alert: alert)
                    }
                }
            }
        } invoke: { [weak self, weak plugin] operation in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let self, let plugin { self.perform(operation, for: plugin) }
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
            ) { _, context in
                runtime.call(PluginCall(function: command.function, scene: context.scene, conversation: context.conversation))
                return .scheduled(nil)
            })
        }
        let bindings = definitions.keys.map { key in
            KeyBinding(key.stroke, scope: KeyScope(scenes: [.mainWindow, .settingsWindow], surfaces: key.places),
                       command: Self.commandID(key.command, in: plugin), converting: key.arguments)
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

    /// Runs a built-in command for a call of plugin, and ends the call's wait when the command has finished.
    private func perform(_ operation: PluginOperation, for plugin: Plugin) {
        // A reload has already ended the wait of a former copy.
        guard let runtime = plugin.runtime, plugins.contains(where: { $0 === plugin }) else { return }
        guard Self.isBuiltIn(operation.command) else {
            return runtime.finish(.failure(PluginInvocationError(
                code: .unknownCommand,
                message: "“\(operation.command)” isn't a built-in command. ctx:invoke runs only commands that start with "
                    + "“\(CommandOwner.builtIn.namespace).”. Call the plugin's own functions directly."
            )))
        }
        let scene = operation.call.scene
        // Registering the plugin again ends its former invokers, so each operation gets a new one.
        guard let invoker = registry.invoker(for: plugin.owner, in: scene) else {
            let reason: CommandUnavailableReason = scene.isLive ? .staleRegistration : .staleScene
            return runtime.finish(.failure(Self.error(reason)))
        }
        switch invoker.invoke(CommandID(rawValue: operation.command), converting: operation.arguments,
                              conversation: .captured(operation.call.conversation)) {
        case .performed(let result): runtime.finish(.success(result))
        case .scheduled(let task?): Task { runtime.finish(await task.result.mapError(Self.error)) }
        case .scheduled(nil): runtime.finish(.success(.null))
        case .cancelled: runtime.finish(.failure(Self.error(CancellationError())))
        case .unavailable(let reason): runtime.finish(.failure(Self.error(reason)))
        case .invalidArguments(let reason):
            runtime.finish(.failure(PluginInvocationError(code: .invalidArguments, message: reason)))
        case .unknownCommand:
            runtime.finish(.failure(PluginInvocationError(code: .unknownCommand,
                                                          message: "There is no command “\(operation.command)”.")))
        }
    }

    private static func error(_ error: any Error) -> PluginInvocationError {
        switch error {
        case let reason as CommandUnavailableReason:
            let code: PluginInvocationError.Code = switch reason {
            case .disabled, .noConversation, .wrongScene: .unavailable
            case .staleScene, .staleConversation, .staleTarget: .targetGone
            case .staleRegistration: .reloaded
            }
            return PluginInvocationError(code: code, message: reason.message)
        case is CancellationError: return PluginInvocationError(code: .cancelled, message: "The command was canceled.")
        default: return PluginInvocationError(code: .failed, message: error.localizedDescription)
        }
    }

    private static func isBuiltIn(_ name: String) -> Bool { name.hasPrefix(CommandOwner.builtIn.namespace + ".") }

    /// A name that starts with `quetzal.` is a built-in command. Any other is the plugin's own.
    private static func commandID(_ name: String, in plugin: Plugin) -> CommandID {
        CommandID(rawValue: isBuiltIn(name) ? name : "\(plugin.name).\(name)")
    }

    private func failLoading(_ plugin: Plugin, _ failure: PluginFailure) {
        plugin.failure = failure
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
