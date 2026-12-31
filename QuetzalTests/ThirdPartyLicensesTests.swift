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

    func testAppContainsLicensesOfPinnedPackages() throws {
        let licenses = try XCTUnwrap(Bundle.main.url(forResource: "ThirdPartyLicenses", withExtension: "txt"))
        let text = try String(contentsOf: licenses, encoding: .utf8)

        let resolved = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Quetzal.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let pins = try JSONDecoder().decode(PackageResolved.self, from: Data(contentsOf: resolved)).pins
        for (identity, name) in [("swiftterm", "SwiftTerm"), ("sparkle", "Sparkle"), ("swift-markdown", "Swift Markdown"),
                                 ("swift-cmark", "swift-cmark")] {
            let version = try XCTUnwrap(pins.first { $0.identity == identity }).state.version
            XCTAssertTrue(text.contains("\n\(name) \(version)\n"), "Missing the license heading for \(name) \(version).")
        }
        let header = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Quetzal/Lua/lua.h"), encoding: .utf8)
        let lua = try ["MAJOR", "MINOR", "RELEASE"].map { part in
            let line = try XCTUnwrap(header.split(separator: "\n").first { $0.hasPrefix("#define LUA_VERSION_\(part)_N") })
            return try XCTUnwrap(line.split(whereSeparator: \.isWhitespace).last)
        }.joined(separator: ".")
        XCTAssertTrue(text.contains("\nLua \(lua)\n"), "Missing the license heading for Lua \(lua).")
        XCTAssertTrue(text.contains("PUC-Rio"), "Missing the license of Lua.")
        // SwiftTerm's author, and the authors of the code that Sparkle contains.
        for author in ["Miguel de Icaza", "Colin Percival", "Yuta Mori", "Orson Peters", "Mark Hamlin"] {
            XCTAssertTrue(text.contains(author), "Missing the license of \(author).")
        }
    }
}
