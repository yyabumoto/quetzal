import XCTest
@testable import Quetzal

@MainActor
final class RepositoryListTests: XCTestCase {
    /// A fake catalog that holds every list call until the test resumes it.
    private final class FakeCatalog {
        private(set) var calls: [(folder: URL, continuation: CheckedContinuation<RepositoryWorktrees, Error>)] = []
        private var resumed: Set<Int> = []

        var list: @Sendable (URL) async throws -> RepositoryWorktrees {
            { @MainActor [self] folder in
                try await withCheckedThrowingContinuation { calls.append((folder, $0)) }
            }
        }

        var folders: [URL] { calls.map(\.folder) }

        func resume(_ index: Int, _ result: Result<RepositoryWorktrees, Error>) {
            guard resumed.insert(index).inserted else { return }
            calls[index].continuation.resume(with: result)
        }

        /// Ends the calls a test left held, so no continuation leaks.
        func finish() {
            for index in calls.indices { resume(index, .failure(CancellationError())) }
        }
    }

    private var suiteName = ""
    private var store: UserDefaults!
    private var catalog: FakeCatalog!

    override func setUp() async throws {
        suiteName = "RepositoryListTests-\(UUID().uuidString)"
        store = UserDefaults(suiteName: suiteName)
        catalog = FakeCatalog()
    }

    override func tearDown() async throws {
        catalog.finish()
        store.removePersistentDomain(forName: suiteName)
    }

    private let first = URL(fileURLWithPath: "/temporary/first", isDirectory: true)
    private let second = URL(fileURLWithPath: "/temporary/second", isDirectory: true)

    private func makeList() -> RepositoryList {
        RepositoryList(store: store, list: catalog.list)
    }

