/// The end of a command's output, as the terminal shows it.
nonisolated struct CommandOutput: Equatable, Sendable {
    static let limit = 30_000
    var text = ""
    /// Whether earlier output is left out.
    var isShortened = false
}
