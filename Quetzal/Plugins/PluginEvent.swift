/// An event as plugins get it.
nonisolated struct PluginEvent: Sendable {
    /// The raw value is the name for quetzal.on.
    enum Name: String, CaseIterable, Sendable {
        case sessionStarted = "session-started", approvalWaiting = "approval-waiting"
        case responseFinished = "response-finished", sessionClosed = "session-closed"
    }

    let name: Name
    /// The fields of the event's table, without invoke.
    let values: JSON

    init(_ event: SessionEvent, of record: SessionRecord) {
        var fields: [String: JSON]
        switch event {
        case .started:
            (name, fields) = (.sessionStarted, [:])
        case .approvalWaiting(let approval, let isUpdate):
            (name, fields) = (.approvalWaiting, ["approval": approval.json, "isUpdate": .bool(isUpdate)])
        case .responseFinished(let status, let error):
            (name, fields) = (.responseFinished, ["status": .string(status.rawValue), "error": error.map(JSON.string) ?? .null])
        case .closed(let reason):
            (name, fields) = (.sessionClosed, ["reason": .string(reason.rawValue)])
        }
        fields["sessionName"] = record.name.map(JSON.string) ?? .null
        fields["agent"] = .string(record.provider.storedValue)
        fields["worktree"] = .string(record.worktree)
        values = .object(fields)
    }
}
