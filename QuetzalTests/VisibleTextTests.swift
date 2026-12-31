import SwiftUI
import XCTest
@testable import Quetzal

@MainActor
final class VisibleTextTests: XCTestCase {
    /// The parts of the text that are marked as escapes.
    private func marked(_ text: VisibleText) -> [String] {
        text.escapes.map { (text.string as NSString).substring(with: $0) }
    }

    func testBidirectionalControlCharactersShowAsEscapes() {
        let escapes: [Unicode.Scalar: String] = [
            "\u{61C}": #"\u{061C}"#, "\u{200E}": #"\u{200E}"#, "\u{200F}": #"\u{200F}"#, "\u{202A}": #"\u{202A}"#,
            "\u{202B}": #"\u{202B}"#, "\u{202C}": #"\u{202C}"#, "\u{202D}": #"\u{202D}"#, "\u{202E}": #"\u{202E}"#,
            "\u{2066}": #"\u{2066}"#, "\u{2067}": #"\u{2067}"#, "\u{2068}": #"\u{2068}"#, "\u{2069}": #"\u{2069}"#
        ]
        XCTAssertEqual(escapes.count, 12)
        for (scalar, escape) in escapes {
            let text = VisibleText("rm a\(scalar)txt.b")
            XCTAssertEqual(text.string, "rm a\(escape)txt.b")
            XCTAssertEqual(text.escapes, [NSRange(location: 4, length: 8)], escape)
        }
    }

    func testOtherInvisibleCharactersShowAsEscapes() {
        let escapes: [(String, String)] = [
            ("\0", #"\0"#), ("\u{B}", #"\u{0B}"#), ("\u{1B}", #"\u{1B}"#), ("\u{7F}", #"\u{7F}"#), ("\u{9B}", #"\u{009B}"#),
            ("\u{AD}", #"\u{00AD}"#), ("\u{200B}", #"\u{200B}"#), ("\u{2060}", #"\u{2060}"#), ("\u{3164}", #"\u{3164}"#),
            ("\u{F850}", #"\u{F850}"#), ("\u{F862}", #"\u{F862}"#), ("\u{F87F}", #"\u{F87F}"#), ("\u{FEFF}", #"\u{FEFF}"#),
            ("\u{FFFC}", #"\u{FFFC}"#), ("\u{E0061}", #"\u{000E0061}"#)
        ]
        for (character, escape) in escapes {
            let text = VisibleText("a\(character)b")
            XCTAssertEqual(text.string, "a\(escape)b")
            XCTAssertEqual(marked(text), [escape])
        }
        XCTAssertEqual(VisibleText("한\u{F87F}글").string, #"한\u{F87F}글"#)
        XCTAssertEqual(VisibleText("\u{F8FF}").string, "\u{F8FF}", "The Apple logo")
    }

    private func assertStays(_ text: String, line: UInt = #line) {
        let visible = VisibleText(text)
        XCTAssertEqual(Array(visible.string.unicodeScalars), Array(text.unicodeScalars), line: line)
        XCTAssertEqual(visible.escapes, [], line: line)
    }

    func testLineBreaksAndTabsStay() {
        for text in ["\t", "\n", "\r\n", "\r", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}"] { assertStays("a\(text)b") }
        XCTAssertEqual(VisibleText("a\r\u{200B}\nb").string, "a\r\\u{200B}\nb")
    }

    func testOrdinaryTextStays() {
        assertStays("")
        assertStays("שלום עולם, מה שלומך? (abc) 123")
        assertStays("مرحبا بالعالم")
        assertStays("می\u{200C}خواهم")
        assertStays("क्\u{200D}ष")
        assertStays("👩🏽\u{200D}🚀 ❤\u{FE0F}\u{200D}🔥")
        assertStays("1\u{FE0F}\u{20E3} #\u{FE0F}\u{20E3}")
        assertStays("葛\u{E0100}")
        assertStays("é e\u{301} か\u{3099}\u{3000}\u{A0}")
    }

    func testJoinersAndVariationSelectorsShowWhereTextDoesntNeedThem() {
        let texts: [(String, String)] = [
            ("a\u{200D}b", #"a\u{200D}b"#), ("\u{200D}é", #"\u{200D}é"#), ("a\u{FE0F}", #"a\u{FE0F}"#),
            ("é\u{200C}\u{200C}", "é\u{200C}" + #"\u{200C}"#), ("😀\u{FE0F}\u{FE01}", "😀\u{FE0F}" + #"\u{FE01}"#),
            ("é\u{202E}\u{200D}", #"é\u{202E}\u{200D}"#)
        ]
        for (text, expected) in texts {
            XCTAssertEqual(Array(VisibleText(text).string.unicodeScalars), Array(expected.unicodeScalars), expected)
        }
    }

    func testOnlyRealCharactersAreMarked() {
        assertStays(#"\u{202E}"#)
        let text = VisibleText("😀" + #"\u{202E}"# + "\u{202E}\0x\u{200B}")
        XCTAssertEqual(text.string, "😀" + #"\u{202E}\u{202E}\0x\u{200B}"#)
        XCTAssertEqual(text.escapes, [NSRange(location: 10, length: 10), NSRange(location: 21, length: 8)])
    }

    func testMarksAreBackgrounds() {
        let text = VisibleText("a\u{202E}b"), attributed = text.attributed([.foregroundColor: NSColor.labelColor])
        XCTAssertEqual(attributed.string, #"a\u{202E}b"#)
        var colored = NSRange()
        XCTAssertEqual(attributed.attribute(.foregroundColor, at: 0, longestEffectiveRange: &colored,
                                            in: NSRange(location: 0, length: 10)) as? NSColor, .labelColor)
        XCTAssertEqual(colored, NSRange(location: 0, length: 10))
        var marks: [NSRange] = []
        attributed.enumerateAttribute(.backgroundColor, in: NSRange(location: 0, length: 10)) { color, range, _ in
            guard let color else { return }
            XCTAssertEqual(color as? NSColor, .systemFill)
            marks.append(range)
        }
        XCTAssertEqual(marks, text.escapes)
        // What Text gets.
        let converted = AttributedString(attributed)
        let runs = converted.runs.filter { $0.appKit.backgroundColor != nil }
        XCTAssertEqual(runs.map { String(converted[$0.range].characters) }, [#"\u{202E}"#])
    }
}
