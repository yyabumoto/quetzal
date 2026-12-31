import Foundation

nonisolated struct CommandID: Hashable, Sendable {
    let rawValue: String

    fileprivate var isValid: Bool {
        let parts = rawValue.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { part in
            guard let first = part.utf8.first, (97...122).contains(first) else { return false }
            return part.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == UInt8(ascii: "-")
            }
        }
    }
}

nonisolated struct CommandOwner: Hashable, Sendable {
    let namespace: String
    static let builtIn = Self(namespace: "quetzal")

    fileprivate var isValid: Bool {
        namespace.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
            guard let first = part.utf8.first, (97...122).contains(first) else { return false }
            return part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == UInt8(ascii: "-") }
        } && !namespace.isEmpty && !namespace.hasPrefix("quetzal.")
    }
}

enum CommandSceneKind: CaseIterable, Hashable, Sendable {
    case application, mainWindow, settingsWindow

    /// Whether a command defined for this kind runs in scene. An application command runs in every scene.
    func runs(in scene: Self) -> Bool { self == .application || self == scene }
}

/// The session that a command acts on. It is gone once the session is closed, also when it is resumed later.
struct CommandConversation {
    let session: ChatSession
    private let lifetime: UUID

    init(_ session: ChatSession) {
        self.session = session
        lifetime = session.lifetime
    }

    var isLive: Bool { session.lifetime == lifetime }
}

@MainActor
final class CommandScene {
    let id = UUID()
    let kind: CommandSceneKind
    private(set) var isLive = true
    private let shownConversation: () -> CommandConversation?

    init(_ kind: CommandSceneKind, conversation: @escaping () -> CommandConversation? = { nil }) {
        self.kind = kind
        shownConversation = conversation
    }

    /// The conversation that the scene shows now.
    var conversation: CommandConversation? { isLive ? shownConversation() : nil }

    func invalidate() { isLive = false }
}

/// Which conversation an invocation acts on.
enum ConversationSource {
    /// The one that the scene shows.
    case shown
    /// One captured before. nil when there was none, even if the scene shows one now.
    case captured(CommandConversation?)

    fileprivate var isStale: Bool {
        if case .captured(let conversation?) = self { !conversation.isLive } else { false }
    }
}

/// The task of a scheduled command throws it when what the command acts on is gone by then.
nonisolated enum CommandUnavailableReason: Error, Equatable {
    case staleRegistration, staleScene, staleConversation, wrongScene, noConversation, staleTarget
    case disabled(String)

    var message: String {
        switch self {
        case .staleRegistration: "The command was removed or registered again."
        case .staleScene: "The window was closed."
        case .staleConversation: "The session was closed."
        case .wrongScene: "The command doesn't run in this window."
        case .noConversation: "The command needs a session, and none was shown."
        case .staleTarget: "What the command acts on has changed or no longer exists."
        case .disabled(let reason): reason
        }
    }
}

enum CommandAvailability: Equatable {
    case available
    case unavailable(CommandUnavailableReason)
    case invalidArguments(String), unknownCommand
}

enum CommandStart: Equatable {
    /// The command has finished. null when it has no result.
    case performed(JSON = .null)
    /// The task produces the result. nil when nothing can wait for it, as for a plugin's command.
    case scheduled(Task<JSON, any Error>?)
    case cancelled
    case unavailable(CommandUnavailableReason)
    case invalidArguments(String), unknownCommand
}

/// The arguments of a command that takes none.
nonisolated struct NoArguments: Codable, Hashable, Sendable {}

struct CommandInvocation<Arguments: Sendable> {
    let id: CommandID
    let arguments: Arguments
}

struct CommandContext {
    let scene: CommandScene
    let conversation: CommandConversation?
    let invoker: CommandInvoker
}

