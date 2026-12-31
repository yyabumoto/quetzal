import AppKit
import Carbon.HIToolbox

nonisolated struct KeyStroke: Hashable, Sendable {
    enum Base: Hashable, Sendable {
        case character(Character)
        case `return`, escape, up, down, left, right, pageUp, pageDown, home, end, backspace, forwardDelete, tab
    }

    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: UInt8
        static let command = Self(rawValue: 1 << 0)
        static let option = Self(rawValue: 1 << 1)
        static let shift = Self(rawValue: 1 << 2)
        static let control = Self(rawValue: 1 << 3)
        static let supported: Self = [.command, .option, .shift, .control]
    }

    let base: Base
    let modifiers: Modifiers

    init(_ base: Base, modifiers: Modifiers = []) {
        if case .character(let character) = base, let ascii = character.asciiValue, (65...90).contains(ascii) {
            self.base = .character(Character(String(UnicodeScalar(ascii + 32))))
        } else {
            self.base = base
        }
        self.modifiers = modifiers
    }

    /// Reads modifiers and a key joined with hyphens, such as `cmd-shift-r`.
    init?(name: String) {
        var rest = Substring(name)
        var modifiers: Modifiers = []
        while let (prefix, modifier) = Self.modifierNames.first(where: { rest.hasPrefix($0.name + "-") }) {
            rest = rest.dropFirst(prefix.count + 1)
            modifiers.insert(modifier)
        }
        if let base = Self.keyNames[String(rest)] {
            self.init(base, modifiers: modifiers)
        } else {
            guard rest.count == 1, let character = rest.first else { return nil }
            self.init(.character(character), modifiers: modifiers)
        }
        guard isValid else { return nil }
    }

    var name: String {
        let key = Self.keyNames.first { $0.value == base }?.key
        let character = if case .character(let character) = base { String(character) } else { "" }
        return Self.modifierNames.filter { modifiers.contains($0.modifier) }.map { $0.name + "-" }.joined() + (key ?? character)
    }

    /// In the order that name writes them.
    private static let modifierNames: [(name: String, modifier: Modifiers)] = [
        ("cmd", .command), ("option", .option), ("shift", .shift), ("ctrl", .control)
    ]
    private static let keyNames: [String: Base] = [
        "return": .return, "escape": .escape, "up": .up, "down": .down, "left": .left, "right": .right,
        "page-up": .pageUp, "page-down": .pageDown, "home": .home, "end": .end, "backspace": .backspace,
        "forward-delete": .forwardDelete, "tab": .tab, "space": .character(" ")
    ]

    var isValid: Bool {
        guard modifiers.isSubset(of: .supported) else { return false }
        guard case .character(let character) = base else { return true }
        return character.unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .nonspacingMark,
                 .spacingMark, .enclosingMark, .privateUse, .unassigned: return false
            default: return true
            }
        }
    }

    @MainActor init?(event: NSEvent) {
        guard event.type == .keyDown else { return nil }
        self.init(keyCode: event.keyCode, flags: event.modifierFlags, characters: event.characters,
                  baseCharacters: event.characters(byApplyingModifiers: []))
    }

    init?(keyCode: UInt16, flags: NSEvent.ModifierFlags, characters: String?, baseCharacters: @autoclosure () -> String?) {
        var modifiers: Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if let base = Self.nonprintingKeys[Int(keyCode)] {
            self.init(base, modifiers: modifiers)
        } else {
            // Option can produce no characters for a dead key, even when a Command chord has a base.
            guard modifiers.contains(.command) || characters?.isEmpty == false,
                  let base = baseCharacters(), base.count == 1,
                  let character = base.first else { return nil }
            self.init(.character(character), modifiers: modifiers)
        }
        guard isValid else { return nil }
    }

    private static let nonprintingKeys: [Int: Base] = [
        kVK_Return: .return, kVK_ANSI_KeypadEnter: .return, kVK_Escape: .escape,
        kVK_UpArrow: .up, kVK_DownArrow: .down, kVK_LeftArrow: .left, kVK_RightArrow: .right,
        kVK_PageUp: .pageUp, kVK_PageDown: .pageDown, kVK_Home: .home, kVK_End: .end,
        kVK_Delete: .backspace, kVK_ForwardDelete: .forwardDelete, kVK_Tab: .tab
    ]
}

