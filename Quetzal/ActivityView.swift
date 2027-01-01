import SwiftUI

/// The thinking of an agent.
struct ThinkingView: View {
    let text: String
    @Binding var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            Text(verbatim: text).foregroundStyle(.secondary).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("Thinking").foregroundStyle(.secondary)
        }
    }
}

/// A tool an agent used, with its input and result.
struct ToolCallView: View {
    let call: ToolCall
    @Binding var isExpanded: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    if !call.input.text.isEmpty { CommandOutputView(text: call.input.text, startsAtEnd: false) }
                    if call.input.isShortened { Text("The rest of the input isn't shown.").foregroundStyle(.secondary) }
                    if call.result.isShortened { Text("Earlier output isn't shown.").foregroundStyle(.secondary) }
                    if !call.result.text.isEmpty { CommandOutputView(text: call.result.text, startsAtEnd: false) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } label: {
            HStack {
                Text(verbatim: call.name).foregroundStyle(.secondary)
                Text(verbatim: call.summary).commandFont()
                status.fixedSize()
            }
            .lineLimit(1)
        }
    }

    @ViewBuilder
    private var status: some View {
        switch call.status {
        case .running: ProgressView().controlSize(.small).accessibilityLabel("Running")
        case .finished: EmptyView()
        case .failed: Label("Failed", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        case .declined: Label("Declined", systemImage: "xmark.circle").foregroundStyle(.secondary)
        case .stopped: Text("Stopped").foregroundStyle(.secondary)
        }
    }
}
