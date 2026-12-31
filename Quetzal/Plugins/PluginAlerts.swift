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
