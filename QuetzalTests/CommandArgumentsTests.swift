import XCTest
@testable import Quetzal

@MainActor
final class CommandArgumentsTests: XCTestCase {
    private nonisolated struct Item: Codable, Equatable {
        var tags: [String]
        var note: String?
    }

    private nonisolated enum Side: String, Codable { case left, right }

    private nonisolated struct Example: Codable, Equatable {
        var id = UUID()
        var count = 1
        var small: UInt8?
        var ratio: Double?
        var isOn: Bool?
        var side: Side?
        var items: [Item] = []
        var grid: [[Int]]?
        var sizes: [String: Int]?
    }

    private let id = UUID()

    /// The arguments of an Example with only what it needs, and fields.
    private func table(_ fields: [String: JSON] = [:]) -> JSON {
        .object(["id": .string(id.uuidString), "count": .integer(1), "items": .array([])].merging(fields) { $1 })
    }

    private func reason(_ json: JSON) -> String? {
        do {
            _ = try CommandArguments.decode(Example.self, from: json)
            return nil
        } catch {
            return error.reason
        }
    }

    func testArgumentsRoundTrip() throws {
        let full = Example(count: .max, small: 255, ratio: 0.5, isOn: false, side: .right,
                           items: [Item(tags: [], note: "é\0"), Item(tags: ["a"])], grid: [[], [1, 2]], sizes: ["1": 1])
        for example in [Example(), full] {
            XCTAssertEqual(try CommandArguments.decode(Example.self, from: CommandArguments.encode(example)), example)
        }
        XCTAssertEqual(try CommandArguments.encode(NoArguments()), .object([:]))
        XCTAssertEqual(try CommandArguments.decode(NoArguments.self, from: .object([:])), NoArguments())
    }

    func testAnEmptyTableIsAnEmptyListWhereAListIsExpected() throws {
        let empty: JSON = .object([:])
        let example = try CommandArguments.decode(Example.self, from: table([
            "items": .array([.object(["tags": empty])]), "grid": .array([empty, .array([.integer(1)]), empty]), "sizes": empty
        ]))
        XCTAssertEqual(example, Example(id: id, items: [Item(tags: [])], grid: [[], [1], []], sizes: [:]))
        XCTAssertEqual(try CommandArguments.decode(Example.self, from: table(["items": empty])).items, [])
        XCTAssertEqual(reason(table(["count": empty]))?.hasPrefix("“count”: "), true)
    }

    func testAWholeNumberFitsAnIntegerAndAnIntegerANumber() throws {
        let example = try CommandArguments.decode(Example.self, from: table(["count": .number(2), "ratio": .integer(3)]))
        XCTAssertEqual(example, Example(id: id, count: 2, ratio: 3))
    }

    func testArgumentsAreATableWithNamedFields() {
        for json: JSON in [.array([.integer(1)]), .null, .string("text")] {
            XCTAssertEqual(reason(json), "The arguments must be a table with named fields.")
        }
    }

    func testUnknownFieldsAreNamed() {
        XCTAssertEqual(reason(table(["raito": .number(0.5)])), "There is no argument “raito”.")
        XCTAssertEqual(reason(table(["items": .array([
            .object(["tags": .array([])]), .object(["tags": .array([]), "nota": .string("text")])
        ])])), "There is no argument “items[2].nota”.")
        XCTAssertThrowsError(try CommandArguments.decode(NoArguments.self, from: .object(["text": .string("")]))) {
            XCTAssertEqual($0 as? CommandArgumentError, CommandArgumentError(reason: "There is no argument “text”."))
        }
    }

    func testMissingAndMistypedFieldsAreNamed() {
        XCTAssertEqual(reason(.object(["id": .string(id.uuidString), "items": .array([])])), "“count” is missing.")
        XCTAssertEqual(reason(table(["items": .array([.object([:])])])), "“items[1].tags” is missing.")
        XCTAssertEqual(reason(table(["count": .bool(true)])), "“count”: Expected to decode Int but found bool instead.")
        // A key of a table can look like a position.
        XCTAssertEqual(reason(table(["sizes": .object(["1": .string("a")])]))?.hasPrefix("“sizes.1”: "), true)
        XCTAssertEqual(reason(table(["id": .string("a")]))?.hasPrefix("“id”: "), true)
        XCTAssertEqual(reason(table(["side": .string("up")]))?.hasPrefix("“side”: "), true)
    }

    func testNumbersThatDontFitAreNamed() {
        for (fields, name, number) in [
            (["count": .number(1.5), "ratio": .number(2.5)], "count", "1.5"),
            (["small": .integer(300)], "small", "300"),
            (["small": .integer(-1), "ratio": .number(0.5)], "small", "-1"),
            (["grid": .array([.array([.integer(1), .number(0.5)])])], "grid[1][2]", "0.5"),
            // The number in the reason is the one of the named field, also when another one doesn't fit either.
            (["count": .number(1.5), "small": .integer(300)], "small", "300")
        ] as [([String: JSON], String, String)] {
            XCTAssertEqual(reason(table(fields)), "“\(name)”: Number \(number) is not representable in Swift.")
        }
    }
}
