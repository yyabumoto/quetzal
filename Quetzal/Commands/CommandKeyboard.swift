import AppKit
import SwiftUI

extension EnvironmentValues {
    @Entry var commandKeyboard: CommandKeyboard? = nil
    @Entry var commandRegistry: CommandRegistry? = nil
}

/// Routes key-downs for registered windows. The scene adapter supplies its current phase and focused target.
@MainActor
final class CommandKeyboard {
    private let registry: CommandRegistry
    private let windows = NSMapTable<NSWindow, CommandWindowRegistration>.weakToWeakObjects()
    private var monitor: Any?

    init(registry: CommandRegistry) {
        self.registry = registry
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated { self?.consumes(event, modalWindow: NSApp.modalWindow) == true }
            return consumed ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func attach(_ registration: CommandWindowRegistration, to window: NSWindow) {
        windows.object(forKey: window)?.detach()
        windows.setObject(registration, forKey: window)
    }

    func detach(_ registration: CommandWindowRegistration, from window: NSWindow) {
        if windows.object(forKey: window) === registration { windows.removeObject(forKey: window) }
    }

    func consumes(_ event: NSEvent, modalWindow: NSWindow?) -> Bool {
        guard !registry.bindings.isEmpty, modalWindow == nil, let window = event.window, window.isKeyWindow,
              window.sheetParent == nil, window.attachedSheet == nil,
              let registration = windows.object(forKey: window), let scene = registration.scene else { return false }
        let responder = window.firstResponder
        guard let focus = registration.focus(responder),
              let stroke = KeyStroke(event: event) else { return false }

        let input = responder as? NSTextInputClient
        guard input?.hasMarkedText() != true else { return false }
        // Built-in bindings leave the keys to a text responder that the scene adapter didn't classify as one, and the
        // reverse.
        let allowsBuiltIns = focus.context.surface.ownsTextInput == (input != nil)
        return registry.route(stroke, repeating: event.isARepeat, focus: focus, in: scene, allowsBuiltIns: allowsBuiltIns)
    }
}

@MainActor
final class CommandWindowRegistration: NSView {
    private let keyboard: CommandKeyboard
    private let kind: CommandSceneKind
    private weak var registeredWindow: NSWindow?
    private(set) var scene: CommandScene?
    var conversation: () -> CommandConversation?
    var focus: (NSResponder?) -> KeyFocus?

    init(keyboard: CommandKeyboard, kind: CommandSceneKind, conversation: @escaping () -> CommandConversation? = { nil },
         focus: @escaping (NSResponder?) -> KeyFocus?) {
        self.keyboard = keyboard
        self.kind = kind
        self.conversation = conversation
        self.focus = focus
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window !== registeredWindow else { return }
        detach()
        guard let window else { return }
        registeredWindow = window
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: window)
        attachScene(to: window)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        invalidateScene()
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        if scene == nil, let registeredWindow { attachScene(to: registeredWindow) }
    }

    func detach() {
        invalidateScene()
        if let registeredWindow {
            NotificationCenter.default.removeObserver(self, name: nil, object: registeredWindow)
        }
        registeredWindow = nil
    }

    private func attachScene(to window: NSWindow) {
        scene = CommandScene(kind) { [weak self] in self?.conversation() }
        keyboard.attach(self, to: window)
    }

    private func invalidateScene() {
        if let registeredWindow { keyboard.detach(self, from: registeredWindow) }
        scene?.invalidate()
        scene = nil
    }
}

struct CommandWindowAnchor: NSViewRepresentable {
    let keyboard: CommandKeyboard
    let kind: CommandSceneKind
    /// The conversation that the window shows. nil when it shows none.
    var conversation: () -> CommandConversation? = { nil }
    let focus: (NSResponder?) -> KeyFocus?

    func makeNSView(context: Context) -> CommandWindowRegistration {
        CommandWindowRegistration(keyboard: keyboard, kind: kind, conversation: conversation, focus: focus)
    }

    func updateNSView(_ view: CommandWindowRegistration, context: Context) {
        view.conversation = conversation
        view.focus = focus
    }

    static func dismantleNSView(_ view: CommandWindowRegistration, coordinator: ()) {
        view.detach()
    }
}
