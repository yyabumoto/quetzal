import XCTest
@testable import Quetzal

final class SessionIndexTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private var index: SessionIndex { SessionIndex(url: folder.appendingPathComponent("App/Sessions.json")) }

    private let records = [
        SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread-1", worktree: "/work/a", name: "First"),
        SessionRecord(id: SessionID(), provider: .claudeCode, cliSessionID: "session-2", worktree: "/work/b", name: nil),
        SessionRecord(id: SessionID(), provider: .codex, cliSessionID: "thread-3", worktree: "/work/a", name: "Third")
    ]

    private func write(_ text: String) throws {
        try FileManager.default.createDirectory(at: index.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: index.url)
    }

    func testSavedRecordsLoadInOrderWithEveryField() throws {
        try index.save(records)
        XCTAssertEqual(index.load(), .loaded(records))
    }

    func testOlderWriterKeepsSessionMetadataAndLeavesSessionsUnassigned() throws {
        struct OldIndex: Codable {
            struct Entry: Codable {
                let id: UUID
                let provider: String
                let cliSessionID: String
                let worktree: String
                let name: String?
            }
            let version: Int
            let sessions: [Entry]
        }

        let identity = GitRepositoryIdentity(
            commonDirectory: folder.appendingPathComponent("missing/.git", isDirectory: true), device: UInt64.max,
            inode: UInt64.max - 1
        )
        let assigned = records.map {
            SessionRecord(id: $0.id, provider: $0.provider, cliSessionID: $0.cliSessionID, worktree: $0.worktree,
                          repositoryIdentity: identity, name: $0.name)
        }
        try index.save(assigned)
        XCTAssertEqual(index.load(), .loaded(assigned))

        let older = try JSONDecoder().decode(OldIndex.self, from: Data(contentsOf: index.url))
        XCTAssertEqual(older.version, 1)
        XCTAssertEqual(older.sessions.map(\.provider), ["codex", "claude-code", "codex"])
        try JSONEncoder().encode(older).write(to: index.url)
        XCTAssertEqual(index.load(), .loaded(records))
    }

    func testMalformedRepositoryIdentityKeepsSessionUnassigned() throws {
        let entry = records[0]
        try write("""
        {"version":1,"sessions":[
          {"id":"\(entry.id.rawValue)","provider":"codex","cliSessionID":"thread-1","worktree":"/work/a","name":"First",
           "repositoryIdentity":{"commonDirectory":"/work/a/.git","device":"1","inode":"invalid"}}
        ]}
        """)
        XCTAssertEqual(index.load(), .loaded([entry]))
    }

    func testMissingFileIsAnEmptyIndex() {
        XCTAssertEqual(index.load(), .loaded([]))
    }

    func testSaveCreatesTheFolder() throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: index.url.deletingLastPathComponent().path))
        try index.save(records)
        XCTAssertTrue(FileManager.default.fileExists(atPath: index.url.path))
    }

    func testLoadCreatesNoFolder() {
        _ = index.load()
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testUnreadableFileStaysUntilTheFirstSaveMovesIt() throws {
        for contents in ["{not json", #"{"version":2,"sessions":[]}"#, #"{"version":1,"sessions":{}}"#] {
            try? FileManager.default.removeItem(at: folder)
            try write(contents)
            guard case .unreadable = index.load() else { return XCTFail(contents) }
            XCTAssertEqual(try String(contentsOf: index.url, encoding: .utf8), contents)
            XCTAssertFalse(FileManager.default.fileExists(atPath: index.unreadableURL.path))
            try index.save(records)
            XCTAssertEqual(try String(contentsOf: index.unreadableURL, encoding: .utf8), contents)
            XCTAssertEqual(index.load(), .loaded(records))
            try index.save(records)
            XCTAssertEqual(try String(contentsOf: index.unreadableURL, encoding: .utf8), contents,
                           "A readable index isn't moved again.")
        }
    }

    func testInvalidRecordsAreSkipped() throws {
        let valid = "0E0F6A2C-6B7D-4C1E-9F0A-1B2C3D4E5F60"
        try write("""
        {"version":1,"sessions":[
          {"id":"\(valid)","provider":"codex","cliSessionID":"t","worktree":"/w","name":null},
          {"id":"not-a-uuid","provider":"codex","cliSessionID":"t","worktree":"/w"},
          {"id":"1E0F6A2C-6B7D-4C1E-9F0A-1B2C3D4E5F60","provider":"gemini","cliSessionID":"t","worktree":"/w"},
          {"id":"2E0F6A2C-6B7D-4C1E-9F0A-1B2C3D4E5F60","provider":"codex","cliSessionID":"","worktree":"/w"},
          {"id":"3E0F6A2C-6B7D-4C1E-9F0A-1B2C3D4E5F60","provider":"codex","cliSessionID":"t","worktree":"w"},
          {"id":"\(valid)","provider":"claude-code","cliSessionID":"u","worktree":"/x"},
          {"id":"4E0F6A2C-6B7D-4C1E-9F0A-1B2C3D4E5F60","provider":"claude-code","cliSessionID":"s","worktree":"/y"}
        ]}
        """)
        let expected = [
            SessionRecord(id: SessionID(UUID(uuidString: valid)!), provider: .codex, cliSessionID: "t", worktree: "/w", name: nil),
            SessionRecord(id: SessionID(UUID(uuidString: "4E0F6A2C-6B7D-4C1E-9F0A-1B2C3D4E5F60")!), provider: .claudeCode,
                          cliSessionID: "s", worktree: "/y", name: nil)
        ]
        XCTAssertEqual(index.load(), .loaded(expected))
    }

    func testProvidersAreStoredWithFixedValues() throws {
        try index.save(records)
        let file = try JSONDecoder().decode(JSON.self, from: Data(contentsOf: index.url))
        XCTAssertEqual(file["version"], .integer(1))
        XCTAssertEqual(file["sessions"].elements?.map { $0["provider"] }, [.string("codex"), .string("claude-code"), .string("codex")])
        XCTAssertEqual(file["sessions"].elements?[0]["id"], .string(records[0].id.rawValue.uuidString))
        XCTAssertNil(file["sessions"].elements?[1].fields?["name"])
    }
}
