import AppKit
import SwiftUI

/// The first pending tool approval. Stays above the composer.
struct ToolApprovalCard: View {
    let snapshot: ApprovalSnapshot
    /// How many more approvals wait.
    let waiting: Int
    let isAnswering: Bool
    let onAnswer: (_ allow: Bool) -> Void
    @State private var isReady = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            card(shrinks: true)
            // Puts the buttons after the content, so that they aren't all that is in view.
            ScrollView { card(shrinks: false) }
        }
        // The next approval appears in the same place, often milliseconds after an answer. The second click of a double
        // click must not answer it unread.
        .task {
            do { try await Task.sleep(for: .seconds(NSEvent.doubleClickInterval)) } catch { return }
            isReady = true
        }
    }

    private func card(shrinks: Bool) -> some View {
        ToolApprovalCardContent(request: snapshot.request, waiting: waiting, canAnswer: isReady && !isAnswering, shrinks: shrinks,
                                onAnswer: onAnswer)
    }
}

/// Has its own hidesText, because ViewThatFits can make both of its views.
private struct ToolApprovalCardContent: View {
    let request: ApprovalRequest
    let waiting: Int
    let canAnswer: Bool
    let shrinks: Bool
    let onAnswer: (_ allow: Bool) -> Void
    @State private var hidesText = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(VisibleText(request.title)).font(.headline)
                        // "No linguistic content". Otherwise a long tool name wraps with a hyphen that isn't in the request.
                        .typesettingLanguage(.init(identifier: "zxx"))
                    Spacer()
                    if waiting > 0 {
                        Text(waiting == 1 ? "1 more request is waiting." : "\(waiting) more requests are waiting.")
                            .foregroundStyle(.secondary)
                    }
                }
                ToolRequestText(request: request, shrinks: shrinks, hidesText: $hidesText)
                HStack {
                    Group {
                        Button("Decline") { onAnswer(false) }
                        Button("Allow") { onAnswer(true) }.disabled(!request.canAllow)
                    }
                    .disabled(!canAnswer)
                    Spacer()
                    if hidesText { Text("Scroll to see all of it.").foregroundStyle(.secondary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The content of a tool request as selectable text that scrolls when it is longer than its height. SwiftUI's Text takes
/// seconds to lay out a file of a megabyte.
struct ToolRequestText: NSViewRepresentable {
    let request: ApprovalRequest
    /// Whether it gets lower than its text needs, down to three lines, when there is less room.
    let shrinks: Bool
    @Binding var hidesText: Bool

    private static let mostLines: CGFloat = 12
    private static let fewestLines: CGFloat = 3
    /// More than fits in the most lines.
    private static let measuredLength = 5_000

    func makeCoordinator() -> Coordinator { Coordinator(hidesText: $hidesText) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.drawsBackground = false
            view.textContainerInset = .zero
            view.textContainer?.lineFragmentPadding = 0
        }
        context.coordinator.observe(scroll)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.hidesText = $hidesText
        guard context.coordinator.request != request, let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.request = request
        view.textStorage?.setAttributedString(Self.text(of: request))
        view.scroll(.zero)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite,
              let text = (nsView.documentView as? NSTextView)?.textStorage else { return nil }
        let line = NSLayoutManager().defaultLineHeight(for: .preferredFont(forTextStyle: .body))
        let start = text.attributedSubstring(from: NSRange(location: 0, length: min(text.length, Self.measuredLength)))
        let bounds = start.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading])
        let wanted = min(ceil(bounds.height), Self.mostLines * line)
        guard shrinks else { return CGSize(width: width, height: wanted) }
        // ViewThatFits asks for the ideal height, so it keeps this view for as long as the least height fits.
        let least = min(wanted, Self.fewestLines * line)
        return CGSize(width: width, height: max(least, min(wanted, proposal.height ?? least)))
    }

    /// Only the names of fields have their color. Apart from them, only the first line of a text without a name starts at the
    /// left edge, so no value can look like a field. Apart from the escapes of VisibleText, copying a value gives what the CLI sent.
    static func text(of request: ApprovalRequest) -> NSAttributedString {
        let first = NSMutableParagraphStyle(), further = NSMutableParagraphStyle()
        first.headIndent = 16
        further.headIndent = 16
        further.firstLineHeadIndent = 16
        // "No linguistic content". Otherwise a long word wraps with a hyphen that isn't in the request.
        let common: [NSAttributedString.Key: Any] = [.languageIdentifier: "zxx"]
        if request.kind != .tool {
            // Otherwise a paragraph that starts with right-to-left text has its indents on the right.
            first.baseWritingDirection = .leftToRight
            further.baseWritingDirection = .leftToRight
        }
        let body = NSFont.preferredFont(forTextStyle: .body)
        let monospaced = NSFont.monospacedSystemFont(ofSize: body.pointSize, weight: .regular)
        let result = NSMutableAttributedString()
        func add(_ text: String, font: NSFont, color: NSColor = .labelColor, style: NSParagraphStyle) {
            let attributes = common.merging([.font: font, .foregroundColor: color, .paragraphStyle: style]) { $1 }
            result.append(VisibleText(text).attributed(attributes))
        }
        for (name, text) in request.contents {
            if result.length > 0 { add("\n", font: body, style: first) }
            let isMultiline = text.contains(where: \.isNewline)
            if let name { add(name + (isMultiline ? ":\n" : ": "), font: body, color: .secondaryLabelColor, style: first) }
            let start = result.length
            add(text, font: isMultiline ? monospaced : body, style: further)
            if name == nil || !isMultiline {
                let paragraph = result.mutableString.paragraphRange(for: NSRange(location: start, length: 0))
                result.addAttribute(.paragraphStyle, value: first, range: paragraph)
            }
        }
        return result
    }

    final class Coordinator: NSObject {
        var hidesText: Binding<Bool>
        var request: ApprovalRequest?
        private weak var scroll: NSScrollView?

        init(hidesText: Binding<Bool>) { self.hidesText = hidesText }

        func observe(_ scroll: NSScrollView) {
            self.scroll = scroll
            for view in [scroll.documentView, scroll.contentView].compactMap(\.self) {
                view.postsFrameChangedNotifications = true
                NotificationCenter.default.addObserver(self, selector: #selector(frameChanged), name: NSView.frameDidChangeNotification,
                                                       object: view)
            }
        }

        @objc private func frameChanged() {
            // The frames change while SwiftUI lays out, when state must not.
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll, let document = scroll.documentView else { return }
                let hides = document.frame.height > scroll.contentView.bounds.height + 1
                if hides != hidesText.wrappedValue { hidesText.wrappedValue = hides }
            }
        }
    }
}

/// The content of a Codex request as selectable text at its full height. SwiftUI's Text ignores the indents.
struct CodexRequestText: NSViewRepresentable {
    let request: ApprovalRequest

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: "")
        // Without it, selecting the text drops its colors and indents.
        field.allowsEditingTextAttributes = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        guard context.coordinator.request != request else { return }
        context.coordinator.request = request
        field.attributedStringValue = ToolRequestText.text(of: request)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextField, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite, let cell = nsView.cell else { return nil }
        // The frame is wider than the proposal by the label's alignment insets.
        let frame = nsView.frame(forAlignmentRect: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(cell.cellSize(forBounds: frame).height))
    }

    final class Coordinator {
        var request: ApprovalRequest?
    }
}
