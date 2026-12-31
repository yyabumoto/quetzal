import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Quetzal

@MainActor
final class CommandRegistryTests: XCTestCase {
    private let owner = CommandOwner(namespace: "example.notes")
    private let note = CommandID(rawValue: "example.notes.openNote")
    private let sidebar = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar])
    private let everywhere = KeyScope(scenes: [.mainWindow, .settingsWindow])

    private nonisolated struct OpenNote: Codable, Equatable, Sendable {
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
            validate: { $0.selection >= 0 ? nil : "“selection” is negative." },
            isTargetLive: { $0.id == state.target && $1.scene.id == scene.id },
            availability: { _, _ in state.enabled ? .available : .unavailable(.disabled("Note is locked")) }
        ) { arguments, context in
            calls.append(arguments.id)
            savedInvoker = context.invoker
            return .performed()
        }
        let key = KeyStroke(.character("n"))
        let binding = KeyBinding(key, scope: sidebar, command: note) { focus in
            (focus.target as? UUID).map { OpenNote(id: $0, selection: 0) }
        }
        let contribution = CommandContribution(commands: [RegisteredCommand(definition)], bindings: [binding])
        let invocation = CommandInvocation(id: note, arguments: OpenNote(id: target, selection: 0))
        let focus = KeyFocus(context: KeyContext(scene: .mainWindow, surface: .sidebar, phase: .setup), target: target)
        XCTAssertTrue(try registry.register(contribution, owner: owner).isEmpty)

        XCTAssertEqual(registry.availability(of: invocation, in: scene), .available)
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: target), in: scene),
                       .invalidArguments("The arguments don't have the type that the command takes."))
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: OpenNote(id: target, selection: -1)),
                                       in: scene), .invalidArguments("“selection” is negative."))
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
        XCTAssertEqual(former.invoke(invocation), .performed())
        XCTAssertEqual(calls, [target, target])
        registry.unregister(owner: owner)
        XCTAssertFalse(registry.route(key, repeating: false, focus: focus, in: scene))
        XCTAssertEqual(registry.invoke(invocation, in: scene), .unknownCommand)
        XCTAssertEqual(former.invoke(invocation), .unavailable(.staleRegistration))

        XCTAssertTrue(try registry.register(contribution, owner: owner).isEmpty)
        XCTAssertEqual(former.invoke(invocation), .unavailable(.staleRegistration))
        let fresh = try XCTUnwrap(registry.invoker(for: owner, in: scene))
        XCTAssertEqual(fresh.invoke(invocation), .performed())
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
        let foreign = CommandID(rawValue: "example.tasks.open")
        let taken = KeyStroke(.down)
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [integerCommand(foreign)], bindings: [integerBinding(taken, sidebar, foreign)]
        ), owner: CommandOwner(namespace: "example.tasks")).isEmpty)
        let attempts: [(CommandContribution, CommandRegistrationError)] = [
            (CommandContribution(commands: [integerCommand(note), integerCommand(note)]), .duplicateCommand(note)),
            (CommandContribution(commands: [integerCommand(CommandID(rawValue: "foreign.open"))]),
             .invalidID(CommandID(rawValue: "foreign.open"))),
            (CommandContribution(bindings: [integerBinding(key, sidebar, note)]), .unknownBindingCommand(note)),
            (CommandContribution(bindings: [integerBinding(key, sidebar, foreign)]), .foreignBindingCommand(foreign)),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                KeyBinding(KeyStroke(.up), scope: sidebar, command: note) { _ in "wrong type" }
            ]), .wrongBindingArguments(note, "The arguments don't have the type that the command takes.")),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                KeyBinding(KeyStroke(.up), scope: sidebar, command: note, converting: .array([]))
            ]), .wrongBindingArguments(note, "The arguments must be a table with named fields.")),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                integerBinding(key, base, note),
                integerBinding(KeyStroke(.character("k"), modifiers: [.command, .option]), sidebar, note)
            ]), .conflictingStroke(key)),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                integerBinding(taken, sidebar, note), integerBinding(taken, base, note)
            ]), .conflictingStroke(taken)),
            (CommandContribution(commands: [integerCommand(note)], bindings: [
                integerBinding(KeyStroke(.character("k")), KeyScope(scenes: [.mainWindow], surfaces: [.settingsField]), note)
            ]), .invalidScope(note))
        ]
        let scene = CommandScene(.mainWindow)
        for (contribution, expected) in attempts {
            XCTAssertThrowsError(try registry.register(contribution, owner: owner)) {
                XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, expected)
            }
            XCTAssertNil(registry.invoker(for: owner, in: scene))
            XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: 1), in: scene), .unknownCommand)
            XCTAssertEqual(registry.bindings.count, 2)
        }
        XCTAssertThrowsError(try registry.register(CommandContribution(), owner: .builtIn)) {
            XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .invalidOwner(.builtIn))
        }
        let reservedOwner = CommandOwner(namespace: "quetzal.notes")
        XCTAssertThrowsError(try registry.register(CommandContribution(), owner: reservedOwner)) {
            XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .invalidOwner(reservedOwner))
        }
        XCTAssertTrue(try registry.register(CommandContribution(commands: [integerCommand(note)]), owner: owner).isEmpty)
        XCTAssertThrowsError(try registry.register(CommandContribution(), owner: owner)) {
            XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .duplicateOwner(self.owner))
        }
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: 1), in: scene), .performed())
    }

    func testNamesCanContainHyphensButNotOtherUnsupportedCharacters() throws {
        let registry = CommandRegistry()
        let hyphenated = CommandID(rawValue: "my-plugin.open-note")
        XCTAssertTrue(try registry.register(CommandContribution(commands: [integerCommand(hyphenated)]),
                                            owner: CommandOwner(namespace: "my-plugin")).isEmpty)
        XCTAssertEqual(registry.invoke(CommandInvocation(id: hyphenated, arguments: 1), in: CommandScene(.mainWindow)), .performed())
        for namespace in ["-plugin", "my_plugin", "My-plugin", "my plugin", "my..plugin", ""] {
            let invalid = CommandOwner(namespace: namespace)
            XCTAssertThrowsError(try registry.register(CommandContribution(), owner: invalid), namespace) {
                XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .invalidOwner(invalid), namespace)
            }
        }
        for name in ["-open", "open_note", "open note"] {
            let invalid = CommandID(rawValue: "example.notes.\(name)")
            XCTAssertThrowsError(try registry.register(CommandContribution(commands: [integerCommand(invalid)]), owner: owner), name) {
                XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .invalidID(invalid), name)
            }
        }
    }

    func testDisjointRowAndPhaseBindingsAndNativeFallback() throws {
        let registry = CommandRegistry()
        let id = note
        var calls: [Int] = []
        let command = RegisteredCommand(CommandDefinition<Int>(id: id, title: "Log", scene: .mainWindow) { value, _ in
            calls.append(value)
            return .performed()
        })
        let stop = KeyStroke(.character("x"), modifiers: [.command, .option])
        let remove = KeyStroke(.backspace, modifiers: [.command, .option])
        let launching = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], phases: [.launching])
        let turn = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], phases: [.activeTurn])
        let repo = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], targets: [.repositoryHeader])
        let session = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar], targets: [.sessionRow])
        XCTAssertTrue(try registry.register(CommandContribution(commands: [command], bindings: [
            KeyBinding(stop, scope: launching, command: id) { _ in 1 },
            KeyBinding(stop, scope: turn, command: id) { _ in 2 },
            KeyBinding(remove, scope: repo, command: id) { _ in 3 },
            KeyBinding(remove, scope: session, repeatRule: .allow, command: id) { _ in 4 }
        ]), owner: owner).isEmpty)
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
                             (KeyStroke(.character("c"), modifiers: .command), everywhere),
                             (KeyStroke(.tab), sidebar), (KeyStroke(.tab), everywhere), (send, sidebar), (send, everywhere),
                             (escape, composer), (escape, everywhere)] {
            XCTAssertThrowsError(try registry.register(CommandContribution(
                commands: [integerCommand(note)], bindings: [integerBinding(key, scope, note)]
            ), owner: owner)) {
                XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .reservedStroke(key))
            }
        }
        let outsideComposer = KeyScope(scenes: [.mainWindow], surfaces: Set(KeySurface.allCases).subtracting([.composer]))
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [integerCommand(note)], bindings: [integerBinding(escape, outsideComposer, note)]
        ), owner: owner).isEmpty)
        let state = NoteState()
        state.enabled = false
        var sends = 0
        let sendID = CommandID(rawValue: "quetzal.message.send")
        let focusID = CommandID(rawValue: "quetzal.sidebar.focus")
        let sendCommand = RegisteredCommand(CommandDefinition<Int>(id: sendID, title: "Send", scene: .mainWindow,
                                                                    availability: { _, _ in .unavailable(.disabled("Empty draft")) }) { _, _ in
            sends += 1
            return .performed()
        })
        let focusCommand = RegisteredCommand(CommandDefinition<Int>(id: focusID, title: "Focus", scene: .mainWindow) { _, _ in
            state.enabled ? .performed() :.unavailable(.disabled("Sidebar unavailable"))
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

    func testContributionCanBindAnyBuiltInCommand() throws {
        let registry = CommandRegistry()
        let id = CommandID(rawValue: "quetzal.sidebar.example")
        let original = KeyStroke(.up)
        let added = KeyStroke(.down)
        var calls = 0
        try registry.registerBuiltIns(CommandContribution(
            commands: [command(id) { calls += 1 }], bindings: [integerBinding(original, sidebar, id)]
        ))
        XCTAssertTrue(try registry.register(CommandContribution(bindings: [integerBinding(added, sidebar, id)]), owner: owner).isEmpty)
        let scene = CommandScene(.mainWindow)
        XCTAssertTrue(registry.route(added, repeating: false, focus: main(.sidebar), in: scene))
        XCTAssertEqual(calls, 1)
        registry.unregister(owner: owner)
        XCTAssertTrue(registry.route(original, repeating: false, focus: main(.sidebar), in: scene))
        XCTAssertFalse(registry.route(added, repeating: false, focus: main(.sidebar), in: scene))
        XCTAssertEqual(calls, 2)
    }

    func testContributionOverridesABuiltInKeyUntilItIsRemoved() throws {
        let builtIn = CommandID(rawValue: "quetzal.sidebar.example")
        let key = KeyStroke(.up)
        for builtInsFirst in [true, false] {
            let registry = CommandRegistry()
            var calls: [CommandID] = []
            let builtIns = CommandContribution(
                commands: [command(builtIn) { calls.append(builtIn) }],
                bindings: [integerBinding(key, KeyScope(scenes: [.mainWindow], surfaces: [.sidebar, .other]), builtIn)]
            )
            let contribution = CommandContribution(commands: [command(note) { calls.append(self.note) }],
                                                   bindings: [integerBinding(key, sidebar, note)])
            if builtInsFirst { try registry.registerBuiltIns(builtIns) }
            XCTAssertTrue(try registry.register(contribution, owner: owner).isEmpty)
            if !builtInsFirst { try registry.registerBuiltIns(builtIns) }

            let scene = CommandScene(.mainWindow)
            XCTAssertTrue(registry.route(key, repeating: false, focus: main(.sidebar), in: scene))
            XCTAssertTrue(registry.route(key, repeating: false, focus: main(.other), in: scene))
            registry.unregister(owner: owner)
            XCTAssertTrue(registry.route(key, repeating: false, focus: main(.sidebar), in: scene))
            XCTAssertEqual(calls, [note, builtIn, builtIn])
        }
    }

    func testOverridingBindingKeepsTheKeyWhenItsCommandCannotRun() throws {
        let registry = CommandRegistry()
        let builtIn = CommandID(rawValue: "quetzal.sidebar.example")
        let unavailable = KeyStroke(.up), withoutArguments = KeyStroke(.down), suppressed = KeyStroke(.left)
        let keys = [unavailable, withoutArguments, suppressed]
        var builtInCalls = 0
        var calls = 0
        try registry.registerBuiltIns(CommandContribution(
            commands: [command(builtIn) { builtInCalls += 1 }],
            bindings: keys.map { KeyBinding($0, scope: sidebar, repeatRule: .allow, command: builtIn) { _ in 1 } }
        ))
        let definition = CommandDefinition<Int>(
            id: note, title: "Open Note", scene: .mainWindow,
            availability: { value, _ in value == 1 ? .available : .unavailable(.disabled("Note is locked")) }
        ) { _, _ in
            calls += 1
            return .performed()
        }
        XCTAssertTrue(try registry.register(CommandContribution(commands: [RegisteredCommand(definition)], bindings: [
            KeyBinding(unavailable, scope: sidebar, command: note) { _ in 0 },
            KeyBinding(withoutArguments, scope: sidebar, command: note) { _ in nil as Int? },
            KeyBinding(suppressed, scope: sidebar, command: note) { _ in 1 }
        ]), owner: owner).isEmpty)
        let scene = CommandScene(.mainWindow)
        for key in keys {
            XCTAssertTrue(registry.route(key, repeating: key == suppressed, focus: main(.sidebar), in: scene))
        }
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(builtInCalls, 0)
    }

    func testOnlyContributionsCanBindTextKeysInTheComposer() throws {
        let composer = KeyScope(scenes: [.mainWindow], surfaces: [.composer])
        let builtIn = CommandID(rawValue: "quetzal.message.example")
        for key in [KeyStroke(.character("j")), KeyStroke(.return)] {
            let registry = CommandRegistry()
            XCTAssertThrowsError(try registry.registerBuiltIns(CommandContribution(
                commands: [integerCommand(builtIn)], bindings: [integerBinding(key, composer, builtIn)]
            ))) {
                XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .reservedStroke(key))
            }
            XCTAssertTrue(try registry.register(CommandContribution(
                commands: [integerCommand(note)], bindings: [integerBinding(key, composer, note)]
            ), owner: owner).isEmpty)
            XCTAssertTrue(registry.route(key, repeating: false, focus: main(.composer), in: CommandScene(.mainWindow)))
        }
    }

    func testBuiltInBindingNeverAppliesInATerminal() throws {
        let registry = CommandRegistry()
        let builtIn = CommandID(rawValue: "quetzal.sidebar.example")
        let key = KeyStroke(.up)
        XCTAssertThrowsError(try registry.registerBuiltIns(CommandContribution(
            commands: [integerCommand(builtIn)],
            bindings: [integerBinding(key, KeyScope(scenes: [.mainWindow], surfaces: [.terminal]), builtIn)]
        ))) {
            XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .invalidScope(builtIn))
        }
        try registry.registerBuiltIns(CommandContribution(
            commands: [integerCommand(builtIn)],
            bindings: [integerBinding(key, KeyScope(scenes: [.mainWindow], surfaces: [.other, .terminal]), builtIn)]
        ))
        let scene = CommandScene(.mainWindow)
        XCTAssertTrue(registry.route(key, repeating: false, focus: main(.other), in: scene))
        XCTAssertFalse(registry.route(key, repeating: false, focus: main(.terminal), in: scene))
    }

    func testLaterContributionLosesOnlyItsConflictingBinding() throws {
        let registry = CommandRegistry()
        let task = CommandID(rawValue: "example.tasks.open")
        let tasks = CommandOwner(namespace: "example.tasks")
        let shared = KeyStroke(.up), free = KeyStroke(.down)
        var calls: [CommandID] = []
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [command(note) { calls.append(self.note) }], bindings: [integerBinding(shared, sidebar, note)]
        ), owner: owner).isEmpty)
        // Overlaps in the sidebar only.
        let wider = KeyScope(scenes: [.mainWindow], surfaces: [.sidebar, .other])
        let later = CommandContribution(commands: [command(task) { calls.append(task) }],
                                        bindings: [integerBinding(shared, wider, task), integerBinding(free, sidebar, task)])
        let conflicts = try registry.register(later, owner: tasks)
        XCTAssertEqual(conflicts.map(\.index), [0])
        XCTAssertEqual(conflicts.map(\.binding.stroke), [shared])
        XCTAssertEqual(conflicts.map(\.binding.commandID), [task])
        XCTAssertEqual(conflicts.map(\.owner), [owner])

        let scene = CommandScene(.mainWindow)
        XCTAssertTrue(registry.route(shared, repeating: false, focus: main(.sidebar), in: scene))
        XCTAssertFalse(registry.route(shared, repeating: false, focus: main(.other), in: scene))
        XCTAssertTrue(registry.route(free, repeating: false, focus: main(.sidebar), in: scene))
        XCTAssertEqual(registry.invoke(CommandInvocation(id: task, arguments: 1), in: scene), .performed())
        XCTAssertEqual(calls, [note, task, task])

        registry.unregister(owner: owner)
        XCTAssertFalse(registry.route(shared, repeating: false, focus: main(.sidebar), in: scene))
        registry.unregister(owner: tasks)
        XCTAssertTrue(try registry.register(later, owner: tasks).isEmpty)
        XCTAssertTrue(registry.route(shared, repeating: false, focus: main(.sidebar), in: scene))
        XCTAssertEqual(calls, [note, task, task, task])
    }

    func testContributionsShareAStrokeInDisjointPlaces() throws {
        let registry = CommandRegistry()
        let task = CommandID(rawValue: "example.tasks.open")
        let key = KeyStroke(.up)
        var calls: [CommandID] = []
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [command(note) { calls.append(self.note) }], bindings: [integerBinding(key, sidebar, note)]
        ), owner: owner).isEmpty)
        // The scopes overlap in the sidebar, but this command doesn't run in the main window.
        let both = KeyScope(scenes: [.mainWindow, .settingsWindow], surfaces: [.sidebar, .other])
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [command(task, scene: .settingsWindow) { calls.append(task) }], bindings: [integerBinding(key, both, task)]
        ), owner: CommandOwner(namespace: "example.tasks")).isEmpty)
        XCTAssertTrue(registry.route(key, repeating: false, focus: main(.sidebar), in: CommandScene(.mainWindow)))
        XCTAssertTrue(registry.route(key, repeating: false, focus: settingsFocus, in: CommandScene(.settingsWindow)))
        XCTAssertEqual(calls, [note, task])
    }

    func testApplicationCommandRunsInEveryWindowAndReceivesItsKind() throws {
        let registry = CommandRegistry()
        let window = CommandID(rawValue: "example.notes.window")
        var kinds: [CommandSceneKind] = []
        let everywhere = RegisteredCommand(CommandDefinition<Int>(id: note, title: "Everywhere", scene: .application) { _, context in
            kinds.append(context.scene.kind)
            return .performed()
        })
        XCTAssertTrue(try registry.register(CommandContribution(commands: [everywhere, integerCommand(window)]), owner: owner).isEmpty)
        for kind in [CommandSceneKind.mainWindow, .settingsWindow] {
            XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: 1), in: CommandScene(kind)), .performed())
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
            XCTAssertEqual(($0 as? CommandRegistrationFailure)?.error, .invalidScope(self.note))
        }
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [integerCommand(note)], bindings: [integerBinding(key, both, note)]
        ), owner: owner).isEmpty)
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

    func testKeyStrokesAreReadFromTheirNames() {
        for (name, stroke) in [("cmd-shift-r", KeyStroke(.character("r"), modifiers: [.command, .shift])),
                               ("shift-cmd-R", KeyStroke(.character("r"), modifiers: [.command, .shift])),
                               ("ctrl-option-page-up", KeyStroke(.pageUp, modifiers: [.control, .option])),
                               ("cmd--", KeyStroke(.character("-"), modifiers: .command)),
                               ("-", KeyStroke(.character("-"))), ("space", KeyStroke(.character(" "))),
                               ("escape", KeyStroke(.escape)), ("й", KeyStroke(.character("й")))] {
            XCTAssertEqual(KeyStroke(name: name), stroke, name)
            XCTAssertEqual(KeyStroke(name: stroke.name), stroke, name)
        }
        for name in ["", "cmd", "cmd-", "command-r", "rr", "\n"] { XCTAssertNil(KeyStroke(name: name), name) }
    }

    func testKeyStrokeNamesHaveOneOrderOfModifiers() {
        for name in ["cmd-option-shift-ctrl-r", "ctrl-shift-option-cmd-r", "shift-cmd-ctrl-option-r"] {
            XCTAssertEqual(KeyStroke(name: name)?.name, "cmd-option-shift-ctrl-r", name)
        }
        XCTAssertEqual(KeyStroke(name: "shift-cmd-r")?.name, "cmd-shift-r")
    }

    func testRegistrationFailureSaysWhichPartIsWrong() throws {
        let registry = CommandRegistry()
        let commands = [integerCommand(note), integerCommand(note)]
        XCTAssertThrowsError(try registry.register(CommandContribution(commands: commands), owner: owner)) {
            XCTAssertEqual($0 as? CommandRegistrationFailure,
                           CommandRegistrationFailure(error: .duplicateCommand(note), part: .command(1)))
        }
        let reserved = KeyStroke(.tab)
        XCTAssertThrowsError(try registry.register(CommandContribution(commands: [integerCommand(note)], bindings: [
            integerBinding(KeyStroke(.up), sidebar, note), integerBinding(reserved, sidebar, note)
        ]), owner: owner)) {
            XCTAssertEqual($0 as? CommandRegistrationFailure,
                           CommandRegistrationFailure(error: .reservedStroke(reserved), part: .binding(1)))
        }
    }

    func testConvertedArgumentsReachTheCommandFromAKeyAndAnInvoker() throws {
        let registry = CommandRegistry()
        var opened: [OpenNote] = []
        let command = RegisteredCommand(CommandDefinition<OpenNote>(
            id: note, title: "Open Note", scene: .mainWindow,
            validate: { $0.selection >= 0 ? nil : "“selection” is negative." }
        ) { arguments, _ in
            opened.append(arguments)
            return .performed()
        })
        func arguments(_ id: UUID, _ selection: Int64) -> JSON {
            .object(["id": .string(id.uuidString), "selection": .integer(selection)])
        }
        func contribution(_ arguments: JSON) -> CommandContribution {
            CommandContribution(commands: [command], bindings: [
                KeyBinding(KeyStroke(.up), scope: sidebar, command: note, converting: arguments)
            ])
        }
        let first = UUID(), second = UUID()
        XCTAssertThrowsError(try registry.register(contribution(arguments(first, -1)), owner: owner)) {
            XCTAssertEqual($0 as? CommandRegistrationFailure, CommandRegistrationFailure(
                error: .wrongBindingArguments(self.note, "“selection” is negative."), part: .binding(0)
            ))
        }
        XCTAssertTrue(try registry.register(contribution(arguments(first, 1)), owner: owner).isEmpty)
        let scene = CommandScene(.mainWindow)
        XCTAssertTrue(registry.route(KeyStroke(.up), repeating: false, focus: main(.sidebar), in: scene))
        let invoker = try XCTUnwrap(registry.invoker(for: owner, in: scene))
        func invoke(_ arguments: JSON) -> CommandStart { invoker.invoke(note, converting: arguments, conversation: .shown) }
        XCTAssertEqual(invoke(arguments(second, 2)), .performed())
        XCTAssertEqual(invoke(.object([:])), .invalidArguments("“id” is missing."))
        XCTAssertEqual(invoke(arguments(second, -1)), .invalidArguments("“selection” is negative."))
        XCTAssertEqual(opened, [OpenNote(id: first, selection: 1), OpenNote(id: second, selection: 2)])
    }

    func testBuiltInCommandsAreListedInTheOrderOfTheirIDs() throws {
        let registry = CommandRegistry()
        let ids = ["quetzal.c", "quetzal.a.b", "quetzal.b", "quetzal.d", "quetzal.a.a"].map(CommandID.init)
        XCTAssertTrue(try registry.register(CommandContribution(commands: [integerCommand(note)]), owner: owner).isEmpty)
        try registry.registerBuiltIns(CommandContribution(commands: ids.map(integerCommand)))
        XCTAssertEqual(registry.builtInCommands.map(\.id.rawValue),
                       ["quetzal.a.a", "quetzal.a.b", "quetzal.b", "quetzal.c", "quetzal.d"])
    }

    func testComposerEscapeIsConsumedByAScheduledCommand() throws {
        let focus = CommandID(rawValue: "quetzal.sidebar.focus")
        for (start, isConsumed) in [(CommandStart.scheduled(nil), true), (.performed(.bool(true)), true), (.cancelled, false)] {
            let registry = CommandRegistry()
            try registry.registerBuiltIns(CommandContribution(
                commands: [RegisteredCommand(CommandDefinition<Int>(id: focus, title: "Focus", scene: .mainWindow) { _, _ in start })],
                bindings: [integerBinding(KeyStroke(.escape), KeyScope(scenes: [.mainWindow], surfaces: [.composer]), focus)]
            ))
            XCTAssertEqual(registry.route(KeyStroke(.escape), repeating: false, focus: main(.composer), in: CommandScene(.mainWindow)),
                           isConsumed, "\(start)")
        }
    }

    func testInvocationsActOnTheShownOrTheCapturedConversation() async throws {
        let registry = CommandRegistry()
        let window = CommandID(rawValue: "example.notes.window"), anywhere = CommandID(rawValue: "example.notes.anywhere")
        let shown = ChatSession(namer: .fallbackOnly), captured = ChatSession(namer: .fallbackOnly)
        var sessions: [ChatSession?] = []
        func command(_ id: CommandID, scene: CommandSceneKind = .application, needsConversation: Bool) -> RegisteredCommand {
            RegisteredCommand(CommandDefinition<NoArguments>(
                id: id, title: "Example", scene: scene, needsConversation: needsConversation
            ) { _, context in
                sessions.append(context.conversation?.session)
                return .performed()
            })
        }
        XCTAssertTrue(try registry.register(CommandContribution(commands: [
            command(note, needsConversation: true), command(anywhere, needsConversation: false),
            command(window, scene: .settingsWindow, needsConversation: false)
        ]), owner: owner).isEmpty)
        let scene = CommandScene(.mainWindow) { CommandConversation(shown) }
        let invoker = try XCTUnwrap(registry.invoker(for: owner, in: scene))
        func invoke(_ id: CommandID, _ conversation: ConversationSource, _ arguments: JSON = .object([:])) -> CommandStart {
            invoker.invoke(id, converting: arguments, conversation: conversation)
        }
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: NoArguments()), in: scene), .performed())
        XCTAssertEqual(invoke(note, .shown), .performed())
        let conversation = CommandConversation(captured)
        XCTAssertEqual(invoke(note, .captured(conversation)), .performed())
        XCTAssertEqual(sessions.map { $0 === shown }, [true, true, false])
        XCTAssertTrue(sessions[2] === captured)

        // Captured without a conversation, so the one shown now isn't used.
        XCTAssertEqual(invoke(note, .captured(nil)), .unavailable(.noConversation))
        XCTAssertEqual(registry.invoke(CommandInvocation(id: note, arguments: NoArguments()), in: CommandScene(.mainWindow)),
                       .unavailable(.noConversation))
        XCTAssertEqual(invoke(anywhere, .captured(nil)), .performed())
        XCTAssertNil(try XCTUnwrap(sessions.last))

        // A closed conversation comes before anything else that is wrong.
        await captured.close()
        XCTAssertFalse(conversation.isLive)
        for id in [note, anywhere, window, CommandID(rawValue: "example.notes.nothing")] {
            XCTAssertEqual(invoke(id, .captured(conversation), .array([])), .unavailable(.staleConversation), id.rawValue)
        }
        XCTAssertEqual(registry.invoke(CommandInvocation(id: anywhere, arguments: 1), in: scene, conversation: .captured(conversation)),
                       .unavailable(.staleConversation))
        scene.invalidate()
        XCTAssertNil(scene.conversation)
        XCTAssertEqual(invoke(note, .captured(conversation)), .unavailable(.staleScene))
        XCTAssertEqual(sessions.count, 4)
    }

    private let settingsFocus = KeyFocus(context: KeyContext(scene: .settingsWindow, surface: .other))

    private func main(_ surface: KeySurface) -> KeyFocus {
        KeyFocus(context: KeyContext(scene: .mainWindow, surface: surface, phase: .setup))
    }

    private func integerCommand(_ id: CommandID) -> RegisteredCommand { command(id) {} }

    private func command(_ id: CommandID, scene: CommandSceneKind = .mainWindow, perform: @escaping () -> Void) -> RegisteredCommand {
        RegisteredCommand(CommandDefinition<Int>(id: id, title: "Example", scene: scene) { _, _ in
            perform()
            return .performed()
        })
    }

    private func integerBinding(_ key: KeyStroke, _ scope: KeyScope, _ id: CommandID) -> KeyBinding {
        KeyBinding(key, scope: scope, command: id) { _ in 1 }
    }
}
