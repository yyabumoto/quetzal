/// What happens to a session, reported when it happens.
nonisolated enum SessionEvent: Equatable, Sendable {
    enum ResponseStatus: String, Sendable { case completed, failed, interrupted }
    enum CloseReason: String, Sendable { case closed, disconnected }

    /// A new session, not a resumed one.
    case started
    /// The approval waits with these details. isUpdate is true when it already waited with others.
    case approvalWaiting(ApprovalSnapshot, isUpdate: Bool)
    /// error is nil unless the response failed and the CLI gave a reason.
    case responseFinished(ResponseStatus, error: String?)
    case closed(CloseReason)
}