/// The raw value is the name that plugins use.
nonisolated enum KeySurface: String, CaseIterable, Hashable, Sendable {
    case sidebar, composer, transcript, approval, terminal, other
    case readOnlyText = "read-only-text"
    case settingsField = "settings-field"

    var ownsTextInput: Bool {
        self == .composer || self == .readOnlyText || self == .settingsField || self == .terminal
    }
}

enum KeyPhase: CaseIterable, Hashable, Sendable {
    case setup, launching, activeIdle, activeTurn, disconnected
}

enum KeyTarget: Hashable, Sendable {
    case none, repositoryHeader, worktree, newWorktree, sessionRow, approvalCard, readOnlyBlock, preferenceField
}

struct KeyContext: Equatable, Sendable {
    let scene: CommandSceneKind
    let surface: KeySurface
    var phase: KeyPhase?
    var target: KeyTarget = .none

    static let valid: [Self] = {
        let targets: [KeySurface: [KeyTarget]] = [
            .sidebar: [.none, .repositoryHeader, .worktree, .newWorktree, .sessionRow],
            .approval: [.none, .approvalCard], .readOnlyText: [.none, .readOnlyBlock]
        ]
        let main = KeySurface.allCases.filter { $0 != .settingsField }.flatMap { surface in
            KeyPhase.allCases.flatMap { phase in
                (targets[surface] ?? [.none]).map {
                    Self(scene: .mainWindow, surface: surface, phase: phase, target: $0)
                }
            }
        }
        return main + [Self(scene: .settingsWindow, surface: .other),
                       Self(scene: .settingsWindow, surface: .settingsField, target: .preferenceField)]
    }()
}

struct KeyScope {
    let scenes: Set<CommandSceneKind>
    var surfaces: Set<KeySurface>?
    var phases: Set<KeyPhase>?
    var targets: Set<KeyTarget>?

    func matches(_ context: KeyContext) -> Bool {
        scenes.contains(context.scene)
            && (surfaces?.contains(context.surface) ?? true)
            && (phases.map { allowed in context.phase.map(allowed.contains) ?? false } ?? true)
            && (targets?.contains(context.target) ?? true)
    }
}

struct KeyFocus {
    let context: KeyContext
    var target: (any Sendable)?
}

@MainActor
struct KeyBinding {
    enum RepeatRule { case suppress, allow }

    let stroke: KeyStroke
    let scope: KeyScope
    let repeatRule: RepeatRule
    let commandID: CommandID
    let argumentType: ObjectIdentifier
    let arguments: (KeyFocus) -> (any Sendable)?
    /// What the arguments are converted from. nil when they already have their type.
    private var unconverted: JSON?

    init<Arguments: Sendable>(
        _ stroke: KeyStroke, scope: KeyScope, repeatRule: RepeatRule = .suppress,
        command: CommandID, arguments: @escaping (KeyFocus) -> Arguments?
    ) {
        self.init(stroke, scope: scope, repeatRule: repeatRule, command: command,
                  argumentType: ObjectIdentifier(Arguments.self), arguments: arguments)
    }

    /// arguments are converted for the command when the binding is registered.
    init(_ stroke: KeyStroke, scope: KeyScope, command: CommandID, converting arguments: JSON) {
        self.init(stroke, scope: scope, repeatRule: .suppress, command: command,
                  argumentType: ObjectIdentifier(JSON.self), arguments: { _ in nil })
        unconverted = arguments
    }

