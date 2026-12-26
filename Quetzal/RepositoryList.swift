import Foundation
import Observation
import SwiftUI

nonisolated struct RepositoryID: Hashable, Codable, Sendable {
    let rawValue: UUID

    init(_ rawValue: UUID = UUID()) {
        self.rawValue = rawValue
    }
}

/// What UserDefaults stores for each repository, in sidebar order.
nonisolated struct SavedRepository: Codable, Equatable, Sendable {
    let id: RepositoryID
    let path: String
    var isExpanded: Bool
}

/// A window's selection as saved in scene storage. repository == nil means nothing was selected.
nonisolated struct SavedSelection: Codable, Equatable, Sendable {
    let repository: RepositoryID?
    /// GitWorktree.directory.path of the selected worktree. nil selects New Worktree.
    /// Compared as a string with GitWorktree.directory.path, never turned back into a URL.
    let worktree: String?
    /// The session row selected under the worktree. Missing in values saved before sessions were listed.
    let session: SessionID?

    static let nothing = SavedSelection(repository: nil, worktree: nil)

    init(repository: RepositoryID?, worktree: String?, session: SessionID? = nil) {
        self.repository = repository
        self.worktree = worktree
        self.session = session
    }

    init(_ target: WorkTarget?, session: SessionID? = nil) {
        switch target {
        case nil: self.init(repository: nil, worktree: nil)
        case .existing(let selection, let id):
            self.init(repository: id, worktree: selection.worktree.directory.path, session: session)
        case .newWorktree(_, let id): self.init(repository: id, worktree: nil)
        }
    }

    /// The value written to scene storage.
    var json: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}

extension SavedSelection {
    /// The selection a window restores from its scene storage value. "" means the window saved nothing yet,
    /// so it takes the selection last saved by any window, once per launch. nil when there is nothing to restore
    /// or the value can't be read.
    @MainActor init?(sceneValue: String, repositories: RepositoryList) {
        if sceneValue.isEmpty {
            guard let last = repositories.takeLastSelection() else { return nil }
            self = last
        } else {
            guard let saved = try? JSONDecoder().decode(SavedSelection.self, from: Data(sceneValue.utf8)) else { return nil }
            self = saved
        }
    }
}

/// Where a window is starting a session.
nonisolated struct SessionPlace: Equatable, Sendable {
    let repository: RepositoryID
    /// The worktree folder. nil while a new worktree isn't created yet.
    let worktree: URL?
}

/// One choice of a target in a window. id differs for every choice, so choosing the same target again
/// after another window saved LastSelection writes it again.
nonisolated struct SelectionChoice: Equatable, Sendable {
    let selection: SavedSelection
    let id: UUID
}

enum SelectionRestoration {
    /// The repository is still loading. Try again when it changes.
    case wait
    case select(WorkTarget)
    case nothing
}

@MainActor @Observable
final class RepositoryEntry: Identifiable {
    enum Contents {
        case loading
        case loaded(RepositoryWorktrees)
        case failed(String)
    }

    let id: RepositoryID
    fileprivate(set) var folder: URL
    var title: String { folder.lastPathComponent }
    /// Change it with RepositoryList.setExpanded, which saves it.
    fileprivate(set) var isExpanded: Bool
    fileprivate(set) var contents: Contents = .loading

    @ObservationIgnored fileprivate var load: Task<Void, Never>?
    @ObservationIgnored fileprivate var generation: UUID?
    @ObservationIgnored fileprivate var waiters: [CheckedContinuation<Void, Never>] = []
    /// Set on an entry that open added, until its first load finishes.
    @ObservationIgnored fileprivate var checksDuplicate = false
    /// The listed entry of the same repository that replaced this one.
    @ObservationIgnored fileprivate var replacement: RepositoryEntry?

    fileprivate init(id: RepositoryID, folder: URL, isExpanded: Bool) {
        self.id = id
        self.folder = folder
        self.isExpanded = isExpanded
    }
}

@MainActor @Observable
final class RepositoryList {
    static let storageKey = "Repositories"
    static let lastSelectionKey = "LastSelection"

    private(set) var entries: [RepositoryEntry] = []
    /// Increases whenever entries, their order, or any entry's contents change. Windows watch it to re-evaluate
    /// removed repositories and a waiting restoration.
    private(set) var version = 0

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let list: @Sendable (URL) async throws -> RepositoryWorktrees
    @ObservationIgnored private var loadedSaved = false
    @ObservationIgnored private var sessions: [UUID: SessionPlace] = [:]
    @ObservationIgnored private var lastSelection: SavedSelection?