    private func waitForCalls(_ count: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while catalog.calls.count < count {
            guard ContinuousClock.now < deadline else {
                throw CodexFailure("Timed out waiting for \(count) list calls; got \(catalog.calls.count).")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func repository(_ folder: URL, identity: URL? = nil, worktrees: [String] = [],
                            prunable: Set<String> = []) -> RepositoryWorktrees {
        let common = (identity ?? folder).appendingPathComponent(".git", isDirectory: true)
        let entries = [GitWorktree(directory: folder, isPrunable: false)]
            + worktrees.map { GitWorktree(directory: URL(fileURLWithPath: $0, isDirectory: true), isPrunable: prunable.contains($0)) }
        return RepositoryWorktrees(openedFolder: folder,
                                   identity: .repository(GitRepositoryIdentity(commonDirectory: common, device: 1, inode: 1)),
                                   entries: entries, mainLocation: .confirmed,
                                   newWorktree: .available(defaultBranch: "main", repositoryPath: "example.invalid/owner/repo"))
    }

    private func saved() -> [SavedRepository]? {
        guard let data = store.data(forKey: RepositoryList.storageKey) else { return nil }
        return try? JSONDecoder().decode([SavedRepository].self, from: data)
    }

    private func save(_ repositories: [SavedRepository]) throws {
        store.set(try JSONEncoder().encode(repositories), forKey: RepositoryList.storageKey)
    }

    private func loadedEntries(_ entry: RepositoryEntry?) -> [URL]? {
        guard case .loaded(let repository) = entry?.contents else { return nil }
        return repository.entries.map(\.directory)
    }

    private func failure(_ entry: RepositoryEntry?) -> String? {
        guard case .failed(let message) = entry?.contents else { return nil }
        return message
    }

    private func isLoading(_ entry: RepositoryEntry?) -> Bool {
        if case .loading = entry?.contents { return true }
        return false
    }

    /// Opens folder and returns once its load completes with the given repository.
    private func opened(_ list: RepositoryList, _ folder: URL, _ repository: RepositoryWorktrees? = nil) async throws -> RepositoryID {
        let task = list.open(folder)
        try await waitForCalls(catalog.calls.count + 1)
        catalog.resume(catalog.calls.count - 1, .success(repository ?? self.repository(folder)))
        let id = await task.value
        return try XCTUnwrap(id)
    }

    // MARK: - Saving and restoring

    func testRestoresSavedListAndLoadsItOnce() async throws {
        let ids = [RepositoryID(), RepositoryID()]
        try save([SavedRepository(id: ids[0], path: first.path, isExpanded: true),
                  SavedRepository(id: ids[1], path: second.path, isExpanded: false)])
        let list = makeList()
        XCTAssertEqual(list.entries.map(\.id), ids)
        XCTAssertEqual(list.entries.map(\.folder.path), [first.path, second.path])
        XCTAssertEqual(list.entries.map(\.isExpanded), [true, false])
        XCTAssertEqual(list.entries.map(\.title), ["first", "second"])
        XCTAssertTrue(list.entries.allSatisfy { isLoading($0) })
        XCTAssertTrue(catalog.calls.isEmpty)

        list.loadSaved()
        try await waitForCalls(2)
        list.loadSaved()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(catalog.folders.map(\.path), [first.path, second.path])

        catalog.resume(0, .success(repository(first)))
        catalog.resume(1, .failure(CocoaError(.fileNoSuchFile)))
        try await waitForCondition { !self.isLoading(list.entries[1]) }
        XCTAssertEqual(loadedEntries(list.entries[0])?.map(\.path), [first.path])
        XCTAssertEqual(failure(list.entries[1]), CocoaError(.fileNoSuchFile).localizedDescription)
    }

    func testUnreadableSavedDataStartsEmptyAndIsKept() async throws {
        let garbage = Data("not json".utf8)
        store.set(garbage, forKey: RepositoryList.storageKey)
        let list = makeList()
        list.loadSaved()
        XCTAssertTrue(list.entries.isEmpty)
        XCTAssertEqual(store.data(forKey: RepositoryList.storageKey), garbage)
    }

    func testSavedRelativePathIsSkipped() throws {
        let id = RepositoryID()
        try save([SavedRepository(id: RepositoryID(), path: "relative/folder", isExpanded: true),
                  SavedRepository(id: id, path: first.path, isExpanded: true)])
        XCTAssertEqual(makeList().entries.map(\.id), [id])
    }

    func testSavedEntriesOfTheSameRepositoryBothStay() async throws {
        try save([SavedRepository(id: RepositoryID(), path: first.path, isExpanded: true),
                  SavedRepository(id: RepositoryID(), path: second.path, isExpanded: true)])
        let list = makeList()
        list.loadSaved()
        try await waitForCalls(2)
        catalog.resume(0, .success(repository(first)))
        catalog.resume(1, .success(repository(second, identity: first)))
        try await waitForCondition { !list.entries.contains { self.isLoading($0) } }
        XCTAssertEqual(list.entries.count, 2)
        XCTAssertEqual(saved()?.count, 2)
    }

    // MARK: - Opening

    func testOpenAddsExpandedEntryAtTheBottomAndSavesIt() async throws {
        let list = makeList()
        let firstID = try await opened(list, first)
        list.setExpanded(firstID, false)

        let task = list.open(second)
        XCTAssertEqual(list.entries.map(\.folder), [first, second])
        let entry = list.entries[1]
        XCTAssertTrue(entry.isExpanded)
        XCTAssertTrue(isLoading(entry))
        XCTAssertEqual(saved()?.map(\.path), [first.path, second.path])
        XCTAssertEqual(saved()?.map(\.isExpanded), [false, true])
        XCTAssertEqual(saved()?.last?.id, entry.id)

        try await waitForCalls(2)
        catalog.resume(1, .success(repository(second)))
        let id = await task.value
        XCTAssertEqual(id, entry.id)
        XCTAssertEqual(loadedEntries(entry), [second])
    }

    func testFailedLoadStaysListedAndSaved() async throws {
        let list = makeList()
        let task = list.open(first)
        try await waitForCalls(1)
        catalog.resume(0, .failure(CocoaError(.fileReadNoPermission)))
        let id = await task.value
        XCTAssertNil(id)
        XCTAssertEqual(failure(list.entries.first), CocoaError(.fileReadNoPermission).localizedDescription)
        XCTAssertEqual(saved()?.map(\.path), [first.path])
    }

    func testReopeningLoadedEntryReadsItAgainInPlace() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        _ = try await opened(list, second)
        list.setExpanded(id, false)

        let task = list.open(URL(fileURLWithPath: "/temporary/second/../first", isDirectory: true))
        XCTAssertEqual(list.entries.map(\.id).first, id)
        XCTAssertEqual(list.entries.count, 2)
        XCTAssertTrue(list.entries[0].isExpanded)
        try await waitForCalls(3)
        XCTAssertEqual(catalog.folders[2], first)
        XCTAssertEqual(loadedEntries(list.entries[0]), [first], "The list stays shown while it is read again.")

        let added = "/temporary/first/.worktrees/x"
        catalog.resume(2, .success(repository(first, worktrees: [added])))
        let reopened = await task.value
        XCTAssertEqual(reopened, id)
        XCTAssertEqual(loadedEntries(list.entries[0])?.map(\.path), [first.path, added])
        XCTAssertEqual(list.entries.map(\.id).first, id)
    }

    func testFailedRereadMarksEntryFailed() async throws {
        let list = makeList()
        _ = try await opened(list, first)
        let task = list.open(first)
        try await waitForCalls(2)
        catalog.resume(1, .failure(CocoaError(.fileNoSuchFile)))
        let id = await task.value
        XCTAssertNil(id)
        XCTAssertEqual(failure(list.entries.first), CocoaError(.fileNoSuchFile).localizedDescription)
    }

    func testShowDuringRereadDiscardsTheReread() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        let task = list.open(first)
        try await waitForCalls(2)
        let created = "/temporary/first/.worktrees/created"
        list.show(repository(first, worktrees: [created]), in: id)
        let reopened = await task.value
        XCTAssertEqual(reopened, id)

        catalog.resume(1, .success(repository(first)))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(loadedEntries(list.entries.first)?.map(\.path), [first.path, created])
    }

    func testOpeningLoadingEntryWaitsForItsLoad() async throws {
        for succeeds in [true, false] {
            let list = makeList()
            let earlier = list.open(first)
            let later = list.open(first)
            try await waitForCalls(catalog.calls.count + 1)
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(list.entries.count, 1)
            let index = catalog.calls.count - 1
            XCTAssertEqual(catalog.folders.filter { $0 == first }.count, index + 1, "Opening again must not list again.")
            catalog.resume(index, succeeds ? .success(repository(first)) : .failure(CocoaError(.fileNoSuchFile)))
            let results = [await earlier.value, await later.value]
            let expected = succeeds ? list.entries.first?.id : nil
            XCTAssertEqual(results, [expected, expected])
            list.remove(list.entries[0].id)
        }
    }

    func testOpeningTwiceDuringRereadReturnsTheSameID() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        let earlier = list.open(first)
        let later = list.open(first)
        try await waitForCalls(3)
        catalog.resume(1, .success(repository(first)))
        catalog.resume(2, .success(repository(first)))
        let results = [await earlier.value, await later.value]
        XCTAssertEqual(results, [id, id])
    }

