import Foundation
import XCTest

final class ThirdPartyLicensesTests: XCTestCase {
    private struct PackageResolved: Decodable {
        struct Pin: Decodable {
            struct State: Decodable { let version: String }
            let identity: String
            let state: State
        }
        let pins: [Pin]
    }

    /// Fails after a SwiftTerm update until its license in ThirdPartyLicenses.txt has been checked against the new version.
    func testAppContainsLicenseOfPinnedSwiftTerm() throws {
        let licenses = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "txt"))
        let text = try String(contentsOf: licenses, encoding: .utf8)

        let resolved = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Quetzal.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let pins = try JSONDecoder().decode(PackageResolved.self, from: Data(contentsOf: resolved)).pins
        let version = try XCTUnwrap(pins.first { $0.identity == "swiftterm" }).state.version

        XCTAssertTrue(text.contains("\nSwiftTerm \(version)\n"), "The license isn't the one for SwiftTerm \(version).")
        XCTAssertTrue(text.contains("Miguel de Icaza"))
    }
}
