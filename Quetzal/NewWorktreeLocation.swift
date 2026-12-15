import Foundation

/// Where new worktrees are created.
nonisolated enum NewWorktreeLocation: Equatable, Sendable {
    /// Each repository gets its own folder in root.
    case perRepository(root: URL)
    /// Worktrees of all repositories are created directly in this folder.
    case chosen(URL)

    /// The UserDefaults key of the chosen folder's path. Empty or missing means the default location.
    static let key = "NewWorktreeFolder"
    /// ~/.quetzal/worktrees
    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".quetzal/worktrees", isDirectory: true)

    /// A value that isn't an absolute path gives the default location.
    init(saved: String) {
        self = saved.hasPrefix("/") ? .chosen(URL(fileURLWithPath: saved, isDirectory: true))
                                    : .perRepository(root: Self.defaultRoot)
    }

    var isChosen: Bool {
        if case .chosen = self { return true }
        return false
    }

    /// The folder Settings shows: root or the chosen folder.
    var folder: URL {
        switch self {
        case .perRepository(let root): root
        case .chosen(let folder): folder
        }
    }

    /// The folder that will hold a repository's new worktree.
    func folder(for repositoryPath: String) -> URL {
        switch self {
        case .perRepository(let root): root.appendingPathComponent(repositoryPath, isDirectory: true)
        case .chosen(let folder): folder
        }
    }

    /// Throws NewWorktreeError.folderMissing when the chosen folder is missing or isn't a folder.
    /// The default location always passes, because Git creates its missing folders.
    /// Reads the file system synchronously, so call it off the main actor.
    func checkFolder() throws {
        guard case .chosen(let folder) = self else { return }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw NewWorktreeError.folderMissing(folder)
        }
    }

    /// `<host>/<path>` from origin's URL, or `local/<main worktree's folder name>` when it gives no usable host and path.
    static func repositoryPath(origin: String?, main: URL) -> String {
        origin.flatMap(remotePath) ?? "local/\(main.lastPathComponent)"
    }

    /// `<host>/<path>` without the user name, the port, and a trailing `.git`. nil when url gives no usable host and path.
    private static func remotePath(_ url: String) -> String? {
        let host: Substring, path: Substring
        if let separator = url.range(of: "://") {
            let scheme = url[..<separator.lowerBound]
            // A colon before "://" means a remote helper, such as codecommit::<region>://<repository>.
            guard scheme.lowercased() != "file", !scheme.contains(":") else { return nil }
            let rest = url[separator.upperBound...]
            let end = rest.firstIndex(of: "/") ?? rest.endIndex
            let address = rest[..<end].split(separator: "@", omittingEmptySubsequences: false).last ?? ""
            host = address.prefix { $0 != ":" }
            path = rest[end...]
        } else {
            // Git reads <host>:<path> only when no slash comes before the first colon; otherwise it's a local path.
            guard let colon = url.firstIndex(of: ":") else { return nil }
            let address = url[..<colon]
            guard !address.contains("/"), !address.contains("[") else { return nil }
            host = address.split(separator: "@", omittingEmptySubsequences: false).last ?? ""
            path = url[url.index(after: colon)...]
            // <transport>::<address>
            guard !path.hasPrefix(":") else { return nil }
        }
        var parts = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        if let last = parts.last, last.hasSuffix(".git") {
            parts[parts.count - 1] = String(last.dropLast(4))
            if parts.last == "", parts.count > 1 { parts.removeLast() }
        }
        let isHost = host.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || "._-".unicodeScalars.contains($0)
        }
        let all = [host.lowercased()] + parts
        guard isHost, all.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".."
                && !part.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }) else { return nil }
        return all.joined(separator: "/")
    }
}

nonisolated extension URL {
    /// The path with the home folder shown as "~".
    var abbreviatedPath: String { (path as NSString).abbreviatingWithTildeInPath }
}
