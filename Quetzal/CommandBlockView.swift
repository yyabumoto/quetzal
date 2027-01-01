import AppKit
import SwiftUI

/// A command an agent suggested, with its controls and the output of its last run.
struct CommandBlockView: View {
    let block: CommandBlock
    /// The last run of block. nil before the first.
    let run: CommandRun?
    let onRun: () -> Void
    /// Open in Terminal.
    let onOpen: (CommandRun) -> Void
    var pasteboard = NSPasteboard.general

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                ReplyCodeView(code: block.script + "\n", showsInvisibleCharacters: true, pasteboard: pasteboard)
                controls
                if let run { result(of: run) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var isRunning: Bool { run?.state == .running }

    private var controls: some View {
        HStack {
            if let run, isRunning {
                Button("Stop") { run.stop() }
                    .disabled(run.isStopping)
                    .help(run.isStopping ? "The command is stopping." : "")
            } else {
                Button("Run", action: onRun)
            }
            Button("Open in Terminal") { if let run { onOpen(run) } }
                .disabled(!isRunning)
                .help(isRunning ? "" : "Run the command first to open it in the terminal.")
            if isRunning {
                ProgressView().controlSize(.small)
                Text("Running…").foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func result(of run: CommandRun) -> some View {
        if case .failed(let reason) = run.state {
            Text(verbatim: "Couldn't run the command: \(reason)").foregroundStyle(.red).textSelection(.enabled)
        }
        if !run.output.text.isEmpty {
            Divider()
            if run.output.isShortened { Text("Earlier output isn't shown.").foregroundStyle(.secondary) }
            // Another run starts at the end of its own output.
            CommandOutputView(text: run.output.text).id(run.id)
        }
        if let status = run.statusText { Text(status).foregroundStyle(.secondary) }
    }
}

/// Monospaced text, such as a command's output, at most 12 lines high. With startsAtEnd it stays at the end while text
/// grows, unless the user scrolled up.
struct CommandOutputView: View {
    let text: String
    private let startsAtEnd: Bool
    @State private var position: ScrollPosition
    @State private var follows: Bool
    @State private var contentHeight: CGFloat = 0
    @State private var maxHeight: CGFloat = 0

    init(text: String, startsAtEnd: Bool = true) {
        self.text = text
        self.startsAtEnd = startsAtEnd
        _position = State(initialValue: ScrollPosition(edge: startsAtEnd ? .bottom : .top))
        _follows = State(initialValue: startsAtEnd)
    }

    var body: some View {
        ScrollView {
            Text(verbatim: text).commandFont().textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: OutputGeometry.self, of: { OutputGeometry($0) }) { old, new in
            // Growing text also leaves the end until it is scrolled to, so only a smaller offset means the user scrolled up.
            if new.isAtEnd { follows = startsAtEnd } else if new.offset < old.offset { follows = false }
        }
        .onChange(of: text) { if follows { position.scrollTo(edge: .bottom) } }
        // At the end of longer output, one point less hides the bottom edge of the line above the first visible one.
        .frame(height: contentHeight <= maxHeight ? contentHeight : maxHeight - 1)
        .background {
            // Measures 12 lines in the current text size. Empty lines would be lower than lines with text.
            Text(verbatim: Array(repeating: "0", count: 12).joined(separator: "\n")).commandFont().fixedSize().hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { maxHeight = $0 }
        }
    }
}

private nonisolated struct OutputGeometry: Equatable {
    let offset: CGFloat
    let isAtEnd: Bool

    init(_ geometry: ScrollGeometry) {
        offset = geometry.contentOffset.y
        isAtEnd = offset + geometry.containerSize.height >= geometry.contentSize.height - 1
    }
}

extension View {
    /// With the default line height, selectable text in this font is drawn lower than it is measured, which cuts off the
    /// bottom of its last line.
    func commandFont() -> some View {
        font(.body.monospaced()).lineHeight(.normal)
    }
}
