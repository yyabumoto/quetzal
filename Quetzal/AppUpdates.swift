import Combine
import Observation
import Sparkle
import SwiftUI

/// Checks for new releases with Sparkle, and publishes the state that the menu and Settings show.
@MainActor @Observable
final class AppUpdates {
    /// Whether this build checks for updates at all. Debug builds don't.
    let isAvailable: Bool
    private(set) var canCheck = false
    private var savedChecksAutomatically = false
    @ObservationIgnored private let updater: SPUUpdater?
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: Set<AnyCancellable> = []

    /// Without an updater, nothing is ever checked.
    init(updater: SPUUpdater?) {
        self.updater = updater
        isAvailable = updater != nil
        updater?.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] in self?.canCheck = $0 }.store(in: &observations)
        updater?.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] in self?.savedChecksAutomatically = $0 }.store(in: &observations)
    }

#if DEBUG
    /// Looks like a release build without using Sparkle. The setting is kept in memory only.
    init(fixtureChecksAutomatically: Bool) {
        updater = nil
        isAvailable = true
        canCheck = true
        savedChecksAutomatically = fixtureChecksAutomatically
    }
#endif

    /// Debug builds get no updater, because their build number is 1 and every release would look newer.
    static func forThisBuild() -> AppUpdates {
#if DEBUG
        return AppUpdates(updater: nil)
#else
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        let updates = AppUpdates(updater: controller.updater)
        updates.controller = controller
        return updates
#endif
    }

    /// Sparkle saves this setting. Setting it without an updater changes only this object.
    var checksAutomatically: Bool {
        get { savedChecksAutomatically }
        set {
            if let updater {
                updater.automaticallyChecksForUpdates = newValue
            } else {
                savedChecksAutomatically = newValue
            }
        }
    }

    /// Why updates can't be checked in this build, as help for the disabled controls. Empty when they can.
    var unavailableHelp: String { isAvailable ? "" : "Debug builds don't check for updates." }

    func start() {
        controller?.startUpdater()
    }

    func check() {
        updater?.checkForUpdates()
    }
}

/// A view of its own, so that the menu item follows the updater's state.
struct CheckForUpdatesButton: View {
    let updates: AppUpdates

    var body: some View {
        Button("Check for Updates…") { updates.check() }
            .disabled(!updates.canCheck)
            .help(help)
    }

    private var help: String {
        guard updates.isAvailable else { return updates.unavailableHelp }
        return updates.canCheck ? "" : "Quetzal can't check for updates right now."
    }
}
