import Foundation

nonisolated struct PluginPosition: Equatable, Sendable {
    let file: String
    /// nil when Lua doesn't give one, as for a file that can't be read.
    let line: Int?

    /// The file with the home folder as `~`, and the line if there is one.
    var text: String {
        let path = (file as NSString).abbreviatingWithTildeInPath
        return line.map { "\(path), line \($0)" } ?? path
    }
}

nonisolated struct PluginFailure: Error, Equatable, Sendable {
    /// nil when Lua doesn't give one, as for a memory error.
    let position: PluginPosition?
    let message: String

    var text: String { [position?.text, message].compactMap(\.self).joined(separator: "\n") }
}

/// What init.lua added with quetzal.command and quetzal.key.
nonisolated struct PluginDefinitions: Sendable {
    struct Command: Sendable {
        let name: String
        let title: String
        let function: Int32
        let position: PluginPosition?
    }

    struct Key: Sendable {
        let stroke: KeyStroke
        let command: String
        /// nil when the key names no place, so it works in the whole app.
        let places: Set<KeySurface>?
        let position: PluginPosition?
    }

    var commands: [Command] = []
    var keys: [Key] = []
}

/// Runs one plugin's Lua code on a thread of its own, one call at a time and in order. Nothing waits for that thread.
nonisolated final class PluginRuntime: @unchecked Sendable {
    /// Lua's deepest recursion doesn't fit in the 512 KB that a secondary thread gets by default.
    private static let stackSize = 8 << 20

    private let folder: URL
    private let loaded: @Sendable (Result<PluginDefinitions, PluginFailure>) -> Void
    private let failed: @Sendable (PluginFailure) -> Void
    private let condition = NSCondition()
    // Guarded by condition.
    private var calls: [Int32] = []
    private var isStopped = false
    // Used only on the plugin's thread.
    private var definitions = PluginDefinitions()

    /// Both closures run on the plugin's thread.
    init(folder: URL, loaded: @escaping @Sendable (Result<PluginDefinitions, PluginFailure>) -> Void,
         failed: @escaping @Sendable (PluginFailure) -> Void) {
        self.folder = folder
        self.loaded = loaded
        self.failed = failed
    }

    func start() {
        let thread = Thread { self.run() }
        thread.name = "Plugin \(folder.lastPathComponent)"
        thread.stackSize = Self.stackSize
        thread.start()
    }

    func call(_ function: Int32) {
        condition.withLock {
            guard !isStopped else { return }
            calls.append(function)
            condition.signal()
        }
    }

    /// Drops the waiting calls. A running one goes on, and the thread ends after it.
    func stop() {
        condition.withLock {
            isStopped = true
            calls = []
            condition.signal()
        }
    }

    private func nextCall() -> Int32? {
        condition.withLock {
            while calls.isEmpty, !isStopped { condition.wait() }
            return isStopped ? nil : calls.removeFirst()
        }
    }

    private func run() {
        let callbacks = PluginLuaCallbacks(context: Unmanaged.passUnretained(self).toOpaque(),
                                           addCommand: pluginAddCommand, addKey: pluginAddKey)
        guard let lua = PluginLuaCreate(callbacks) else {
            return loaded(.failure(PluginFailure(position: nil, message: "not enough memory")))
        }
        defer { PluginLuaClose(lua) }
        let file = folder.appending(path: "init.lua").path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: file) else {
            return loaded(.failure(PluginFailure(position: PluginPosition(file: file, line: nil), message: "init.lua is missing")))
        }
        var error = PluginLuaError()
        guard PluginLuaLoad(lua, folder.path(percentEncoded: false), file, &error) else {
            return loaded(.failure(PluginFailure(error)))
        }
        loaded(.success(definitions))
        while let function = nextCall() {
            autoreleasepool {
                if !PluginLuaRun(lua, function, &error) { failed(PluginFailure(error)) }
            }
        }
    }

    fileprivate func add(_ command: PluginDefinitions.Command) { definitions.commands.append(command) }
    fileprivate func add(_ key: PluginDefinitions.Key) { definitions.keys.append(key) }
}

/// Runs below Lua frames, so it reports a problem by its result and never raises a Lua error.
private nonisolated func pluginAddCommand(
    context: UnsafeMutableRawPointer, name: PluginLuaText, title: PluginLuaText, function: Int32,
    position: PluginLuaPosition, message: UnsafeMutablePointer<CChar>
) -> Bool {
    Unmanaged<PluginRuntime>.fromOpaque(context).takeUnretainedValue()
        .add(PluginDefinitions.Command(name: String(name), title: String(title), function: function,
                                       position: PluginPosition(position)))
    return true
}

/// Runs below Lua frames, so it reports a problem by its result and never raises a Lua error.
private nonisolated func pluginAddKey(
    context: UnsafeMutableRawPointer, key: PluginLuaText, command: PluginLuaText, places: UnsafePointer<PluginLuaText>?,
    placeCount: Int, position: PluginLuaPosition, message: UnsafeMutablePointer<CChar>
) -> Bool {
    let name = String(key)
    guard let stroke = KeyStroke(name: name) else {
        strlcpy(message, "“\(name)” isn't a key", Int(PluginLuaMessageSize))
        return false
    }
    var surfaces: Set<KeySurface>?
    if let places {
        surfaces = []
        for place in UnsafeBufferPointer(start: places, count: placeCount) {
            let name = String(place)
            guard let surface = KeySurface(rawValue: name) else {
                strlcpy(message, "“\(name)” isn't a place", Int(PluginLuaMessageSize))
                return false
            }
            surfaces?.insert(surface)
        }
    }
    Unmanaged<PluginRuntime>.fromOpaque(context).takeUnretainedValue()
        .add(PluginDefinitions.Key(stroke: stroke, command: String(command), places: surfaces,
                                   position: PluginPosition(position)))
    return true
}

private extension String {
    nonisolated init(_ text: PluginLuaText) {
        self.init(decoding: UnsafeRawBufferPointer(start: text.bytes, count: text.length), as: UTF8.self)
    }
}

private extension PluginPosition {
    nonisolated init?(_ position: PluginLuaPosition) {
        guard let file = position.file else { return nil }
        self.init(file: String(cString: file), line: position.line > 0 ? Int(position.line) : nil)
    }
}

private extension PluginFailure {
    nonisolated init(_ error: PluginLuaError) {
        self.init(position: PluginPosition(error.position), message: String(error.message))
    }
}
