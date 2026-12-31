import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Quetzal

@MainActor
final class CommandKeyboardTests: XCTestCase {
    private final class TestWindow: NSWindow {
        var acceptsKeyEvents = true
        var shownSheet: NSWindow?
        override var isKeyWindow: Bool { acceptsKeyEvents }
        override var attachedSheet: NSWindow? { shownSheet }
    }

    private let owner = CommandOwner(namespace: "example.notes")
    private let note = CommandID(rawValue: "example.notes.openNote")

    func testEventUsesItsRegisteredWindowAndLiveResponderAndYieldsToNativeInput() throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        let first = makeWindow()
        let second = makeWindow()
        let unregistered = makeWindow()
        defer {
            first.close()
            second.close()
            unregistered.close()
        }
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        first.contentView?.addSubview(text)
        let firstRegistration = CommandWindowRegistration(keyboard: keyboard, kind: .mainWindow) { responder in
            KeyFocus(context: KeyContext(scene: .mainWindow, surface: responder === text ? .composer : .sidebar, phase: .setup))
        }
        let secondRegistration = CommandWindowRegistration(keyboard: keyboard, kind: .mainWindow) { _ in
            KeyFocus(context: KeyContext(scene: .mainWindow, surface: .sidebar, phase: .setup))
        }
        first.contentView?.addSubview(firstRegistration)
        second.contentView?.addSubview(secondRegistration)
        let firstID = try XCTUnwrap(firstRegistration.scene?.id)
        let secondID = try XCTUnwrap(secondRegistration.scene?.id)
        var sends: [UUID] = []
        var activations: [UUID] = []
        let send = CommandID(rawValue: "quetzal.message.send")
        let activate = CommandID(rawValue: "quetzal.sidebar.activate")
        try registry.registerBuiltIns(CommandContribution(commands: [
            RegisteredCommand(CommandDefinition<Int>(id: send, title: "Send", scene: .mainWindow) { _, context in
                sends.append(context.scene.id)
                return .performed()
            }),
            RegisteredCommand(CommandDefinition<Int>(id: activate, title: "Activate", scene: .mainWindow) { _, context in
                activations.append(context.scene.id)
                return .performed()
            })
        ], bindings: [
            KeyBinding(KeyStroke(.return, modifiers: .command), scope: KeyScope(scenes: [.mainWindow], surfaces: [.composer]),
                       command: send) { _ in 1 },
            KeyBinding(KeyStroke(.return), scope: KeyScope(scenes: [.mainWindow], surfaces: [.sidebar]),
                       command: activate) { _ in 1 }
        ]))
        let firstReturn = try makeReturn(in: first)
        let firstSend = try makeReturn(in: first, flags: .command)
        let secondReturn = try makeReturn(in: second)
        let unknownReturn = try makeReturn(in: unregistered)
        XCTAssertTrue(first.makeFirstResponder(nil))
        XCTAssertFalse(keyboard.consumes(unknownReturn, modalWindow: nil))
        XCTAssertFalse(keyboard.consumes(firstReturn, modalWindow: unregistered))
        XCTAssertTrue(keyboard.consumes(firstReturn, modalWindow: nil))
        XCTAssertFalse(keyboard.consumes(firstSend, modalWindow: nil))
        second.acceptsKeyEvents = false
        XCTAssertFalse(keyboard.consumes(secondReturn, modalWindow: nil))
        second.acceptsKeyEvents = true
        XCTAssertTrue(keyboard.consumes(secondReturn, modalWindow: nil))