struct CommandDefinition<Arguments: Sendable> {
    let id: CommandID
    let title: String
    let scene: CommandSceneKind
    /// Whether the command is unavailable without a conversation in its context.
    var needsConversation = false
    /// Says what is wrong with the arguments. nil when they are valid.
    var validate: @MainActor (Arguments) -> String? = { _ in nil }
    var isTargetLive: @MainActor (Arguments, CommandContext) -> Bool = { _, _ in true }
    var availability: @MainActor (Arguments, CommandContext) -> CommandAvailability = { _, _ in .available }
    let perform: @MainActor (Arguments, CommandContext) -> CommandStart
}

@MainActor
struct RegisteredCommand {
    let id: CommandID
    let title: String
    let scene: CommandSceneKind
    let argumentType: ObjectIdentifier
    /// Converts arguments to the command's type and validates them.
    let convert: (JSON) throws(CommandArgumentError) -> any Sendable
    fileprivate let prepare: (any Sendable, CommandContext) -> PreparedCommand

    /// Arguments is Codable so that a plugin can give them as a table. Declare it nonisolated, or its conformance belongs
    /// to the main actor.
    init<Arguments: Codable & Sendable>(_ definition: CommandDefinition<Arguments>) {
        id = definition.id
        title = definition.title
        scene = definition.scene
        argumentType = ObjectIdentifier(Arguments.self)
        convert = { json throws(CommandArgumentError) in
            let arguments = try CommandArguments.decode(Arguments.self, from: json)
            if let problem = definition.validate(arguments) { throw CommandArgumentError(reason: problem) }
            return arguments
        }
        prepare = { value, context in
            guard let arguments = value as? Arguments else {
                return PreparedCommand(availability: .invalidArguments(wrongArgumentType))
            }
            if let problem = definition.validate(arguments) {
                return PreparedCommand(availability: .invalidArguments(problem))
            }
            guard !definition.needsConversation || context.conversation != nil else {
                return PreparedCommand(availability: .unavailable(.noConversation))
            }
            guard definition.isTargetLive(arguments, context) else {
                return PreparedCommand(availability: .unavailable(.staleTarget))
            }
            return PreparedCommand(availability: definition.availability(arguments, context)) {
                definition.perform(arguments, context)
            }
        }
    }
}

private let wrongArgumentType = "The arguments don't have the type that the command takes."

@MainActor
private struct PreparedCommand {
    let availability: CommandAvailability
    var perform: (() -> CommandStart)?

    func start() -> CommandStart {
        switch availability {
        case .available: return perform?() ?? .unavailable(.staleTarget)
        case .unavailable(let reason): return .unavailable(reason)
        case .invalidArguments(let reason): return .invalidArguments(reason)
        case .unknownCommand: return .unknownCommand
        }
    }
}

struct CommandContribution {
    var commands: [RegisteredCommand] = []
    var bindings: [KeyBinding] = []
}

/// A binding left out of a registration, because another contribution already has its key.
struct KeyBindingConflict {
    /// The binding's position in the contribution.
    let index: Int
    let binding: KeyBinding
    /// The contribution that keeps the key.
    let owner: CommandOwner
}

