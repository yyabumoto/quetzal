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

@MainActor @Observable
final class RepositoryEntry: Identifiable {
    enum Contents {
        case loading
        case loaded(RepositoryWorktrees)
        case failed(String)
    }

    let id: RepositoryID
    let folder: URL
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

    private(set) var entries: [RepositoryEntry] = []
    /// Increases whenever entries, their order, or any entry's contents change. Windows watch it to re-evaluate
    /// removed repositories and a waiting restoration.
    private(set) var version = 0

    @ObservationIgnored private let store: UserDefaults
    @ObservationIgnored private let list: @Sendable (URL) async throws -> RepositoryWorktrees
    @ObservationIgnored private var loadedSaved = false
    @ObservationIgnored private var sessions: [UUID: RepositoryID] = [:]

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

    /// Window registry of where a session runs. repository nil clears the window's registration.
    func setSession(in repository: RepositoryID?, window: UUID) {
        sessions[window] = repository
    }

    func hasSession(in repository: RepositoryID) -> Bool {
        sessions.values.contains(repository)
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
            // Another worktree folder of a listed repository: keep the listed entry, read from its own folder,
            // because the main worktree is found from the opened folder.
            entry.replacement = listed
            entries.removeAll { $0 === entry }
            setExpanded(listed.id, true)
            startLoading(listed)
            changed()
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
    var loadedIdentity: GitRepositoryIdentity? {
        guard case .loaded(let repository) = contents else { return nil }
        return repository.identity
    }
}
