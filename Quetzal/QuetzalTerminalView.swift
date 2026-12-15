import AppKit
import SwiftTerm

/// SwiftTerm's terminal with Quetzal's appearance, input settings, and accessibility.
final class QuetzalTerminalView: TerminalView {
    init() {
        var options = TerminalOptions.default
        options.cursorStyle = .steadyBlock
        options.scrollback = 10_000
        super.init(frame: .zero, font: .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular),
                   options: options)
        // With Option as Meta, Option-¥ on a JIS keyboard can't type a backslash.
        optionAsMetaKey = false
        resolveColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var size: TerminalSize {
        let terminal = getTerminal()
        let cell = cellSizeInPixels(source: terminal) ?? (width: 0, height: 0)
        return TerminalSize(columns: terminal.cols, rows: terminal.rows,
                            pixelWidth: cell.width * terminal.cols, pixelHeight: cell.height * terminal.rows)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        resolveColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resolveColors()
    }

    /// Sets the system text colors as they look in this view's appearance. SwiftTerm draws the cursor in a layer where
    /// a dynamic color would follow the app's appearance, and keeps the colors it converts for the terminal.
    private func resolveColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            nativeForegroundColor = NSColor(cgColor: NSColor.textColor.cgColor) ?? .textColor
            nativeBackgroundColor = NSColor(cgColor: NSColor.textBackgroundColor.cgColor) ?? .textBackgroundColor
        }
        // Redraws the cursor, which SwiftTerm doesn't do when the colors change.
        let terminal = getTerminal()
        cursorStyleChanged(source: terminal, newStyle: terminal.options.cursorStyle)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Terminal" }
    override func accessibilityValue() -> Any? { visibleText }

    /// The visible lines without the blanks at their ends and the empty lines below the last one.
    var visibleText: String {
        let terminal = getTerminal()
        var lines = (0..<terminal.rows).map { row in
            let line = terminal.getLine(row: row)?.translateToString(trimRight: true, skipNullCellsFollowingWide: true) {
                // A cell nothing was written to.
                let character = terminal.getCharacter(for: $0)
                return character == "\0" ? " " : character
            } ?? ""
            return String(line.reversed().drop { $0 == " " }.reversed())
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}
