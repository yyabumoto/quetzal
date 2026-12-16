import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Quetzal

@MainActor
final class CommandKeyboardTests: XCTestCase {
    private final class TestWindow: NSWindow {
        var acceptsKeyEvents = true
        override var isKeyWindow: Bool { acceptsKeyEvents }
    }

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
                sends.append(context.sceneID)
                return .performed
            }),
            RegisteredCommand(CommandDefinition<Int>(id: activate, title: "Activate", scene: .mainWindow) { _, context in
                activations.append(context.sceneID)
                return .performed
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