    init(store: UserDefaults = .standard,
         list: @escaping @Sendable (URL) async throws -> RepositoryWorktrees = { try await GitWorktreeCatalog().list(in: $0) }) {
        self.store = store
        self.list = list
        // Unreadable data starts an empty list and stays stored until the list is changed.
        if let data = store.data(forKey: Self.storageKey),
           let saved = try? JSONDecoder().decode([SavedRepository].self, from: data) {
            entries = saved.filter { $0.path.hasPrefix("/") }.map {
                RepositoryEntry(id: $0.id, folder: URL(fileURLWithPath: $0.path, isDirectory: true), isExpanded: $0.isExpanded)
            }
        }
        if let data = store.data(forKey: Self.lastSelectionKey) {
            lastSelection = try? JSONDecoder().decode(SavedSelection.self, from: data)
        }
    }

    /// Starts loading every saved repository once. Later calls do nothing.
    func loadSaved() {
        guard !loadedSaved else { return }
        loadedSaved = true
        for entry in entries where entry.load == nil {
            if case .loading = entry.contents { startLoading(entry) }
        }
    }

    /// Adds folder to the bottom, expanded, or reuses the listed entry when it is the same folder or the same repository.
    /// A reused entry is expanded. A loaded entry is read again and keeps showing its list until the new one arrives;
    /// a failed entry is read again from loading; an entry that is still loading isn't restarted, and the open waits
    /// for that load.
    /// The task finishes when the entry has no load in flight (including reads started later and lists replaced by
    /// show), and returns the entry's ID if it is still listed and loaded, or nil if it failed or was removed.
    @discardableResult
    func open(_ folder: URL) -> Task<RepositoryID?, Never> {
        let path = Self.normalized(folder)
        let entry: RepositoryEntry
        if let listed = entries.first(where: { Self.normalized($0.folder) == path }) {
            entry = listed
            setExpanded(entry.id, true)
            switch entry.contents {
            case .loading: if entry.load == nil { startLoading(entry) }
            case .loaded, .failed: startLoading(entry)
            }
        } else {
            entry = RepositoryEntry(id: RepositoryID(), folder: folder, isExpanded: true)
            entry.checksDuplicate = true
            entries.append(entry)
            changed()
            startLoading(entry)
        }
        return Task { await self.settled(entry) }
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        entries.move(fromOffsets: source, toOffset: destination)
        changed()
    }

    /// Moves id to just before target, or to the bottom when target is nil.
    func move(_ id: RepositoryID, before target: RepositoryID?) {
        guard id != target, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries.remove(at: index)
        let destination = target.flatMap { target in entries.firstIndex { $0.id == target } } ?? entries.endIndex
        entries.insert(entry, at: destination)
        changed()
    }

    func setExpanded(_ id: RepositoryID, _ isExpanded: Bool) {
        guard let entry = entry(id), entry.isExpanded != isExpanded else { return }
        entry.isExpanded = isExpanded
        save()
    }

    /// Removes the entry from the list and cancels its load. Never touches the folder.
    func remove(_ id: RepositoryID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries.remove(at: index)
        stopLoading(entry)
        changed()
        resumeWaiters(of: entry)
    }

    /// Replaces the loaded list of id with one read again from the same repository.
    func show(_ repository: RepositoryWorktrees, in id: RepositoryID) {
        guard let entry = entry(id), case .loaded(let current) = entry.contents,
              current.identity == repository.identity else { return }
        stopLoading(entry)
        entry.contents = .loaded(repository)
        version += 1
        resumeWaiters(of: entry)
    }

    func entry(_ id: RepositoryID) -> RepositoryEntry? {
        entries.first { $0.id == id }
    }

    func target(for item: WorktreeListItem) -> WorkTarget? {
        guard let entry = entry(item.repository), case .loaded(let repository) = entry.contents else { return nil }
        return repository.target(for: item, in: entry.id)
    }

    /// What opening id selects. nil unless it is loaded.
    func openingTarget(of id: RepositoryID) -> WorkTarget? {
        guard case .loaded(let repository) = entry(id)?.contents else { return nil }
        return repository.openingTarget(in: id)
    }

    func restoration(of saved: SavedSelection) -> SelectionRestoration {
        guard let id = saved.repository, let entry = entry(id) else { return .nothing }
        switch entry.contents {
        case .loading:
            return .wait
        case .failed:
            return .nothing
        case .loaded(let repository):
            guard let path = saved.worktree else {
                return repository.target(for: .newWorktree(id), in: id).map { .select($0) } ?? .nothing
            }
            guard let worktree = repository.entries.first(where: { $0.directory.path == path && !$0.isPrunable }) else {
                return .nothing
            }
            return .select(.existing(WorktreeSelection(worktree: worktree, repository: repository), id))
        }
    }

