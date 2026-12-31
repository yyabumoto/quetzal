import XCTest
@testable import Quetzal

@MainActor
final class PluginAlertsTests: XCTestCase {
    private var presented: [String] = []

    func testAlertsAppearOneAfterAnotherInTheirOrder() async throws {
        var open = 0
        let alerts = PluginAlerts { alert in
            XCTAssertEqual(open, 0, "\(alert.title) opened over another alert.")
            open += 1
            self.presented.append(alert.title)
            self.runModalLoop(for: 0.05)
            open -= 1
        }
        alerts.show(alert("first"))
        alerts.show(alert("second"))
        XCTAssertEqual(presented, [], "An alert has to open after show returns.")
        try await waitUntil { self.presented.count == 2 && open == 0 }
        XCTAssertEqual(presented, ["first", "second"])
    }

    func testMainQueueAndMainActorGoOnWhileAnAlertIsOpen() async throws {
        var blockRan = false, taskRan = false, ranWhileOpen: Bool?
        let alerts = PluginAlerts { _ in
            DispatchQueue.global().async {
                DispatchQueue.main.async { MainActor.assumeIsolated { blockRan = true } }
            }
            Task {
                try? await Task.sleep(for: .milliseconds(10))
                taskRan = true
            }
            self.runModalLoop(for: 5) { blockRan && taskRan }
            ranWhileOpen = blockRan && taskRan
        }
        alerts.show(alert("first"))
        try await waitUntil { ranWhileOpen != nil }
        XCTAssertEqual(ranWhileOpen, true)
    }

    func testAnAlertRequestedWhileAnotherIsOpenWaitsForIt() async throws {
        var alerts: PluginAlerts!
        alerts = PluginAlerts { alert in
            self.presented.append(alert.title)
            guard alert.title == "first" else { return }
            alerts.show(self.alert("second"))
            self.runModalLoop(for: 0.1)
            XCTAssertEqual(self.presented, ["first"])
        }
        alerts.show(alert("first"))
        try await waitUntil { self.presented.count == 2 }
        XCTAssertEqual(presented, ["first", "second"])
    }

    func testAnAlertWaitsForAnotherModalLoop() async throws {
        let alerts = recording()
        alerts.show(alert("first"))
        runModalLoop(for: 0.1)
        XCTAssertEqual(presented, [])
        try await waitUntil { self.presented == ["first"] }
    }

    func testDiscardedAlertsDontAppear() async throws {
        let alerts = recording()
        alerts.show(alert("first"))
        alerts.show(alert("second"))
        alerts.discardWaiting()
        alerts.show(alert("third"))
        try await waitUntil { !self.presented.isEmpty }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(presented, ["third"])
    }

    private func alert(_ title: String) -> PluginAlert { PluginAlert(title: title, message: "") }

    private func recording() -> PluginAlerts { PluginAlerts { self.presented.append($0.title) } }

    /// Runs the main run loop as an open modal window does, until condition holds or the time has passed.
    private func runModalLoop(for seconds: TimeInterval, until condition: () -> Bool = { false }) {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition(), Date() < deadline {
            RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.01))
        }
    }

    private func waitUntil(line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out. Presented: \(presented)", line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