    func testReopeningFailedEntryLoadsAgainInPlace() async throws {
        let list = makeList()
        let task = list.open(first)
        try await waitForCalls(1)
        catalog.resume(0, .failure(CocoaError(.fileNoSuchFile)))
        _ = await task.value
        _ = try await opened(list, second)
        let failedID = list.entries[0].id

        let again = list.open(first)
        XCTAssertTrue(isLoading(list.entries[0]))
        XCTAssertEqual(list.entries.map(\.id).first, failedID)
        try await waitForCalls(3)
        catalog.resume(2, .success(repository(first)))
        let id = await again.value
        XCTAssertEqual(id, failedID)
        XCTAssertEqual(list.entries.map(\.id).first, failedID)
    }

    func testAnotherWorktreeOfAListedRepositoryReusesItsEntry() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        list.setExpanded(id, false)
        let linked = URL(fileURLWithPath: "/temporary/first-linked", isDirectory: true)

        let task = list.open(linked)
        XCTAssertEqual(list.entries.count, 2)
        try await waitForCalls(2)
        catalog.resume(1, .success(repository(linked, identity: first)))
        try await waitForCalls(3)
        XCTAssertEqual(list.entries.map(\.id), [id])
        XCTAssertTrue(list.entries[0].isExpanded)
        XCTAssertEqual(catalog.folders[2], first, "The listed entry is read again from its own folder.")
        XCTAssertEqual(saved()?.map(\.path), [first.path])