    private init(_ stroke: KeyStroke, scope: KeyScope, repeatRule: RepeatRule, command: CommandID,
                 argumentType: ObjectIdentifier, arguments: @escaping (KeyFocus) -> (any Sendable)?) {
        self.stroke = stroke
        self.scope = scope
        self.repeatRule = repeatRule
        commandID = command
        self.argumentType = argumentType
        self.arguments = arguments
    }

    /// The binding with arguments of the type that command takes.
    func converted(for command: RegisteredCommand) throws(CommandArgumentError) -> KeyBinding {
        guard let unconverted else { return self }
        let arguments = try command.convert(unconverted)
        return KeyBinding(stroke, scope: scope, repeatRule: repeatRule, command: commandID,
                          argumentType: command.argumentType) { _ in arguments }
    }

    func isReserved(in context: KeyContext, owner: CommandOwner) -> Bool {
        if stroke.isNativeMenuKey || stroke.base == .tab { return true }
        if context.scene == .mainWindow, stroke == KeyStroke(.return, modifiers: .command) {
            return owner != .builtIn || commandID.rawValue != "quetzal.message.send" || repeatRule != .suppress
        }
        if context.surface == .composer, stroke == KeyStroke(.escape) {
            return owner != .builtIn || commandID.rawValue != "quetzal.sidebar.focus" || repeatRule != .suppress
        }
        return owner == .builtIn && stroke.isNativeTextKey(in: context)
    }
}

extension KeyStroke {
    fileprivate var isNativeMenuKey: Bool {
        switch modifiers {
        case .command:
            switch base {
            case .character(let key): return ", `acfghmnopqstvwxyz".contains(key)
            default: return false
            }
        case [.command, .shift]:
            return [.character("z"), .character("`"), .character("q")].contains(base)
        case [.command, .option]:
            return [.character("h"), .character("m"), .character("w"), .character(" "), .escape].contains(base)
        case [.command, .option, .shift]: return base == .character("q")
        case [.command, .control]: return [.character("f"), .character("q"), .character(" ")].contains(base)
        case .control: return base == .character("`") // Show Terminal menu equivalent.
        default: return false
        }
    }

    fileprivate func isNativeTextKey(in context: KeyContext) -> Bool {
        guard context.surface.ownsTextInput else { return false }
        if modifiers == [.command, .option] {
            switch context.surface {
            case .readOnlyText: return base != .up && base != .down && base != .character("y")
            case .settingsField:
                guard case .character(let key) = base else { return true }
                return !"123456".contains(key)
            default: return true
            }
        }
        return true
    }
}

@MainActor
extension CommandRegistry {
    /// Returns true when the matching binding owns the event, including unavailable and suppressed actions.
    /// A contribution's binding takes priority over a built-in one. allowsBuiltIns is false when the focused view takes
    /// text input that built-in bindings must leave alone.
    func route(_ stroke: KeyStroke, repeating: Bool, focus: KeyFocus, in scene: CommandScene,
               allowsBuiltIns: Bool = true) -> Bool {
        let context = focus.context
        guard scene.isLive, scene.kind == context.scene else { return false }
        let matches = bindings.filter {
            $0.binding.stroke == stroke && $0.contexts.contains(context) && (allowsBuiltIns || $0.owner != .builtIn)
        }
        guard let installed = matches.first(where: { $0.owner != .builtIn }) ?? matches.first else { return false }
        let binding = installed.binding
        let composerEscape = context.surface == .composer && stroke == KeyStroke(.escape)
        guard !repeating || binding.repeatRule == .allow else { return !composerEscape }
        guard let arguments = binding.arguments(focus), isInstalled(installed) else {
            return !composerEscape
        }
        let result = invoke(binding.commandID, arguments: arguments, type: binding.argumentType, in: scene)
        guard composerEscape else { return true }
        return switch result {
        case .performed, .scheduled: true
        default: false
        }
    }
}