        XCTAssertTrue(first.makeFirstResponder(text))
        XCTAssertFalse(keyboard.consumes(firstReturn, modalWindow: nil))
        XCTAssertTrue(keyboard.consumes(firstSend, modalWindow: nil))
        text.setMarkedText("あ", selectedRange: NSRange(location: 1, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(text.hasMarkedText())
        XCTAssertFalse(keyboard.consumes(firstSend, modalWindow: nil))
        text.unmarkText()
        let initialScene = try XCTUnwrap(firstRegistration.scene)
        let invoker = try XCTUnwrap(registry.invoker(for: .builtIn, in: initialScene))
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: first)
        XCTAssertEqual(invoker.invoke(CommandInvocation(id: send, arguments: 1)), .unavailable(.staleScene))
        XCTAssertFalse(keyboard.consumes(firstSend, modalWindow: nil))
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: first)
        XCTAssertNotEqual(firstRegistration.scene?.id, firstID)
        XCTAssertTrue(keyboard.consumes(firstSend, modalWindow: nil))
        let reopenedID = try XCTUnwrap(firstRegistration.scene?.id)
        firstRegistration.removeFromSuperview()
        XCTAssertFalse(keyboard.consumes(firstSend, modalWindow: nil))
        XCTAssertEqual(activations, [firstID, secondID])
        XCTAssertEqual(sends, [firstID, reopenedID])
    }

    func testOnlyContributionKeysRunInAnUnclassifiedTextView() throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        let window = makeWindow()
        defer { window.close() }
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        let registration = CommandWindowRegistration(keyboard: keyboard, kind: .mainWindow) { _ in
            KeyFocus(context: KeyContext(scene: .mainWindow, surface: .other, phase: .setup))
        }
        window.contentView?.addSubview(text)
        window.contentView?.addSubview(registration)
        let builtIn = CommandID(rawValue: "quetzal.sidebar.example")
        let other = KeyScope(scenes: [.mainWindow], surfaces: [.other])
        try registry.registerBuiltIns(CommandContribution(
            commands: [command(builtIn) { _ in }], bindings: [KeyBinding(KeyStroke(.up), scope: other, command: builtIn) { _ in 1 }]
        ))
        XCTAssertTrue(try registry.register(CommandContribution(
            commands: [command(note) { _ in }], bindings: [KeyBinding(KeyStroke(.down), scope: other, command: note) { _ in 1 }]
        ), owner: owner).isEmpty)
        let builtInKey = try makeKey(kVK_UpArrow, in: window)
        let contributionKey = try makeKey(kVK_DownArrow, in: window)

        XCTAssertTrue(window.makeFirstResponder(text))
        XCTAssertFalse(keyboard.consumes(builtInKey, modalWindow: nil))
        XCTAssertTrue(keyboard.consumes(contributionKey, modalWindow: nil))
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(keyboard.consumes(builtInKey, modalWindow: nil))
    }

    func testSheetsAndModalWindowsKeepContributionKeys() throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        let window = makeWindow()
        let sheet = makeWindow()
        defer {
            window.close()
            sheet.close()
        }
        window.contentView?.addSubview(CommandWindowRegistration(keyboard: keyboard, kind: .mainWindow) { _ in
            KeyFocus(context: KeyContext(scene: .mainWindow, surface: .other, phase: .setup))
        })
        XCTAssertTrue(try registry.register(CommandContribution(commands: [command(note) { _ in }], bindings: [
            KeyBinding(KeyStroke(.up), scope: KeyScope(scenes: [.mainWindow]), command: note) { _ in 1 }
        ]), owner: owner).isEmpty)
        let key = try makeKey(kVK_UpArrow, in: window)
        XCTAssertTrue(keyboard.consumes(key, modalWindow: nil))
        XCTAssertFalse(keyboard.consumes(key, modalWindow: sheet))
        window.shownSheet = sheet
        XCTAssertFalse(keyboard.consumes(key, modalWindow: nil))
    }

