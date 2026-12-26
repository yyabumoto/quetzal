import Observation
import Sparkle
import XCTest
@testable import Quetzal

@MainActor
final class AppUpdatesTests: XCTestCase {
    func testThisBuildNeverChecks() {
        let updates = AppUpdates.forThisBuild()
        updates.start()
        updates.check()
        XCTAssertFalse(updates.isAvailable)
        XCTAssertFalse(updates.canCheck)
        XCTAssertFalse(updates.checksAutomatically)
    }

    func testAppHostingTestsHasNoUpdater() {
        XCTAssertFalse(AppDelegate().updates.isAvailable)
    }

    func testCanCheckFollowsTheUpdater() throws {
        let updater = try makeUpdater()
        let updates = AppUpdates(updater: updater)
        XCTAssertTrue(updates.isAvailable)
        XCTAssertFalse(updates.canCheck)
        // The updater isn't started, because that would contact the feed.
        updater.setValue(true, forKey: "canCheckForUpdates")
        XCTAssertTrue(updates.canCheck)
        updater.setValue(false, forKey: "canCheckForUpdates")
        XCTAssertFalse(updates.canCheck)
    }

    /// Sparkle's permission request changes the setting this way.
    func testSettingFollowsTheUpdater() throws {
        let updater = try makeUpdater()
        let updates = AppUpdates(updater: updater)
        XCTAssertFalse(updates.checksAutomatically)
        let changed = expectation(description: "The view that shows the setting is updated")
        withObservationTracking { _ = updates.checksAutomatically } onChange: { changed.fulfill() }
        updater.automaticallyChecksForUpdates = true
        XCTAssertTrue(updates.checksAutomatically)
        wait(for: [changed], timeout: 1)
    }

    func testChangingTheSettingChangesTheUpdater() throws {
        let updater = try makeUpdater()
        let updates = AppUpdates(updater: updater)
        updates.checksAutomatically = true
        XCTAssertTrue(updater.automaticallyChecksForUpdates)
        XCTAssertTrue(updates.checksAutomatically)
        updates.checksAutomatically = false
        XCTAssertFalse(updater.automaticallyChecksForUpdates)
        XCTAssertFalse(updates.checksAutomatically)
    }

    func testFixtureKeepsTheSettingInMemory() {
        let saved = UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool
        let updates = AppUpdates(fixtureChecksAutomatically: true)
        XCTAssertTrue(updates.isAvailable)
        XCTAssertTrue(updates.canCheck)
        XCTAssertTrue(updates.checksAutomatically)
        updates.checksAutomatically = false
        XCTAssertFalse(updates.checksAutomatically)
        XCTAssertTrue(AppUpdates(fixtureChecksAutomatically: true).checksAutomatically)
        XCTAssertEqual(UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool, saved)
    }

    /// Installed copies reject updates signed with another key. See design/updates.md before changing it.
    func testPublicKeyIsUnchanged() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
                       "waew8ihpH5NM32n79q9Mr7hz59XSpDRWzeyILlIaOuA=")
    }

    func testFeedSettings() {
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
                       "https://github.com/yyabumoto/quetzal/releases/latest/download/appcast.xml")
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool, true)
        // Unset, so that Sparkle asks the user.
        XCTAssertNil(Bundle.main.object(forInfoDictionaryKey: "SUEnableAutomaticChecks"))
    }

    /// An updater for an app of its own, because the updater saves its settings in the defaults of its host.
    private func makeUpdater() throws -> SPUUpdater {
        let identifier = "com.github.yyabumoto.QuetzalTests.\(UUID().uuidString)"
        let app = FileManager.default.temporaryDirectory.appending(path: "\(identifier).app")
        let contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
            try FileManager.default.removeItem(at: app)
        }
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier, "CFBundleVersion": "1"],
                                           format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: app))
        return SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
                          userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: nil)
    }
}