nonisolated enum CommandRegistrationError: Error, Equatable {
    case invalidOwner(CommandOwner), duplicateOwner(CommandOwner), invalidID(CommandID), emptyTitle(CommandID)
    case duplicateCommand(CommandID), unknownBindingCommand(CommandID), foreignBindingCommand(CommandID)
    /// The text says what is wrong with them.
    case wrongBindingArguments(CommandID, String)
    case invalidScope(CommandID), invalidStroke(KeyStroke)
    case reservedStroke(KeyStroke), conflictingStroke(KeyStroke)

    var message: String {
        switch self {
        case .invalidOwner(let owner): "“\(owner.namespace)” can't be used as a namespace."
        case .duplicateOwner(let owner): "“\(owner.namespace)” is already registered."
        case .invalidID(let id):
            "“\(id.rawValue)” can't be used as a command ID. Each part between dots starts with a lowercase letter and "
                + "contains only letters, digits, and hyphens."
        case .emptyTitle(let id): "The command “\(id.rawValue)” has no title."
        case .duplicateCommand(let id): "The command “\(id.rawValue)” is defined twice."
        case .unknownBindingCommand(let id): "There is no command “\(id.rawValue)” for this key."
        case .foreignBindingCommand(let id): "A key can't run “\(id.rawValue)”, because another contribution defines it."
        case .wrongBindingArguments(let id, let reason):
            "The key's arguments don't fit the command “\(id.rawValue)”. \(reason)"
        case .invalidScope(let id): "The command “\(id.rawValue)” doesn't run in any of the places of its key."
        case .invalidStroke(let stroke): "“\(stroke.name)” isn't a key."
        case .reservedStroke(let stroke): "The key “\(stroke.name)” is reserved in at least one of its places."
        case .conflictingStroke(let stroke): "The key “\(stroke.name)” is bound twice in the same place."
        }
    }
}

/// Says which part of a contribution kept it from being registered.
nonisolated struct CommandRegistrationFailure: Error, Equatable {
    /// Positions in the contribution's commands and bindings.
    enum Part: Equatable { case owner, command(Int), binding(Int) }

    let error: CommandRegistrationError
    let part: Part
}

@MainActor
final class CommandRegistry {
    private struct Registration {
        let instance = UUID()
        let commandIDs: [CommandID]
    }

    struct InstalledBinding {
        let owner: CommandOwner
        let instance: UUID
        let binding: KeyBinding
        /// Where the binding applies: the places in its scope where its command runs.
        let contexts: [KeyContext]
    }

    private var registrations: [CommandOwner: Registration] = [:]
    private var commands: [CommandID: (owner: CommandOwner, definition: RegisteredCommand)] = [:]
    private(set) var bindings: [InstalledBinding] = []

    /// Returns the bindings left out because contributions registered earlier have their keys.
    func register(_ contribution: CommandContribution, owner: CommandOwner) throws -> [KeyBindingConflict] {
        guard owner != .builtIn else { throw CommandRegistrationFailure(error: .invalidOwner(owner), part: .owner) }
        return try registerValidated(contribution, owner: owner)
    }

    func registerBuiltIns(_ contribution: CommandContribution) throws {
        _ = try registerValidated(contribution, owner: .builtIn)
    }

    private func registerValidated(_ contribution: CommandContribution, owner: CommandOwner) throws -> [KeyBindingConflict] {
        guard owner.isValid else { throw CommandRegistrationFailure(error: .invalidOwner(owner), part: .owner) }
        guard registrations[owner] == nil else {
            throw CommandRegistrationFailure(error: .duplicateOwner(owner), part: .owner)
        }
        var proposed = commands
        for (index, command) in contribution.commands.enumerated() {
            func failure(_ error: CommandRegistrationError) -> CommandRegistrationFailure {
                CommandRegistrationFailure(error: error, part: .command(index))
            }
            guard command.id.isValid, command.id.rawValue.hasPrefix(owner.namespace + ".") else {
                throw failure(.invalidID(command.id))
            }
            guard !command.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw failure(.emptyTitle(command.id))
            }
            guard proposed[command.id] == nil else { throw failure(.duplicateCommand(command.id)) }
            proposed[command.id] = (owner, command)
        }

