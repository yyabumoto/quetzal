import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Quetzal

@MainActor
final class CommandRegistryTests: XCTestCase {
    private let owner = CommandOwner(namespace: "example.notes")
    private let note = CommandID(rawValue: "example.notes.openNote")
    private let sidebar = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar])

    private struct OpenNote: Sendable {
        let id: UUID
        let selection: Int
    }

    private final class NoteState {
        var target: UUID?
        var enabled = true
    }

    func testExtensionKeyAndInvokerUseSameDispatcherAndExpire() throws {
        let registry = CommandRegistry()
        let scene = CommandScene(.mainWindow)
        let otherWindow = CommandScene(.mainWindow)
        let target = UUID()
        let state = NoteState()
        state.target = target
        var calls: [UUID] = []
        var savedInvoker: CommandInvoker?
        let definition = CommandDefinition<OpenNote>(
            id: note, title: "Open Note", scene: .mainWindow,
            validate: { $0.selection >= 0 },
            isTargetLive: { $0.id == state.target && $1.sceneID == scene.id },
            availability: { _, _ in state.enabled ? .available : .unavailable(.disabled("Note is locked")) }
        ) { arguments, context in
            calls.append(arguments.id)
            savedInvoker = context.invoker
            return .performed
        }
        let key = KeyStroke(.character("n"))
        let binding = KeyBinding(key, scope: sidebar, command: note) { focus in
            (focus.target as? UUID).map { OpenNote(id: $0, selection: 0) }
        }
        let contribution = CommandContribution(commands: [RegisteredCommand(definition)], bindings: [binding])
        let invocation = CommandInvocation(id: note, arguments: OpenNote(id: target, selection: 0))
        let focus = KeyFocus(context: KeyContext(scene: .mainWindow, surface: .sidebar, phase: .setup), target: target)
        try registry.register(contribution, owner: owner)

        XCTAssertEqual(registry.availability(of: invocation, in: scene), .available)
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: target), in: scene), .invalidArguments)
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: OpenNote(id: target, selection: -1)),
                                       in: scene), .invalidArguments)
        XCTAssertEqual(registry.invoke(invocation, in: CommandScene(.settingsWindow)), .unavailable(.wrongScene))
        XCTAssertEqual(registry.invoke(invocation, in: otherWindow), .unavailable(.staleTarget))
        XCTAssertFalse(registry.route(key, repeating: false, focus: focus, in: CommandScene(.settingsWindow)))
        state.enabled = false
        XCTAssertEqual(registry.invoke(invocation, in: scene), .unavailable(.disabled("Note is locked")))
        XCTAssertTrue(registry.route(key, repeating: false, focus: focus, in: scene))
        state.enabled = true
        state.target = nil
        XCTAssertTrue(registry.route(key, repeating: false, focus: focus, in: scene))
        XCTAssertTrue(registry.route(key, repeating: false, focus: KeyFocus(context: focus.context), in: scene))
        state.target = target
        XCTAssertTrue(registry.route(key, repeating: true, focus: focus, in: scene))
        XCTAssertTrue(calls.isEmpty)

        XCTAssertTrue(registry.route(key, repeating: false, focus: focus, in: scene))
        let former = try XCTUnwrap(savedInvoker)
        XCTAssertEqual(former.invoke(invocation), .performed)
        XCTAssertEqual(calls, [target, target])
        registry.unregister(owner: owner)
        XCTAssertFalse(registry.route(key, repeating: false, focus: focus, in: scene))
        XCTAssertEqual(registry.invoke(invocation, in: scene), .unknownCommand)
        XCTAssertEqual(former.invoke(invocation), .unavailable(.staleRegistration))

        try registry.register(contribution, owner: owner)
        XCTAssertEqual(former.invoke(invocation), .unavailable(.staleRegistration))
        let fresh = try XCTUnwrap(registry.invoker(for: owner, in: scene))
        XCTAssertEqual(fresh.invoke(invocation), .performed)
        scene.invalidate()
        XCTAssertEqual(fresh.invoke(invocation), .unavailable(.staleScene))
        XCTAssertFalse(registry.route(key, repeating: false, focus: focus, in: scene))
    }

    func testRegistrationIsAtomicAcrossNormalizedStrokeConflictsAndInvalidWiring() throws {
        let registry = CommandRegistry()
        let key = KeyStroke(.character("K"), modifiers: [.command, .option])
        let builtIn = CommandID(rawValue: "quetzal.sidebar.example")
        let base = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar, .other])
        try registry.registerBuiltIns(CommandContribution(
            commands: [integerCommand(builtIn)], bindings: [integerBinding(key, base, builtIn)]
        ))
        let attempts: [(CommandContribution, CommandRegistrationError)] = [
            (CommandContribution(commands: [integerCommand(note), integerCommand(note)]), .duplicateCommand(note)),
            (CommandContribution(commands: [integerCommand(CommandID(rawValue: "foreign.open"))]),
             .invalidID(CommandID(rawValue: "foreign.open"))),
            (CommandContribution(bindings: [integerBinding(key, sidebar, note)]), .unknownBindingCommand(note)),
            (CommandContribution(bindings: [integerBinding(key, sidebar, builtIn)]), .foreignBindingCommand(builtIn)),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                KeyBinding(KeyStroke(.up), scope: sidebar, command: note) { _ in "wrong type" }
            ]), .wrongBindingArguments(note)),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                integerBinding(KeyStroke(.up), sidebar, note),
                integerBinding(KeyStroke(.character("k"), modifiers: [.command, .option]), sidebar, note)
            ]), .conflictingStroke(key)),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                integerBinding(KeyStroke(.character("k")), KeyScope(scenes: [.mainWindow], surfaces: [.settingsField]), note)
            ]), .invalidScope(note))
        ]
        let scene = CommandScene(.mainWindow)
        for (contribution, expected) in attempts {
            XCTAssertThrowsError(try registry.register(contribution, owner: owner)) {
                XCTAssertEqual($0 as? CommandRegistrationError, expected)
            }
            XCTAssertNil(registry.invoker(for: owner, in: scene))
            XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: 1), in: scene), .unknownCommand)
            XCTAssertEqual(registry.bindings.count, 1)
        }
        XCTAssertThrowsError(try registry.register(CommandContribution(), owner: .builtIn)) {
            XCTAssertEqual($0 as? CommandRegistrationError, .invalidOwner(.builtIn))
        }
        let reservedOwner = CommandOwner(namespace: "quetzal.notes")
        XCTAssertThrowsError(try registry.register(CommandContribution(), owner: reservedOwner)) {
            XCTAssertEqual($0 as? CommandRegistrationError, .invalidOwner(reservedOwner))
        }
        try registry.register(CommandContribution(commands: [integerCommand(note)]), owner: owner)
        XCTAssertThrowsError(try registry.register(CommandContribution(), owner: owner)) {
            XCTAssertEqual($0 as? CommandRegistrationError, .duplicateOwner(self.owner))
        }
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: 1), in: scene), .performed)
    }

    func testNamesCanContainHyphensButNotOtherUnsupportedCharacters() throws {
        let registry = CommandRegistry()
        let hyphenated = CommandID(rawValue: "my-plugin.open-note")
        try registry.register(CommandContribution(commands: [integerCommand(hyphenated)]),
                              owner: CommandOwner(namespace: "my-plugin"))
        XCTAssertEqual(registry.invoke(CommandInvocation(id: hyphenated, arguments: 1), in: CommandScene(.mainWindow)), .performed)
        for namespace in ["-plugin", "my_plugin", "My-plugin", "my plugin", "my..plugin", ""] {
            let invalid = CommandOwner(namespace: namespace)
            XCTAssertThrowsError(try registry.register(CommandContribution(), owner: invalid), namespace) {
                XCTAssertEqual($0 as? CommandRegistrationError, .invalidOwner(invalid), namespace)
            }
        }
        for name in ["-open", "open_note", "open note"] {
            let invalid = CommandID(rawValue: "example.notes.\(name)")
            XCTAssertThrowsError(try registry.register(CommandContribution(commands: [integerCommand(invalid)]), owner: owner), name) {
                XCTAssertEqual($0 as? CommandRegistrationError, .invalidID(invalid), name)
            }
        }
    }

    func testDisjointRowAndPhaseBindingsAndNativeFallback() throws {
        let registry = CommandRegistry()
        let id = note
        var calls: [Int] = []
        let command = RegisteredCommand(CommandDefinition<Int>(id: id, title: "Log", scene: .mainWindow) { value, _ in
            calls.append(value)
            return .performed
        })
        let stop = KeyStroke(.character("x"), modifiers: [.command, .option])
        let remove = KeyStroke(.backspace, modifiers: [.command, .option])
        let launching = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], phases: [.launching])
        let turn = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], phases: [.activeTurn])
        let repo = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], targets: [.repositoryHeader])
        let session = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], targets: [.sessionRow])
        try registry.register(CommandContribution(commands: [command], bindings: [
            KeyBinding(stop, scope: launching, command: id) { _ in 1 },
            KeyBinding(stop, scope: turn, command: id) { _ in 2 },
            KeyBinding(remove, scope: repo, command: id) { _ in 3 },
            KeyBinding(remove, scope: session, repeatRule: .allow, command: id) { _ in 4 }
        ]), owner: owner)
        let scene = CommandScene(.mainWindow)
        var context = KeyContext(scene: .mainWindow, surface: .sidebar, phase: .setup, target: .repositoryHeader)
        XCTAssertFalse(registry.route(stop, repeating: false, focus: KeyFocus(context: context), in: scene))
        XCTAssertTrue(registry.route(remove, repeating: false, focus: KeyFocus(context: context), in: scene))
        context.phase = .launching
        context.target = .sessionRow
        XCTAssertTrue(registry.route(stop, repeating: false, focus: KeyFocus(context: context), in: scene))
        XCTAssertTrue(registry.route(remove, repeating: true, focus: KeyFocus(context: context), in: scene))
        context.phase = .activeTurn
        XCTAssertTrue(registry.route(stop, repeating: false, focus: KeyFocus(context: context), in: scene))
        XCTAssertEqual(calls, [3, 1, 4, 2])
    }

    func testNativeReservationsAndComposerFallback() throws {
        let registry = CommandRegistry()
        let composer = KeyScope(scenes: [.mainWindow], surfaces: [.composer])
        let send = KeyStroke(.return, modifiers: .command)
        let escape = KeyStroke(.escape)
        for (key, scope) in [(KeyStroke(.character(","), modifiers: .command), sidebar),
                             (KeyStroke(.character("m"), modifiers: [.command, .option]), sidebar),
                             (KeyStroke(.character("`"), modifiers: .control), sidebar),
                             (KeyStroke(.tab), sidebar), (send, sidebar), (escape, composer),
                             (KeyStroke(.character("j")), composer), (KeyStroke(.return), composer)] {
            XCTAssertThrowsError(try registry.register(CommandContribution(
                commands: [integerCommand(note)], bindings: [integerBinding(key, scope, note)]
            ), owner: owner)) {
                XCTAssertEqual($0 as? CommandRegistrationError, .reservedStroke(key))
            }
        }
        let state = NoteState()
        state.enabled = false
        var sends = 0
        let sendID = CommandID(rawValue: "quetzal.message.send")
        let focusID = CommandID(rawValue: "quetzal.sidebar.focus")
        let sendCommand = RegisteredCommand(CommandDefinition<Int>(id: sendID, title: "Send", scene: .mainWindow,
                                                                    availability: { _, _ in .unavailable(.disabled("Empty draft")) }) { _, _ in
            sends += 1
            return .performed
        })
        let focusCommand = RegisteredCommand(CommandDefinition<Int>(id: focusID, title: "Focus", scene: .mainWindow) { _, _ in
            state.enabled ? .performed : .unavailable(.disabled("Sidebar unavailable"))
        })
        try registry.registerBuiltIns(CommandContribution(commands: [sendCommand, focusCommand], bindings: [
            integerBinding(send, composer, sendID), integerBinding(escape, composer, focusID)
        ]))
        let scene = CommandScene(.mainWindow)
        let focus = KeyFocus(context: KeyContext(scene: .mainWindow, surface: .composer, phase: .setup))
        XCTAssertTrue(registry.route(send, repeating: false, focus: focus, in: scene))
        XCTAssertTrue(registry.route(send, repeating: true, focus: focus, in: scene))
        XCTAssertFalse(registry.route(escape, repeating: false, focus: focus, in: scene))
        state.enabled = true
        XCTAssertTrue(registry.route(escape, repeating: false, focus: focus, in: scene))
        XCTAssertFalse(registry.route(escape, repeating: true, focus: focus, in: scene))
        XCTAssertEqual(sends, 0)
    }

    func testExtensionBindingsCanReferenceOnlyOptedInBuiltInsAndAreRemovedIndependently() throws {
        let registry = CommandRegistry()
        let id = CommandID(rawValue: "quetzal.sidebar.example")
        let original = KeyStroke(.up)
        let added = KeyStroke(.down)
        try registry.registerBuiltIns(CommandContribution(commands: [RegisteredCommand(CommandDefinition<Int>(
            id: id, title: "Example", scene: .mainWindow, acceptsExtensionBindings: true
        ) { _, _ in .performed })], bindings: [integerBinding(original, sidebar, id)]))
        try registry.register(CommandContribution(bindings: [integerBinding(added, sidebar, id)]), owner: owner)
        let scene = CommandScene(.mainWindow)
        let focus = KeyFocus(context: KeyContext(scene: .mainWindow, surface: .sidebar, phase: .setup))
        XCTAssertTrue(registry.route(added, repeating: false, focus: focus, in: scene))
        registry.unregister(owner: owner)
        XCTAssertTrue(registry.route(original, repeating: false, focus: focus, in: scene))
        XCTAssertFalse(registry.route(added, repeating: false, focus: focus, in: scene))
    }

    func testApplicationCommandRunsInEveryWindowAndReceivesItsKind() throws {
        let registry = CommandRegistry()
        let window = CommandID(rawValue: "example.notes.window")
        var kinds: [CommandSceneKind] = []
        let everywhere = RegisteredCommand(CommandDefinition<Int>(id: note, title: "Everywhere", scene: .application) { _, context in
            kinds.append(context.sceneKind)
            return .performed
        })
        try registry.register(CommandContribution(commands: [everywhere, integerCommand(window)]), owner: owner)
        for kind in [CommandSceneKind.mainWindow, .settingsWindow] {
            XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: 1), in: CommandScene(kind)), .performed)
        }
        XCTAssertEqual(kinds, [.mainWindow, .settingsWindow])
        XCTAssertEqual(registry.invoke(CommandInvocation(id: window, arguments: 1), in: CommandScene(.settingsWindow)),
                       .unavailable(.wrongScene))
    }

    func testBindingAppliesOnlyWhereItsCommandRuns() throws {
        let registry = CommandRegistry()
        let key = KeyStroke(.character("j"))
        let both = KeyScope(scenes: [.mainWindow, .settingsWindow], surfaces: [.other])
        let settings = KeyScope(scenes: [.settingsWindow], surfaces: [.other])
        XCTAssertThrowsError(try registry.register(CommandContribution(
            commands: [integerCommand(note)], bindings: [integerBinding(key, settings, note)]
        ), owner: owner)) {
            XCTAssertEqual($0 as? CommandRegistrationError, .invalidScope(self.note))
        }
        try registry.register(CommandContribution(
            commands: [integerCommand(note)], bindings: [integerBinding(key, both, note)]
        ), owner: owner)
        XCTAssertTrue(registry.route(key, repeating: false, focus: main(.other), in: CommandScene(.mainWindow)))
        XCTAssertFalse(registry.route(key, repeating: false, focus: settingsFocus, in: CommandScene(.settingsWindow)))
    }

    func testKeyNormalizationUsesSemanticReturnAndLayoutBase() {
        for code in [kVK_Return, kVK_ANSI_KeypadEnter] {
            XCTAssertEqual(KeyStroke(keyCode: UInt16(code), flags: [.command, .numericPad], characters: "\r", baseCharacters: nil),
                           KeyStroke(.return, modifiers: .command))
        }
        for (code, base) in [(kVK_ANSI_J, "J"), (kVK_ANSI_K, "K")] {
            XCTAssertEqual(KeyStroke(keyCode: UInt16(code), flags: [.shift, .capsLock], characters: base, baseCharacters: base),
                           KeyStroke(.character(base.first!), modifiers: .shift))
        }
        XCTAssertEqual(KeyStroke(keyCode: UInt16(kVK_ANSI_E), flags: [.command, .option], characters: "", baseCharacters: "e"),
                       KeyStroke(.character("e"), modifiers: [.command, .option]))
        XCTAssertNil(KeyStroke(keyCode: UInt16(kVK_ANSI_E), flags: .option, characters: "", baseCharacters: "e"))
        XCTAssertNil(KeyStroke(keyCode: UInt16(kVK_ANSI_J), flags: .command, characters: "j", baseCharacters: nil))
        XCTAssertNil(KeyStroke(keyCode: UInt16(kVK_ANSI_J), flags: [], characters: "j", baseCharacters: "jj"))
        XCTAssertEqual(KeyStroke(keyCode: UInt16(kVK_ANSI_J), flags: .capsLock, characters: "Й", baseCharacters: "й"),
                       KeyStroke(.character("й")))
    }

    private let settingsFocus = KeyFocus(context: KeyContext(scene: .settingsWindow, surface: .other))

    private func main(_ surface: KeySurface) -> KeyFocus {
        KeyFocus(context: KeyContext(scene: .mainWindow, surface: surface, phase: .setup))
    }

    private func integerCommand(_ id: CommandID) -> RegisteredCommand {
        RegisteredCommand(CommandDefinition<Int>(id: id, title: "Example", scene: .mainWindow) { _, _ in .performed })
    }

    private func integerBinding(_ key: KeyStroke, _ scope: KeyScope, _ id: CommandID) -> KeyBinding {
        KeyBinding(key, scope: scope, command: id) { _ in 1 }
    }
}
