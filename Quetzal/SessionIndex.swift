import Foundation

nonisolated struct SessionID: Hashable, Codable, Sendable {
    let rawValue: UUID

    init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

/// One session in the index. The order of the index is the order of the sessions.
nonisolated struct SessionRecord: Equatable, Sendable {
    let id: SessionID
    let provider: Provider
    /// The Codex thread ID or the Claude Code session ID.
    let cliSessionID: String
    /// The folder the CLI was started in: an absolute path with symbolic links resolved, standardized.
    let worktree: String
    let repositoryIdentity: GitRepositoryIdentity?
    /// The session name. nil until it is decided.
    var name: String?

    init(id: SessionID, provider: Provider, cliSessionID: String, worktree: String,
         repositoryIdentity: GitRepositoryIdentity? = nil, name: String?) {
        self.id = id
        self.provider = provider
        self.cliSessionID = cliSessionID
        self.worktree = worktree
        self.repositoryIdentity = repositoryIdentity
        self.name = name
    }
}

nonisolated enum SessionIndexLoad: Equatable, Sendable {
    case loaded([SessionRecord])
    case unreadable(reason: String)
}

/// The session index file in Application Support.
nonisolated struct SessionIndex: Equatable, Sendable {
    static let version = 1

    let url: URL

    init(url: URL) {
        self.url = url
    }

    /// Application Support/<bundle ID>/Sessions.json. Creates no folder.
    static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        let bundle = Bundle.main.bundleIdentifier ?? "com.github.yyabumoto.Quetzal"
        return support.appendingPathComponent(bundle, isDirectory: true).appendingPathComponent("Sessions.json")
    }

    /// The file kept when an unreadable index is replaced.
    var unreadableURL: URL {
        url.deletingLastPathComponent().appendingPathComponent("Sessions.unreadable.json")
    }

    /// Reads the index without creating or moving anything. A missing file is an empty index.
    /// Records that aren't valid are left out.
    func load() -> SessionIndexLoad {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .loaded([])
        } catch {
            return .unreadable(reason: error.localizedDescription)
        }
        guard let file = try? JSONDecoder().decode(JSON.self, from: data) else {
            return .unreadable(reason: "The session index isn't valid JSON.")
        }
        guard file["version"] == .integer(Int64(Self.version)) else {
            return .unreadable(reason: "The session index has an unsupported version.")
        }
        guard let entries = file["sessions"].elements else {
            return .unreadable(reason: "The session index has no session list.")
        }
        var seen = Set<SessionID>()
        let records = entries.compactMap { entry -> SessionRecord? in
            guard let record = SessionRecord(entry), seen.insert(record.id).inserted else { return nil }
            return record
        }
        return .loaded(records)
    }

    /// Writes the index atomically, creating its folder when needed. An unreadable index still in place is moved
    /// to Sessions.unreadable.json first, so its contents aren't lost.
    func save(_ records: [SessionRecord]) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if manager.fileExists(atPath: url.path), case .unreadable = load() {
            if manager.fileExists(atPath: unreadableURL.path) { try manager.removeItem(at: unreadableURL) }
            try manager.moveItem(at: url, to: unreadableURL)
        }
        let file: JSON = .object([
            "version": .integer(Int64(Self.version)),
            "sessions": .array(records.map(\.json))
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(file).write(to: url, options: .atomic)
    }
}

nonisolated private extension Provider {
    // Stored values stay fixed when the display names change.
    var storedValue: String {
        switch self {
        case .codex: "codex"
        case .claudeCode: "claude-code"
        }
    }

    init?(storedValue: String) {
        guard let provider = Provider.allCases.first(where: { $0.storedValue == storedValue }) else { return nil }
        self = provider
    }
}

nonisolated private extension SessionRecord {
    init?(_ entry: JSON) {
        guard let id = entry["id"].text.flatMap(UUID.init(uuidString:)),
              let provider = entry["provider"].text.flatMap(Provider.init(storedValue:)),
              let cliSessionID = entry["cliSessionID"].text, !cliSessionID.isEmpty,
              let worktree = entry["worktree"].text, worktree.hasPrefix("/") else { return nil }
        let name = entry["name"]
        guard name == .null || name.text != nil else { return nil }
        self.init(id: SessionID(id), provider: provider, cliSessionID: cliSessionID, worktree: worktree,
                  repositoryIdentity: GitRepositoryIdentity(entry["repositoryIdentity"]), name: name.text)
    }

    var json: JSON {
        var fields: [String: JSON] = [
            "id": .string(id.rawValue.uuidString),
            "provider": .string(provider.storedValue),
            "cliSessionID": .string(cliSessionID),
            "worktree": .string(worktree)
        ]
        fields["name"] = name.map(JSON.string)
        fields["repositoryIdentity"] = repositoryIdentity?.json
        return .object(fields)
    }
}

nonisolated private extension GitRepositoryIdentity {
    init?(_ entry: JSON) {
        guard let directory = entry["commonDirectory"].text, directory.hasPrefix("/"),
              let device = entry["device"].text.flatMap(UInt64.init),
              let inode = entry["inode"].text.flatMap(UInt64.init) else { return nil }
        self.init(commonDirectory: URL(fileURLWithPath: directory, isDirectory: true), device: device, inode: inode)
    }

    var json: JSON {
        .object([
            "commonDirectory": .string(commonDirectory.path),
            "device": .string(String(device)),
            "inode": .string(String(inode))
        ])
    }
}