#if DEBUG
    // MARK: The app's windows

    private enum Place: CaseIterable {
        case sidebar, composer, terminal, mainWithoutFocus, settingsField, settingsWithoutFocus
    }

    /// The app's main and Settings windows, not on screen, so the tests use the app's own focus classification.
    private struct AppWindows {
        let main: TestWindow
        let settings: TestWindow
        let sessions: SessionStore
        let worktreeStart: WorktreeSessionStart
        let repositories: RepositoryList

        @MainActor func close() async {
            for window in [main, settings] {
                window.contentView = nil
                window.close()
            }
            await sessions.closeAll()
        }
    }

    private func showApp(_ keyboard: CommandKeyboard) async throws -> AppWindows {
        let fixture = try XCTUnwrap(UIFixture(arguments: ["--ui-fixture", UIFixture.Scenario.commandInTerminal.rawValue]))
        let session = fixture.makeSession(), worktreeStart = fixture.makeWorktreeStart()
        let repositories = fixture.makeRepositories(), sessions = fixture.makeSessions(), terminals = fixture.makeTerminals()
        _ = await fixture.prepare(session: session, worktreeStart: worktreeStart, repositories: repositories,
                                  sessions: sessions, terminals: terminals)
        let main = makeWindow(size: fixture.windowSize), settings = makeWindow(size: CGSize(width: 440, height: 800))
        main.contentView = NSHostingView(rootView: ContentView(session: session, makeSession: fixture.makeSession,
                                                               worktreeStart: worktreeStart)
            .environment(repositories).environment(sessions).environment(terminals)
            .environment(\.commandKeyboard, keyboard)
            .defaultAppStorage(UIFixture.defaults)
            .frame(width: fixture.windowSize.width, height: fixture.windowSize.height))
        settings.contentView = NSHostingView(rootView: SettingsTabs(plugins: nil)
            .environment(repositories).environment(AppUpdates(fixtureChecksAutomatically: true))
            .environment(\.commandKeyboard, keyboard)
            .defaultAppStorage(UIFixture.defaults))
        let windows = AppWindows(main: main, settings: settings, sessions: sessions, worktreeStart: worktreeStart,
                                 repositories: repositories)

        let worktree = GitWorktree(directory: UIFixture.folder, isPrunable: false)
        let deadline = ContinuousClock.now + .seconds(10)
        while !([main, settings].allSatisfy { views(CommandWindowRegistration.self, in: $0.contentView).first?.scene != nil }
                && terminals.panelTerminal(for: worktree)?.view.window === main
                && target(.sidebar, in: windows) != nil && target(.composer, in: windows) != nil
                && target(.settingsField, in: windows) != nil) {
            guard ContinuousClock.now < deadline else {
                await windows.close()
                throw CodexFailure("Timed out waiting for the app's windows.")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        return windows
    }

    private func views<View: NSView>(_ type: View.Type, in view: NSView?) -> [View] {
        guard let view else { return [] }
        return (view as? View).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private func window(of place: Place, in windows: AppWindows) -> TestWindow {
        place == .settingsField || place == .settingsWithoutFocus ? windows.settings : windows.main
    }

    /// The view to focus for place.
    private func target(_ place: Place, in windows: AppWindows) -> NSView? {
        let content = window(of: place, in: windows).contentView
        switch place {
        case .sidebar: return views(NSOutlineView.self, in: content).first
        case .composer, .settingsField: return views(NSTextField.self, in: content).first(where: \.isEditable)
        case .terminal: return views(QuetzalTerminalView.self, in: content).first
        case .mainWithoutFocus, .settingsWithoutFocus: return nil
        }
    }

    /// Focuses place and returns its window.
    private func focus(_ place: Place, in windows: AppWindows) throws -> TestWindow {
        let window = window(of: place, in: windows)
        XCTAssertTrue(window.makeFirstResponder(target(place, in: windows)), "\(place)")
        let responder = try XCTUnwrap(window.firstResponder)
        switch place {
        case .sidebar: XCTAssertTrue(responder is NSOutlineView, "\(place): \(responder)")
        case .composer, .settingsField:
            XCTAssertEqual((responder as? NSTextView)?.isEditable, true, "\(place): \(responder)")
        case .terminal: XCTAssertTrue(responder is QuetzalTerminalView, "\(place): \(responder)")
        case .mainWithoutFocus, .settingsWithoutFocus: XCTAssertTrue(responder === window, "\(place): \(responder)")
        }
        return window
    }

    private func registerPlainKey(in registry: CommandRegistry, perform: @escaping (CommandSceneKind) -> Void) throws {
        XCTAssertTrue(try registry.register(CommandContribution(commands: [command(note, perform: perform)], bindings: [
            KeyBinding(KeyStroke(.character("j")), scope: KeyScope(scenes: [.mainWindow, .settingsWindow]), command: note) { _ in 1 }
        ]), owner: owner).isEmpty)
    }

    func testOneContributionBindingRunsWhereverTheAppHasFocus() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        var kinds: [CommandSceneKind] = []
        try registerPlainKey(in: registry) { kinds.append($0) }
        let windows = try await showApp(keyboard)
        for place in Place.allCases {
            let window = try focus(place, in: windows)
            XCTAssertTrue(keyboard.consumes(try makeKey(kVK_ANSI_J, "j", in: window), modalWindow: nil), "\(place)")
        }
        XCTAssertEqual(kinds, [.mainWindow, .mainWindow, .mainWindow, .mainWindow, .settingsWindow, .settingsWindow])
        await windows.close()
    }

    func testTheScenesConversationFollowsTheSelection() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        var conversations: [ChatSession?] = []
        XCTAssertTrue(try registry.register(CommandContribution(commands: [
            RegisteredCommand(CommandDefinition<Int>(id: note, title: "Example", scene: .application) { _, context in
                conversations.append(context.conversation?.session)
                return .performed()
            })
        ], bindings: [
            KeyBinding(KeyStroke(.character("j")), scope: KeyScope(scenes: [.mainWindow, .settingsWindow]), command: note) { _ in 1 }
        ]), owner: owner).isEmpty)
        let windows = try await showApp(keyboard)
        let first = try XCTUnwrap(windows.worktreeStart.selectedSession)
        let target = try XCTUnwrap(windows.worktreeStart.target)
        let other = ChatSession(restoring: SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "other",
                                                         worktree: UIFixture.folder.path, name: "Other"),
                                settings: UIFixture.settings, namer: .fallbackOnly, readHistory: { _, _, _ in [] })
        let second = try XCTUnwrap(windows.sessions.adopt(other, in: target.repositoryID,
                                                          repositoryIdentity: target.repository.identity))
        func press(in window: TestWindow, line: UInt = #line) throws {
            XCTAssertTrue(window.makeFirstResponder(nil), line: line)
            XCTAssertTrue(keyboard.consumes(try makeKey(kVK_ANSI_J, "j", in: window), modalWindow: nil), line: line)
        }

        try press(in: windows.main)
        windows.worktreeStart.selectSession(second, in: target)
        try press(in: windows.main)
        try press(in: windows.settings)
        windows.worktreeStart.requestNewSession(in: windows.repositories)
        try press(in: windows.main)
        XCTAssertEqual(conversations.count, 4)
        XCTAssertTrue(conversations[0] === windows.sessions.session(first))
        XCTAssertTrue(conversations[1] === other)
        XCTAssertNil(conversations[2], "Settings shows no conversation.")
        XCTAssertNil(conversations[3], "The setup screen shows no conversation.")
        await windows.close()
    }

    func testContributionBindingRunsInThePluginsTab() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        XCTAssertTrue(try registry.register(CommandContribution(commands: [command(note) { _ in }], bindings: [
            KeyBinding(KeyStroke(.character("j")), scope: KeyScope(scenes: [.settingsWindow], surfaces: [.other]),
                       command: note) { _ in 1 }
        ]), owner: owner).isEmpty)
        let window = makeWindow(size: CGSize(width: 440, height: 520))
        defer {
            window.contentView = nil
            window.close()
        }
        window.contentView = NSHostingView(rootView: SettingsTabs(plugins: nil, tab: .plugins)
            .environment(\.commandKeyboard, keyboard))
        let deadline = ContinuousClock.now + .seconds(10)
        while views(CommandWindowRegistration.self, in: window.contentView).first?.scene == nil {
            guard ContinuousClock.now < deadline else { return XCTFail("The window wasn't registered.") }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(keyboard.consumes(try makeKey(kVK_ANSI_J, "j", in: window), modalWindow: nil))
    }

    func testMarkedTextKeepsContributionKeys() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        try registerPlainKey(in: registry) { _ in }
        let windows = try await showApp(keyboard)
        let prediction = NSAttributedString(string: "tomorrow", attributes: [NSAttributedString.Key("NSTextCompletion"): true])
        for (place, marked, cursor) in [(Place.composer, "に" as Any, 1), (.terminal, "に", 1), (.settingsField, "に", 1),
                                        (.composer, prediction, 0)] {
            let window = try focus(place, in: windows)
            let input = try XCTUnwrap(window.firstResponder as? NSTextInputClient)
            let key = try makeKey(kVK_ANSI_J, "j", in: window)
            input.setMarkedText(marked, selectedRange: NSRange(location: cursor, length: 0),
                                replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(input.hasMarkedText(), "\(marked) in \(place)")
            XCTAssertFalse(keyboard.consumes(key, modalWindow: nil), "\(marked) in \(place)")
            input.unmarkText()
            XCTAssertTrue(keyboard.consumes(key, modalWindow: nil), "\(marked) in \(place)")
        }
        await windows.close()
    }

    func testContributionEscapeRunsInTheTerminalAndNotInTheComposer() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        let scope = KeyScope(scenes: [.mainWindow, .settingsWindow],
                             surfaces: Set(KeySurface.allCases).subtracting([.composer]))
        XCTAssertTrue(try registry.register(CommandContribution(commands: [command(note) { _ in }], bindings: [
            KeyBinding(KeyStroke(.escape), scope: scope, command: note) { _ in 1 }
        ]), owner: owner).isEmpty)
        let windows = try await showApp(keyboard)
        for place in Place.allCases {
            let window = try focus(place, in: windows)
            XCTAssertEqual(keyboard.consumes(try makeKey(kVK_Escape, in: window), modalWindow: nil), place != .composer, "\(place)")
        }
        await windows.close()
    }

    func testFocusedTerminalKeepsBuiltInKeys() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        let builtIn = CommandID(rawValue: "quetzal.sidebar.example")
        try registry.registerBuiltIns(CommandContribution(commands: [command(builtIn) { _ in }], bindings: [
            KeyBinding(KeyStroke(.up), scope: KeyScope(scenes: [.mainWindow], surfaces: [.other, .terminal]),
                       command: builtIn) { _ in 1 }
        ]))
        let windows = try await showApp(keyboard)
        for (place, consumed) in [(Place.sidebar, true), (.terminal, false)] {
            let window = try focus(place, in: windows)
            XCTAssertEqual(keyboard.consumes(try makeKey(kVK_UpArrow, in: window), modalWindow: nil), consumed, "\(place)")
        }
        await windows.close()
    }

    func testAppClassifiesEachFocusedView() async throws {
        let registry = CommandRegistry()
        let keyboard = CommandKeyboard(registry: registry)
        let keys: [(surface: KeySurface, base: KeyStroke.Base, code: Int, places: Set<Place>)] = [
            (.composer, .up, kVK_UpArrow, [.composer]),
            (.terminal, .down, kVK_DownArrow, [.terminal]),
            (.settingsField, .left, kVK_LeftArrow, [.settingsField]),
            (.other, .right, kVK_RightArrow, [.sidebar, .mainWithoutFocus, .settingsWithoutFocus])
        ]
        XCTAssertTrue(try registry.register(CommandContribution(commands: [command(note) { _ in }], bindings: keys.map {
            KeyBinding(KeyStroke($0.base), scope: KeyScope(scenes: [.mainWindow, .settingsWindow], surfaces: [$0.surface]),
                       command: note) { _ in 1 }
        }), owner: owner).isEmpty)
        let windows = try await showApp(keyboard)
        for place in Place.allCases {
            let window = try focus(place, in: windows)
            for key in keys {
                XCTAssertEqual(keyboard.consumes(try makeKey(key.code, in: window), modalWindow: nil), key.places.contains(place),
                               "\(key.surface) key in \(place)")
            }
        }
        await windows.close()
    }
#endif

    private func command(_ id: CommandID, perform: @escaping (CommandSceneKind) -> Void) -> RegisteredCommand {
        RegisteredCommand(CommandDefinition<Int>(id: id, title: "Example", scene: .application) { _, context in
            perform(context.scene.kind)
            return .performed()
        })
    }

    private func makeKey(_ code: Int, _ characters: String = "", in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: characters,
                                     charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code)))
    }

    private func makeWindow(size: CGSize) -> TestWindow {
        let window = makeWindow()
        window.setContentSize(size)
        return window
    }

    private func makeWindow() -> TestWindow {
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 120),
                                styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func makeReturn(in window: NSWindow, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: UInt16(kVK_Return)))
    }
}
