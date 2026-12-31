import AppKit
import SwiftUI

/// Text with its invisible control characters written as escapes, such as \u{202E}, so that they show and can't reorder it.
nonisolated struct VisibleText: Equatable, Sendable {
    let string: String
    /// Where string has an escape, in UTF-16 units. Adjacent escapes are one range.
    let escapes: [NSRange]

    init(_ text: String) {
        var string = "", escapes: [NSRange] = [], location = 0
        var previous: Unicode.Scalar?
        let scalars = text.unicodeScalars
        for index in scalars.indices {
            let scalar = scalars[index]
            guard scalar.isHidden(after: previous, before: { scalars[scalars.index(after: index)...].first }) else {
                string.unicodeScalars.append(scalar)
                location += scalar.utf16.count
                previous = scalar
                continue
            }
            let escape = scalar.escaped(asASCII: true), length = escape.utf16.count
            string += escape
            if let last = escapes.last, last.upperBound == location {
                escapes[escapes.count - 1].length += length
            } else {
                escapes.append(NSRange(location: location, length: length))
            }
            location += length
            previous = nil
        }
        self.string = string
        self.escapes = escapes
    }

    /// The escapes have a background, which tells them from text that reads the same.
    func attributed(_ attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        // Appending a piece per escape takes seconds for a megabyte of them.
        let result = NSMutableAttributedString(string: string, attributes: attributes)
        for range in escapes { result.addAttribute(.backgroundColor, value: NSColor.systemFill, range: range) }
        return result
    }
}

extension Text {
    init(_ text: VisibleText) { self.init(AttributedString(text.attributed())) }
}

private extension Unicode.Scalar {
    /// previous is nil at the start of the text and after an escape.
    nonisolated func isHidden(after previous: Unicode.Scalar?, before next: () -> Unicode.Scalar?) -> Bool {
        switch self {
        case " "..."~", "\t", "\n", "\r", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}": return false
        // Can draw nothing although Unicode doesn't list them as ignorable. Apple uses the private ones to convert encodings.
        case "\u{FFF9}"..."\u{FFFC}", "\u{F850}"..."\u{F87F}": return true
        default: break
        }
        guard properties.generalCategory == .control || properties.isDefaultIgnorableCodePoint else { return false }
        guard properties.isJoinControl || properties.isVariationSelector else { return true }
        // A keycap emoji, such as 1️⃣.
        if self == "\u{FE0F}", next() == "\u{20E3}" { return false }
        // Emoji and languages such as Persian need them after a character outside ASCII, but only one at a time.
        guard let previous, !previous.isASCII else { return true }
        return properties.isVariationSelector ? previous.properties.isDefaultIgnorableCodePoint : previous.properties.isJoinControl
    }
}
