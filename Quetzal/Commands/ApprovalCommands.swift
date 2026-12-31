import Foundation

/// The details of a pending approval at one time. An answer needs its identifiers.
nonisolated struct ApprovalSnapshot: Equatable, Sendable {
    /// Stands for these details. Changes whenever they change.
    let id: UUID
    /// Stands for the request. Stays the same until it is answered or withdrawn.
    let approval: UUID
    let request: ApprovalRequest

    /// previous is the latest snapshot of the pending approval with the same request ID.
    init(_ request: ApprovalRequest, after previous: Self?) {
        if let previous, previous.request == request {
            self = previous
            return
        }
        id = UUID()
        approval = if let previous, previous.request.key == request.key { previous.approval } else { UUID() }
        self.request = request
    }

    /// What a plugin gets. An answer takes only the identifiers back, because the details don't survive the conversion
    /// to a Lua table.
    fileprivate var json: JSON {
        .object([
            "snapshot": .string(id.uuidString), "approval": .string(approval.uuidString),
            "title": .string(request.title), "details": .array(request.details.map(JSON.string)),
            "canAllow": .bool(request.canAllow), "kind": .string(request.kind.rawValue), "parameters": request.params,
            "changes": .array(request.changes.map { change in
                .object(["path": .string(change.path), "operation": .string(change.operation),
                         "destination": change.destination.map(JSON.string) ?? .null])
            })
        ])
    }
}

/// The built-in commands for the pending approvals of a conversation.
enum ApprovalCommands {
    static let listID = CommandID(rawValue: "quetzal.approval.list")
    static let allowID = CommandID(rawValue: "quetzal.approval.allow")
    static let declineID = CommandID(rawValue: "quetzal.approval.decline")

    /// The snapshot is the evidence of what was reviewed.
    nonisolated struct Allow: Codable, Equatable, Sendable { let snapshot: UUID }
    /// Declining doesn't depend on the details, so it takes the approval's identifier.
    nonisolated struct Decline: Codable, Equatable, Sendable { let approval: UUID }

    static var all: [RegisteredCommand] {
        [
            RegisteredCommand(CommandDefinition<NoArguments>(
                id: listID, title: "List Approvals", scene: .application, needsConversation: true
            ) { _, context in
                guard let session = context.conversation?.session else { return .unavailable(.noConversation) }
                return .performed(.array(session.approvalSnapshots.map(\.json)))
            }),
            answer(allowID, title: "Allow", allow: true) { (arguments: Allow) in { $0.id == arguments.snapshot } },
            answer(declineID, title: "Decline", allow: false) { (arguments: Decline) in { $0.approval == arguments.approval } }
        ]
    }

    /// matches finds the latest snapshot that arguments identify.
    private static func answer<Arguments: Codable & Sendable>(
        _ id: CommandID, title: String, allow: Bool, matches: @escaping (Arguments) -> (ApprovalSnapshot) -> Bool
    ) -> RegisteredCommand {
        func find(_ arguments: Arguments, _ context: CommandContext) -> ApprovalRequest? {
            context.conversation?.session.approvalSnapshots.first(where: matches(arguments))?.request
        }
        return RegisteredCommand(CommandDefinition<Arguments>(
            id: id, title: title, scene: .application, needsConversation: true,
            isTargetLive: { find($0, $1) != nil },
            availability: { arguments, context in
                guard let session = context.conversation?.session, let request = find(arguments, context) else {
                    return .unavailable(.staleTarget)
                }
                guard !allow || request.canAllow else {
                    return .unavailable(.disabled("The approval can't be allowed, because required details are missing."))
                }
                guard !session.answering.contains(request.id) else {
                    return .unavailable(.disabled("The approval is already being answered."))
                }
                return .available
            }
        ) { arguments, context in
            guard let session = context.conversation?.session, let request = find(arguments, context) else {
                return .unavailable(.staleTarget)
            }
            let answer = session.answer(request, allow: allow)
            return .scheduled(Task {
                try await answer.value
                return .null
            })
        })
    }
}

extension CommandRegistry {
    /// Answers from the approval card that shows snapshot.
    func answer(_ snapshot: ApprovalSnapshot, allow: Bool, in session: ChatSession) {
        let scene = CommandScene(.application), conversation = ConversationSource.captured(CommandConversation(session))
        let start = allow
            ? invoke(CommandInvocation(id: ApprovalCommands.allowID, arguments: ApprovalCommands.Allow(snapshot: snapshot.id)),
                     in: scene, conversation: conversation)
            : invoke(CommandInvocation(id: ApprovalCommands.declineID, arguments: ApprovalCommands.Decline(approval: snapshot.approval)),
                     in: scene, conversation: conversation)
        switch start {
        case .unavailable(.staleTarget):
            session.answerFailed(snapshot.request.id, reason: "Approval details changed. Review the updated request.")
        case .scheduled(let task?):
            Task {
                do {
                    _ = try await task.value
                } catch is CommandUnavailableReason {
                    // The approval is gone, and its card with it.
                } catch {
                    session.answerFailed(snapshot.request.id, reason: error.localizedDescription)
                }
            }
        default: break
        }
    }
}
