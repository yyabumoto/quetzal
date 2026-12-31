import AppKit

struct PluginAlert: Equatable {
    let title: String
    let message: String

    /// Returns when the user closes the alert. Never call it in a main queue block or a main actor task, because
    /// nothing else on the main queue would run until then.
    func runModal() {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

extension PluginAlert {
    static func loadingFailed(_ plugin: String, _ failure: PluginFailure) -> Self {
        Self(title: "Couldn't load the plugin “\(plugin)”", message: shortened(failure.text))
    }

    static func commandFailed(of plugin: String, _ failure: PluginFailure) -> Self {
        Self(title: "A command of the plugin “\(plugin)” failed", message: shortened(failure.text))
    }

    static func eventFailed(_ event: PluginEvent.Name, of plugin: String, _ failure: PluginFailure) -> Self {
        Self(title: "The plugin “\(plugin)” failed on the event “\(event.rawValue)”", message: shortened(failure.text))
    }

    static func keyLeftOut(_ conflict: PluginKeyConflict) -> Self {
        Self(title: "The plugin “\(conflict.plugin)” can't use a key", message: shortened(conflict.text))
    }

    /// Up to 20 lines and 1,000 characters. An alert grows with its message, and a longer one could put its button
    /// outside the screen.
    private static func shortened(_ message: String) -> String {
        let start = message.prefix(1000)
        let lineEnds = start.indices.filter { start[$0].isNewline }
        let shown = lineEnds.count < 20 ? start : start[..<lineEnds[19]]
        return shown.endIndex == message.endIndex ? message : shown + "…"
    }
}

/// Shows alerts one after another, also when no window is open.
final class PluginAlerts {
    private let present: (PluginAlert) -> Void
    private var waiting: [PluginAlert] = []
    /// An alert is open or about to open.
    private var isBusy = false

    /// present returns when the alert is closed.
    init(present: @escaping (PluginAlert) -> Void) { self.present = present }

    func show(_ alert: PluginAlert) {
        waiting.append(alert)
        schedule()
    }

    /// Leaves an open alert as it is.
    func discardWaiting() { waiting = [] }

    private func schedule() {
        guard !isBusy, !waiting.isEmpty else { return }
        isBusy = true
        // While a timer's action runs a modal loop, the main queue goes on, unlike in a main queue block. The default
        // mode keeps the alert waiting while another modal window or a menu is open.
        let timer = Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated { self.presentNext() }
        }
        RunLoop.main.add(timer, forMode: .default)
    }

    private func presentNext() {
        if !waiting.isEmpty { present(waiting.removeFirst()) }
        isBusy = false
        schedule()
    }
}