        catalog.resume(2, .success(repository(first, worktrees: [linked.path])))
        let reused = await task.value
        XCTAssertEqual(reused, id)
        XCTAssertEqual(loadedEntries(list.entries[0]), [first, linked])
    }

    func testOpeningTheConfirmedMainWorktreeReplacesTheEntrysFolder() async throws {
        let list = makeList()
        let linked = URL(fileURLWithPath: "/temporary/first-linked", isDirectory: true)
        let candidate = RepositoryWorktrees(
            openedFolder: linked, identity: repository(first).identity,
            entries: [GitWorktree(directory: first, isPrunable: false), GitWorktree(directory: linked, isPrunable: false)],
            mainLocation: .gitCandidate, newWorktree: .mainUnknown)
        let id = try await opened(list, linked, candidate)
        _ = try await opened(list, second)
        list.setExpanded(id, false)

        let task = list.open(first)
        try await waitForCalls(3)
        catalog.resume(2, .success(repository(first, worktrees: [linked.path])))
        let reused = await task.value
        XCTAssertEqual(reused, id)
        XCTAssertEqual(list.entries.map(\.id).first, id)
        XCTAssertEqual(list.entries.count, 2)
        XCTAssertEqual(list.entries[0].folder, first)
        XCTAssertEqual(list.entries[0].title, "first")
        XCTAssertTrue(list.entries[0].isExpanded)
        XCTAssertEqual(loadedEntries(list.entries[0]), [first, linked])
        guard case .loaded(let repository) = list.entries[0].contents else { return XCTFail("The entry must be loaded.") }
        XCTAssertEqual(repository.mainLocation, .confirmed)
        XCTAssertEqual(catalog.calls.count, 3, "The listed entry isn't read again from its old folder.")
        XCTAssertEqual(saved()?.map(\.path), [first.path, second.path])
        XCTAssertEqual(saved()?.first?.id, id)
    }

    func testLateResultsAreDiscarded() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        _ = list.open(first)
        let latest = list.open(first)
        try await waitForCalls(3)
        catalog.resume(2, .success(repository(first, worktrees: ["/temporary/latest"])))
        _ = await latest.value
        // The fake ignores cancellation, so the earlier read still returns a value.
        catalog.resume(1, .success(repository(first, worktrees: ["/temporary/stale"])))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(loadedEntries(list.entry(id))?.map(\.path), [first.path, "/temporary/latest"])

        let removed = list.open(second)
        try await waitForCalls(4)
        let secondID = list.entries[1].id
        list.remove(secondID)
        catalog.resume(3, .success(repository(second)))
        let result = await removed.value
        XCTAssertNil(result)
        XCTAssertEqual(list.entries.map(\.id), [id])
    }

    func testVersionIncreasesWhenTheListOrContentsChange() async throws {
        let list = makeList()
        var version = list.version
        func increased(_ label: String) {
            XCTAssertGreaterThan(list.version, version, label)
            version = list.version
        }
        let task = list.open(first)
        increased("add")
        try await waitForCalls(1)
        catalog.resume(0, .success(repository(first)))
        let loaded = await task.value
        let id = try XCTUnwrap(loaded)
        increased("load")
        let failing = list.open(second)
        increased("add")
        try await waitForCalls(2)
        catalog.resume(1, .failure(CocoaError(.fileNoSuchFile)))
        _ = await failing.value
        increased("failure")
        list.move(id, before: nil)
        increased("move")
        list.move(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        increased("move by offsets")
        list.remove(id)
        increased("remove")
    }

    // MARK: - Changing the list

    func testMoveChangesOrderAndSavesIt() async throws {
        let ids = [RepositoryID(), RepositoryID(), RepositoryID()]
        try save(ids.enumerated().map { SavedRepository(id: $1, path: "/temporary/\($0)", isExpanded: true) })
        let list = makeList()
        list.move(ids[2], before: ids[0])
        XCTAssertEqual(list.entries.map(\.id), [ids[2], ids[0], ids[1]])
        list.move(ids[2], before: nil)
        XCTAssertEqual(list.entries.map(\.id), [ids[0], ids[1], ids[2]])
        list.move(fromOffsets: IndexSet(integer: 0), toOffset: 2)
        XCTAssertEqual(list.entries.map(\.id), [ids[1], ids[0], ids[2]])
        XCTAssertEqual(saved()?.map(\.id), [ids[1], ids[0], ids[2]])
        XCTAssertEqual(makeList().entries.map(\.id), [ids[1], ids[0], ids[2]])
    }

    func testSetExpandedIsSaved() throws {
        let id = RepositoryID()
        try save([SavedRepository(id: id, path: first.path, isExpanded: true)])
        let list = makeList()
        list.setExpanded(id, false)
        XCTAssertEqual(list.entries.first?.isExpanded, false)
        XCTAssertEqual(saved()?.first?.isExpanded, false)
        XCTAssertEqual(makeList().entries.first?.isExpanded, false)
    }

    func testRemoveForgetsEntryAndCancelsItsLoad() async throws {
        let list = makeList()
        let kept = try await opened(list, first)
        let task = list.open(second)
        try await waitForCalls(2)
        list.remove(list.entries[1].id)
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertEqual(list.entries.map(\.id), [kept])
        XCTAssertEqual(saved()?.map(\.path), [first.path])
        catalog.resume(1, .success(repository(second)))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(list.entries.map(\.id), [kept])
    }

    func testRemovingDuringRereadFinishesOpenWithNil() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        let task = list.open(first)
        try await waitForCalls(2)
        list.remove(id)
        let result = await task.value
        XCTAssertNil(result)
    }

    func testRemovingWhileWaitingForLoadOfReopenedEntryFinishesOpenWithNil() async throws {
        let list = makeList()
        let earlier = list.open(first)
        let reopened = list.open(first)
        try await waitForCalls(1)
        list.remove(list.entries[0].id)
        let results = [await earlier.value, await reopened.value]
        XCTAssertEqual(results, [nil, nil])
    }

    func testShowReplacesOnlyTheSameLoadedRepository() async throws {
        let list = makeList()
        let id = try await opened(list, first)
        let created = "/temporary/first/.worktrees/x"
        list.show(repository(first, worktrees: [created]), in: id)
        XCTAssertEqual(loadedEntries(list.entry(id))?.map(\.path), [first.path, created])
        list.show(repository(second), in: id)
        XCTAssertEqual(loadedEntries(list.entry(id))?.map(\.path), [first.path, created])
        list.show(repository(first), in: RepositoryID())
        XCTAssertEqual(loadedEntries(list.entry(id))?.map(\.path), [first.path, created])

        let loading = list.open(second)
        try await waitForCalls(2)
        let secondID = list.entries[1].id
        list.show(repository(second), in: secondID)
        XCTAssertTrue(isLoading(list.entry(secondID)))
        catalog.resume(1, .success(repository(second)))
        _ = await loading.value
    }

    func testTargetForItemTellsRepositoriesApart() async throws {
        let list = makeList()
        let firstID = try await opened(list, first, repository(first, worktrees: ["/temporary/gone"], prunable: ["/temporary/gone"]))
        let secondID = try await opened(list, second, repository(second, worktrees: [first.path]))

        XCTAssertEqual(list.target(for: .worktree(firstID, first))?.repository.openedFolder, first)
        XCTAssertEqual(list.target(for: .worktree(secondID, first))?.repository.openedFolder, second)
        XCTAssertEqual(list.target(for: .newWorktree(secondID))?.repositoryID, secondID)
        XCTAssertNil(list.target(for: .worktree(firstID, URL(fileURLWithPath: "/temporary/gone", isDirectory: true))))
        XCTAssertNil(list.target(for: .newWorktree(RepositoryID())))
    }

    func testSessionRegistry() {
        let list = makeList()
        let repository = RepositoryID(), other = RepositoryID()
        let window = UUID(), another = UUID()
        XCTAssertFalse(list.hasSession(in: repository))
        list.setSession(SessionPlace(repository: repository, worktree: nil), window: window)
        list.setSession(SessionPlace(repository: repository, worktree: nil), window: another)
        XCTAssertTrue(list.hasSession(in: repository))
        XCTAssertFalse(list.hasSession(in: other))
        list.setSession(nil, window: window)
        XCTAssertTrue(list.hasSession(in: repository))
        list.setSession(SessionPlace(repository: other, worktree: nil), window: another)
        XCTAssertFalse(list.hasSession(in: repository))
        XCTAssertTrue(list.hasSession(in: other))
    }

    func testIsUsingAWorktreeInAnotherWindow() throws {
        let manager = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp/QuetzalTests-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("worktree", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let link = root.appendingPathComponent("link", isDirectory: true)
        try manager.createSymbolicLink(at: link, withDestinationURL: folder)
        let throughTmp = URL(fileURLWithPath: "/tmp/\(root.lastPathComponent)/worktree/", isDirectory: true)

        let list = makeList()
        let repository = RepositoryID()
        let window = UUID(), another = UUID()
        list.setSession(SessionPlace(repository: repository, worktree: link), window: window)
        XCTAssertFalse(list.isUsing(folder, otherThan: window), "A window's own registration doesn't count.")
        XCTAssertTrue(list.isUsing(folder, otherThan: another))
        XCTAssertTrue(list.isUsing(throughTmp, otherThan: another))
        XCTAssertFalse(list.isUsing(root, otherThan: another))

        list.setSession(SessionPlace(repository: repository, worktree: nil), window: window)
        XCTAssertFalse(list.isUsing(folder, otherThan: another), "A registration without a worktree doesn't count.")
        list.setSession(SessionPlace(repository: repository, worktree: throughTmp), window: window)
        XCTAssertTrue(list.isUsing(folder, otherThan: another))
        list.setSession(nil, window: window)
        XCTAssertFalse(list.isUsing(folder, otherThan: another))
    }

    // MARK: - Folders outside Git

    func testOpeningAFolderOutsideGitSelectsTheFolder() async throws {
        let list = makeList()
        let repositoryID = try await opened(list, first)
        let id = try await opened(list, second, RepositoryWorktrees(folderOutsideGit: second))
        XCTAssertEqual(list.entries.map(\.id), [repositoryID, id])
        XCTAssertEqual(list.openingTarget(of: id)?.item, .worktree(id, second))
        XCTAssertNil(list.target(for: .newWorktree(id)))
        XCTAssertEqual(list.openingTarget(of: repositoryID)?.item, .newWorktree(repositoryID))
        XCTAssertNil(list.openingTarget(of: RepositoryID()))
    }

    func testAFolderOutsideGitIsListedOnce() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        let notes = root.appendingPathComponent("notes", isDirectory: true)
        let child = notes.appendingPathComponent("child", isDirectory: true)
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("link", isDirectory: true)
        try manager.createSymbolicLink(at: link, withDestinationURL: notes)

        let list = makeList()
        let id = try await opened(list, notes, RepositoryWorktrees(folderOutsideGit: notes))
        for again in [notes, link] {
            list.setExpanded(id, false)
            let reopened = try await opened(list, again, RepositoryWorktrees(folderOutsideGit: notes))
            XCTAssertEqual(reopened, id)
            XCTAssertEqual(list.entries.map(\.id), [id])
            XCTAssertEqual(list.entries.map(\.isExpanded), [true])
            XCTAssertEqual(catalog.folders.last, notes)
        }
        let other = try await opened(list, child, RepositoryWorktrees(folderOutsideGit: child))
        XCTAssertEqual(list.entries.map(\.id), [id, other])
    }

    func testRestorationOfAFolderOutsideGit() async throws {
        let list = makeList()
        let id = try await opened(list, first, RepositoryWorktrees(folderOutsideGit: first))
        guard case .select(let target) = list.restoration(of: SavedSelection(repository: id, worktree: first.path)) else {
            return XCTFail("The folder must be selected.")
        }
        XCTAssertEqual(target.item, .worktree(id, first))
        guard case .nothing = list.restoration(of: SavedSelection(repository: id, worktree: nil)) else {
            return XCTFail("A folder outside Git has no New Worktree to select.")
        }
    }

    func testReadingAgainFollowsWhetherTheFolderIsARepository() async throws {
        let list = makeList()
        let id = try await opened(list, first, RepositoryWorktrees(folderOutsideGit: first))
        let other = try await opened(list, second)
        func isRepository() -> Bool? {
            guard case .loaded(let repository) = list.entry(id)?.contents else { return nil }
            return repository.isRepository
        }
        XCTAssertEqual(isRepository(), false)

        _ = try await opened(list, first)
        XCTAssertEqual(isRepository(), true)
        XCTAssertEqual(list.openingTarget(of: id)?.item, .newWorktree(id))
        XCTAssertEqual(list.entries.map(\.id), [id, other])

        _ = try await opened(list, first, RepositoryWorktrees(folderOutsideGit: first))
        XCTAssertEqual(isRepository(), false)
        XCTAssertEqual(list.openingTarget(of: id)?.item, .worktree(id, first))
        XCTAssertEqual(list.entries.map(\.id), [id, other])
    }

    func testAFolderOutsideGitIsSavedLikeARepository() async throws {
        let list = makeList()
        let id = try await opened(list, first, RepositoryWorktrees(folderOutsideGit: first))
        let data = try XCTUnwrap(store.data(forKey: RepositoryList.storageKey))
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(json.map { Set($0.keys) }, [["id", "path", "isExpanded"]])
        let relaunched = makeList()
        XCTAssertEqual(relaunched.entries.map(\.id), [id])
        XCTAssertEqual(relaunched.entries.map(\.folder), [first])
    }

    // MARK: - Restoring selections

    func testRestorationOfASavedSelection() async throws {
        let list = makeList()
        let missing = URL(fileURLWithPath: "/Users/example/Developer/quetzal", isDirectory: true)
        let linked = "/Users/example/Developer/quetzal-sidebar"
        let loading = list.open(missing)
        try await waitForCalls(1)
        let id = try XCTUnwrap(list.entries.first?.id)
        guard case .wait = list.restoration(of: SavedSelection(repository: id, worktree: linked)) else {
            return XCTFail("A loading repository must wait.")
        }
        // The folders don't exist, so URL(fileURLWithPath:) without isDirectory wouldn't match these paths.
        let worktree = GitWorktree(directory: URL(fileURLWithPath: linked, isDirectory: true), isPrunable: false)
        let gone = GitWorktree(directory: URL(fileURLWithPath: "/Users/example/Developer/gone", isDirectory: true), isPrunable: true)
        catalog.resume(0, .success(RepositoryWorktrees(
            openedFolder: missing, identity: repository(missing).identity,
            entries: [GitWorktree(directory: missing, isPrunable: false), worktree, gone],
            mainLocation: .confirmed,
            newWorktree: .available(defaultBranch: "main", repositoryPath: "example.invalid/owner/repo"))))
        _ = await loading.value

        let saved = SavedSelection(.existing(WorktreeSelection(worktree: worktree, repository: repository(missing)), id))
        XCTAssertEqual(saved, SavedSelection(repository: id, worktree: linked))
        guard case .select(let target) = list.restoration(of: saved) else { return XCTFail("The worktree must be selected.") }
        XCTAssertEqual(target.item, .worktree(id, worktree.directory))
        guard case .select(let newWorktree) = list.restoration(of: SavedSelection(repository: id, worktree: nil)) else {
            return XCTFail("New Worktree must be selected.")
        }
        XCTAssertEqual(newWorktree.item, .newWorktree(id))
        for nothing in [SavedSelection(repository: id, worktree: "/Users/example/Developer/other"),
                        SavedSelection(repository: id, worktree: gone.directory.path),
                        SavedSelection(repository: RepositoryID(), worktree: nil), .nothing] {
            guard case .nothing = list.restoration(of: nothing) else { return XCTFail("\(nothing) must select nothing.") }
        }

        let failing = list.open(second)
        try await waitForCalls(2)
        catalog.resume(1, .failure(CocoaError(.fileNoSuchFile)))
        _ = await failing.value
        guard case .nothing = list.restoration(of: SavedSelection(repository: list.entries[1].id, worktree: nil)) else {
            return XCTFail("A repository that can't be read must select nothing.")
        }
    }

    func testSavedSelectionFromTargetsAndSceneValues() throws {
        XCTAssertEqual(SavedSelection(nil), .nothing)
        let id = RepositoryID()
        let repository = repository(first)
        XCTAssertEqual(SavedSelection(.newWorktree(repository, id)), SavedSelection(repository: id, worktree: nil))
        XCTAssertEqual(SavedSelection(.existing(WorktreeSelection(worktree: repository.entries[0], repository: repository), id)),
                       SavedSelection(repository: id, worktree: first.path))

        let last = SavedSelection(repository: id, worktree: first.path)
        store.set(try JSONEncoder().encode(last), forKey: RepositoryList.lastSelectionKey)
        let list = makeList()
        let scene = SavedSelection(repository: RepositoryID(), worktree: nil)
        XCTAssertEqual(SavedSelection(sceneValue: scene.json, repositories: list), scene)
        XCTAssertEqual(SavedSelection(sceneValue: SavedSelection.nothing.json, repositories: list), .nothing)
        XCTAssertNil(SavedSelection(sceneValue: "{broken", repositories: list))
        XCTAssertEqual(SavedSelection(sceneValue: "", repositories: list), last)
        XCTAssertNil(SavedSelection(sceneValue: "", repositories: list), "Only the first unsaved window takes it.")
    }

    func testTakeLastSelectionReturnsTheValueReadAtCreationOnce() throws {
        XCTAssertNil(makeList().takeLastSelection())
        let last = SavedSelection(repository: RepositoryID(), worktree: nil)
        let list = makeList()
        list.saveLastSelection(last)
        XCTAssertNil(list.takeLastSelection(), "Saving doesn't change what this launch restores.")

        let relaunched = makeList()
        let newer = SavedSelection(repository: RepositoryID(), worktree: first.path)
        relaunched.saveLastSelection(newer)
        XCTAssertEqual(relaunched.takeLastSelection(), last)
        XCTAssertNil(relaunched.takeLastSelection())
        XCTAssertEqual(makeList().takeLastSelection(), newer)
    }

    private func waitForCondition(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw CodexFailure("Timed out waiting for the list.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