        let registration = Registration(commandIDs: contribution.commands.map(\.id))
        var proposedBindings = bindings
        var conflicts: [KeyBindingConflict] = []
        var own: [(stroke: KeyStroke, contexts: [KeyContext])] = []
        for (index, contributed) in contribution.bindings.enumerated() {
            func failure(_ error: CommandRegistrationError) -> CommandRegistrationFailure {
                CommandRegistrationFailure(error: error, part: .binding(index))
            }
            guard let command = proposed[contributed.commandID] else {
                throw failure(.unknownBindingCommand(contributed.commandID))
            }
            guard command.owner == owner || command.owner == .builtIn else {
                throw failure(.foreignBindingCommand(contributed.commandID))
            }
            let binding: KeyBinding
            do {
                binding = try contributed.converted(for: command.definition)
            } catch {
                throw failure(.wrongBindingArguments(contributed.commandID, error.reason))
            }
            guard command.definition.argumentType == binding.argumentType else {
                throw failure(.wrongBindingArguments(binding.commandID, wrongArgumentType))
            }
            // A focused terminal keeps every key that only a built-in binding matches.
            let scoped = KeyContext.valid.filter {
                binding.scope.matches($0) && (owner != .builtIn || $0.surface != .terminal)
            }
            let contexts = scoped.filter { command.definition.scene.runs(in: $0.scene) }
            guard !contexts.isEmpty, owner != .builtIn || contexts.count == scoped.count else {
                throw failure(.invalidScope(binding.commandID))
            }
            guard binding.stroke.isValid else { throw failure(.invalidStroke(binding.stroke)) }
            guard !scoped.contains(where: { binding.isReserved(in: $0, owner: owner) }) else {
                throw failure(.reservedStroke(binding.stroke))
            }
            guard !own.contains(where: { $0.stroke == binding.stroke && $0.contexts.contains(where: contexts.contains) }) else {
                throw failure(.conflictingStroke(binding.stroke))
            }
            // Includes bindings left out below, so whether a contribution is valid doesn't depend on the others.
            own.append((binding.stroke, contexts))
            if owner != .builtIn, let holder = bindings.first(where: {
                $0.owner != .builtIn && $0.binding.stroke == binding.stroke && $0.contexts.contains(where: contexts.contains)
            }) {
                conflicts.append(KeyBindingConflict(index: index, binding: binding, owner: holder.owner))
                continue
            }
            proposedBindings.append(InstalledBinding(owner: owner, instance: registration.instance, binding: binding,
                                                     contexts: contexts))
        }

