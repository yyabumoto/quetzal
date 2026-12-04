import Foundation
import Observation

@MainActor @Observable
final class WorktreeSidebarModel {
    enum Contents {
        case empty
        case loading
        case loaded(RepositoryWorktrees)
        case failed(String)
    }

    let repositoryID = RepositoryID()
    private(set) var openedFolder: URL?
    private(set) var contents: Contents = .empty
    @ObservationIgnored private let list: @Sendable (URL) async throws -> RepositoryWorktrees
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation: UUID?

    init(list: @escaping @Sendable (URL) async throws -> RepositoryWorktrees = { try await GitWorktreeCatalog().list(in: $0) }) {
        self.list = list
    }

    /// onLoaded is called with the list when it loads, unless a later open or cancel replaced this one.
    @discardableResult
    func open(_ folder: URL, onLoaded: @escaping (RepositoryWorktrees) -> Void = { _ in }) -> Task<Void, Never> {
        task?.cancel()
        let current = UUID()
        generation = current
        openedFolder = folder
        contents = .loading
        let list = self.list
        let loading = Task {
            let result: Contents
            do {
                result = .loaded(try await list(folder))
            } catch {
                result = .failed(error.localizedDescription)
            }
            // 取り消しに応じずに値を返した読み込みも、世代で見分けて捨てる。
            guard !Task.isCancelled, generation == current else { return }
            contents = result
            task = nil
            if case .loaded(let repository) = result { onLoaded(repository) }
        }
        task = loading
        return loading
    }

    /// Replaces the loaded list with one read again from the same repository.
    func show(_ repository: RepositoryWorktrees) {
        guard case .loaded(let current) = contents, current.identity == repository.identity else { return }
        contents = .loaded(repository)
    }

    func cancel() {
        task?.cancel()
        task = nil
        generation = nil
    }
}
