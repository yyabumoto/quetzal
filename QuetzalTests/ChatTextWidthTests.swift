import AppKit
import SwiftUI
import XCTest
@testable import Quetzal

@MainActor
final class ChatTextWidthTests: XCTestCase {
    private let suite = UUID().uuidString
    private lazy var store = UserDefaults(suiteName: suite)!
    private var window: NSWindow?

    override func tearDown() async throws {
        window?.contentView = nil
        window = nil
        store.removePersistentDomain(forName: suite)
    }

    private func setting() -> AppStorage<ChatTextWidth> {
        AppStorage(wrappedValue: .normal, ChatTextWidth.key, store: store)
    }

    func testMaxWidths() {
        XCTAssertEqual(ChatTextWidth.allCases.map(\.maxWidth), [640, 800, 1040, .infinity])
    }

    func testChosenWidthIsSaved() {
        XCTAssertEqual(ChatTextWidth.key, "ChatTextWidth")
        for (width, saved) in [(ChatTextWidth.narrow, "narrow"), (.normal, "normal"), (.wide, "wide"), (.full, "full")] {
            setting().wrappedValue = width
            XCTAssertEqual(store.string(forKey: "ChatTextWidth"), saved)
            XCTAssertEqual(setting().wrappedValue, width)
        }
    }

    func testMissingAndUnknownValuesMeanNormal() {
        XCTAssertEqual(setting().wrappedValue, .normal)
        store.set("huge", forKey: ChatTextWidth.key)
        XCTAssertEqual(setting().wrappedValue, .normal)
        store.set(3, forKey: ChatTextWidth.key)
        XCTAssertEqual(setting().wrappedValue, .normal)
    }

    private func segmentedControl(in view: NSView?) -> NSSegmentedControl? {
        guard let view else { return nil }
        if let control = view as? NSSegmentedControl { return control }
        return view.subviews.lazy.compactMap { self.segmentedControl(in: $0) }.first
    }

    func testPickerShowsAndSavesTheWidth() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Form { AppearanceSettingsSection() }.formStyle(.grouped)
            .frame(width: 440, height: 200).defaultAppStorage(store))
        self.window = window
        try await Task.sleep(for: .milliseconds(250))
        let control = try XCTUnwrap(segmentedControl(in: window.contentView))
        XCTAssertEqual((0..<control.segmentCount).map { control.label(forSegment: $0) }, ["Narrow", "Normal", "Wide", "Full"])
        XCTAssertEqual(control.selectedSegment, 1)

        control.selectedSegment = 2
        XCTAssertTrue(control.sendAction(control.action, to: control.target))
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(store.string(forKey: ChatTextWidth.key), "wide")
        XCTAssertEqual(control.selectedSegment, 2)
    }
}