        registrations[owner] = registration
        commands = proposed
        bindings = proposedBindings
        return conflicts
    }

    func unregister(owner: CommandOwner) {
        guard owner != .builtIn, let registration = registrations.removeValue(forKey: owner) else { return }
        for id in registration.commandIDs {
            commands.removeValue(forKey: id)
        }
        bindings.removeAll { $0.owner == owner }
    }

    /// In the order of their IDs.
    var builtInCommands: [RegisteredCommand] {
        commands.values.filter { $0.owner == .builtIn }.map(\.definition).sorted { $0.id.rawValue < $1.id.rawValue }
    }

    func title(of id: CommandID) -> String? { commands[id]?.definition.title }

    func isInstalled(_ binding: InstalledBinding) -> Bool {
        registrations[binding.owner]?.instance == binding.instance
    }

    func invoker(for owner: CommandOwner, in scene: CommandScene) -> CommandInvoker? {
        guard let registration = registrations[owner], scene.isLive else { return nil }
        return CommandInvoker(registry: self, scene: scene, owner: owner, instance: registration.instance)
    }

    func availability<Arguments: Sendable>(of invocation: CommandInvocation<Arguments>, in scene: CommandScene) -> CommandAvailability {
        prepare(invocation.id, arguments: invocation.arguments, type: ObjectIdentifier(Arguments.self), in: scene,
                conversation: .shown).availability
    }

    func invoke<Arguments: Sendable>(_ invocation: CommandInvocation<Arguments>, in scene: CommandScene,
                                     conversation: ConversationSource = .shown) -> CommandStart {
        invoke(invocation.id, arguments: invocation.arguments, type: ObjectIdentifier(Arguments.self), in: scene,
               conversation: conversation)
    }

    func invoke(_ id: CommandID, arguments: any Sendable, type: ObjectIdentifier, in scene: CommandScene,
                conversation: ConversationSource = .shown) -> CommandStart {
        prepare(id, arguments: arguments, type: type, in: scene, conversation: conversation).start()
    }

    /// arguments makes the arguments for the command.
    fileprivate func invoke(
        _ id: CommandID, in scene: CommandScene, conversation: ConversationSource, owner: CommandOwner, instance: UUID,
        arguments: (RegisteredCommand) throws(CommandArgumentError) -> (value: any Sendable, type: ObjectIdentifier)
    ) -> CommandStart {
        guard registrations[owner]?.instance == instance else { return .unavailable(.staleRegistration) }
        guard !conversation.isStale else { return .unavailable(.staleConversation) }
        guard let command = commands[id], command.owner == owner || command.owner == .builtIn else {
            return .unknownCommand
        }
        do {
            let arguments = try arguments(command.definition)
            return invoke(id, arguments: arguments.value, type: arguments.type, in: scene, conversation: conversation)
        } catch {
            return .invalidArguments(error.reason)
        }
    }

    private func prepare(_ id: CommandID, arguments: any Sendable, type: ObjectIdentifier, in scene: CommandScene,
                         conversation source: ConversationSource) -> PreparedCommand {
        guard scene.isLive else { return PreparedCommand(availability: .unavailable(.staleScene)) }
        guard !source.isStale else { return PreparedCommand(availability: .unavailable(.staleConversation)) }
        let conversation = switch source {
        case .shown: scene.conversation
        case .captured(let conversation): conversation
        }
        guard let entry = commands[id] else { return PreparedCommand(availability: .unknownCommand) }
        guard entry.definition.argumentType == type else {
            return PreparedCommand(availability: .invalidArguments(wrongArgumentType))
        }
        guard entry.definition.scene.runs(in: scene.kind) else {
            return PreparedCommand(availability: .unavailable(.wrongScene))
        }
        guard let invoker = invoker(for: entry.owner, in: scene) else {
            return PreparedCommand(availability: .unavailable(.staleRegistration))
        }
        let context = CommandContext(scene: scene, conversation: conversation, invoker: invoker)
        let prepared = entry.definition.prepare(arguments, context)
        guard scene.isLive else { return PreparedCommand(availability: .unavailable(.staleScene)) }
        guard registrations[entry.owner]?.instance == invoker.instance else {
            return PreparedCommand(availability: .unavailable(.staleRegistration))
        }
        return prepared
    }
}

@MainActor
final class CommandInvoker {
    private weak var registry: CommandRegistry?
    private weak var scene: CommandScene?
    private let owner: CommandOwner
    fileprivate let instance: UUID

    fileprivate init(registry: CommandRegistry, scene: CommandScene, owner: CommandOwner, instance: UUID) {
        self.registry = registry
        self.scene = scene
        self.owner = owner
        self.instance = instance
    }

    func invoke<Arguments: Sendable>(_ invocation: CommandInvocation<Arguments>) -> CommandStart {
        invoke(invocation.id, conversation: .shown) { _ in (invocation.arguments, ObjectIdentifier(Arguments.self)) }
    }

    /// Converts arguments to the type that the command takes.
    func invoke(_ id: CommandID, converting arguments: JSON, conversation: ConversationSource) -> CommandStart {
        invoke(id, conversation: conversation) { command throws(CommandArgumentError) in
            (try command.convert(arguments), command.argumentType)
        }
    }

    private func invoke(
        _ id: CommandID, conversation: ConversationSource,
        arguments: (RegisteredCommand) throws(CommandArgumentError) -> (value: any Sendable, type: ObjectIdentifier)
    ) -> CommandStart {
        guard let scene, scene.isLive else { return .unavailable(.staleScene) }
        guard let registry else { return .unavailable(.staleRegistration) }
        return registry.invoke(id, in: scene, conversation: conversation, owner: owner, instance: instance, arguments: arguments)
    }
}