    /// Writes the selection a window last saved. Doesn't change what takeLastSelection returns.
    func saveLastSelection(_ selection: SavedSelection) {
        guard let data = try? JSONEncoder().encode(selection) else { return }
        store.set(data, forKey: Self.lastSelectionKey)
    }

    /// The LastSelection read from the store when this list was created. Returns it on the first call only,
    /// nil afterwards and when nothing was stored.
    func takeLastSelection() -> SavedSelection? {
        defer { lastSelection = nil }
        return lastSelection
    }

    /// Window registry of where a window is starting a session. nil clears the window's registration.
    func setSession(_ place: SessionPlace?, window: UUID) {
        sessions[window] = place
    }

    /// Whether any window is starting a session in the repository.
    func hasSession(in repository: RepositoryID) -> Bool {
        sessions.values.contains { $0.repository == repository }
    }

    /// Whether a window other than window is starting a session in the worktree folder. Paths are compared after resolving
    /// symbolic links and standardizing.
    func isUsing(_ worktree: URL, otherThan window: UUID) -> Bool {
        let folder = Self.comparable(worktree)
        return sessions.contains { $0.key != window && $0.value.worktree.map(Self.comparable) == folder }
    }

    private static func comparable(_ folder: URL) -> String {
        folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private func startLoading(_ entry: RepositoryEntry) {
        entry.load?.cancel()
        let generation = UUID()
        entry.generation = generation
        if case .failed = entry.contents {
            entry.contents = .loading
            version += 1
        }
        let list = self.list, folder = entry.folder
        entry.load = Task {
            let result: RepositoryEntry.Contents
            do {
                result = .loaded(try await list(folder))
            } catch {
                result = .failed(error.localizedDescription)
            }
            // A load that returns without honoring cancellation is told apart by its generation.
            guard entry.generation == generation else { return }
            finishLoading(entry, with: result)
        }
    }

    private func finishLoading(_ entry: RepositoryEntry, with result: RepositoryEntry.Contents) {
        entry.load = nil
        entry.generation = nil
        let checksDuplicate = entry.checksDuplicate
        entry.checksDuplicate = false
        if checksDuplicate, case .loaded(let repository) = result,
           let listed = entries.first(where: { $0 !== entry && $0.loadedIdentity == repository.identity }) {
            // Another worktree folder of a listed repository keeps the listed entry. The main worktree is found
            // from the opened folder, so the listed entry is read again from its own folder, unless the opened
            // folder confirms a main worktree the listed folder couldn't: then the entry takes that folder and list.
            entry.replacement = listed
            entries.removeAll { $0 === entry }
            setExpanded(listed.id, true)
            if repository.mainLocation == .confirmed, listed.loadedMainLocation != .confirmed {
                stopLoading(listed)
                listed.folder = entry.folder
                listed.contents = .loaded(repository)
                changed()
                resumeWaiters(of: listed)
            } else {
                startLoading(listed)
                changed()
            }
            resumeWaiters(of: entry)
            return
        }
        entry.contents = result
        version += 1
        resumeWaiters(of: entry)
    }

    private func stopLoading(_ entry: RepositoryEntry) {
        entry.load?.cancel()
        entry.load = nil
        entry.generation = nil
    }

    private func settled(_ opened: RepositoryEntry) async -> RepositoryID? {
        var entry = opened
        while true {
            while entry.load != nil {
                await withCheckedContinuation { entry.waiters.append($0) }
            }
            guard let replacement = entry.replacement else { break }
            entry = replacement
        }
        guard entries.contains(where: { $0 === entry }), case .loaded = entry.contents else { return nil }
        return entry.id
    }

    private func resumeWaiters(of entry: RepositoryEntry) {
        let waiters = entry.waiters
        entry.waiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func changed() {
        version += 1
        save()
    }

    private func save() {
        let saved = entries.map { SavedRepository(id: $0.id, path: $0.folder.path, isExpanded: $0.isExpanded) }
        guard let data = try? JSONEncoder().encode(saved) else { return }
        store.set(data, forKey: Self.storageKey)
    }

    private static func normalized(_ folder: URL) -> String {
        folder.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

private extension RepositoryEntry {
    var loadedIdentity: OpenedFolderIdentity? {
        guard case .loaded(let repository) = contents else { return nil }
        return repository.identity
    }

    var loadedMainLocation: MainWorktreeLocation? {
        guard case .loaded(let repository) = contents else { return nil }
        return repository.mainLocation
    }
}
