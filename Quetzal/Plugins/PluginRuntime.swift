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

/// What init.lua added with quetzal.command, quetzal.key, and quetzal.on.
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
        let arguments: JSON
        let position: PluginPosition?
    }

    struct Handler: Sendable {
        let event: PluginEvent.Name
        let function: Int32
    }

    var commands: [Command] = []
    var keys: [Key] = []
    /// In the order of the quetzal.on calls.
    var handlers: [Handler] = []
}

/// One run of a plugin's command or of its function for an event, with the window and conversation that it acts on.
nonisolated struct PluginCall: Sendable {
    let function: Int32
    let scene: CommandScene
    let conversation: CommandConversation?
    /// nil for a command.
    var event: PluginEvent?
}

/// One ctx:invoke of a call.
nonisolated struct PluginOperation: Sendable {
    let command: String
    let arguments: JSON
    let call: PluginCall
}

/// The error that ctx:invoke raises.
nonisolated struct PluginInvocationError: Error, Equatable {
    /// The raw value is the code that plugins get.
    enum Code: String {
        case unknownCommand = "unknown-command", invalidArguments = "invalid-arguments", unavailable
        case targetGone = "target-gone", cancelled, failed, reloaded
    }

    static let reloaded = Self(code: .reloaded, message: "The plugins were reloaded.")

    let code: Code
    let message: String

    fileprivate var json: JSON { .object(["code": .string(code.rawValue), "message": .string(message)]) }
}

/// Runs one plugin's Lua code on a thread of its own, one call at a time and in order. Nothing waits for that thread.
nonisolated final class PluginRuntime: @unchecked Sendable {
    /// Lua's deepest recursion doesn't fit in the 512 KB that a secondary thread gets by default.
    private static let stackSize = 8 << 20

    private let folder: URL
    private let loaded: @Sendable (Result<PluginDefinitions, PluginFailure>) -> Void
    private let failed: @Sendable (PluginFailure, PluginEvent.Name?) -> Void
    private let startOperation: @Sendable (PluginOperation) -> Void
    /// Only the plugin's thread waits for it.
    private let condition = NSCondition()
    // Guarded by condition.
    private var calls: [PluginCall] = []
    private var isStopped = false
    /// The result of the operation in progress. nil until it has arrived.
    private var result: Result<JSON, PluginInvocationError>?
    // Used only on the plugin's thread.
    private var definitions = PluginDefinitions()
    private var runningCall: PluginCall?
    /// What PluginLua.c reads after an operation, kept until the next one.
    private var luaResult: PluginLuaValues?

    /// The closures run on the plugin's thread. failed gets the event of the call, or nil for a command. invoke starts an
    /// operation without waiting for it, and finish ends it.
    init(folder: URL, loaded: @escaping @Sendable (Result<PluginDefinitions, PluginFailure>) -> Void,
         failed: @escaping @Sendable (PluginFailure, PluginEvent.Name?) -> Void,
         invoke: @escaping @Sendable (PluginOperation) -> Void) {
        self.folder = folder
        self.loaded = loaded
        self.failed = failed
        startOperation = invoke
    }

    func start() {
        let thread = Thread { self.run() }
        thread.name = "Plugin \(folder.lastPathComponent)"
        thread.stackSize = Self.stackSize
        thread.start()
    }

    func call(_ call: PluginCall) {
        condition.withLock {
            guard !isStopped else { return }
            calls.append(call)
            condition.signal()
        }
    }

    /// Ends the wait of the operation in progress. Does nothing after stop.
    func finish(_ result: Result<JSON, PluginInvocationError>) {
        condition.withLock {
            guard !isStopped else { return }
            self.result = result
            condition.signal()
        }
    }

    /// Drops the waiting calls. A running one goes on, but its operations fail, also one that it waits for. The thread
    /// ends after it.
    func stop() {
        condition.withLock {
            isStopped = true
            calls = []
            condition.signal()
        }
    }

    private func nextCall() -> PluginCall? {
        condition.withLock {
            while calls.isEmpty, !isStopped { condition.wait() }
            return isStopped ? nil : calls.removeFirst()
        }
    }

    private func run() {
        let callbacks = PluginLuaCallbacks(context: Unmanaged.passUnretained(self).toOpaque(),
                                           addCommand: pluginAddCommand, addKey: pluginAddKey,
                                           addHandler: pluginAddHandler, invoke: pluginInvoke)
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
        while let call = nextCall() {
            runningCall = call
            autoreleasepool {
                let event = call.event.map { PluginLuaValues($0.values) }
                let succeeded = withExtendedLifetime(event) { PluginLuaRun(lua, call.function, event?.start, &error) }
                if !succeeded { failed(PluginFailure(error), call.event?.name) }
            }
            runningCall = nil
        }
    }

    private func perform(_ command: String, _ arguments: UnsafeBufferPointer<PluginLuaValue>) -> Result<JSON, PluginInvocationError> {
        let isStopped = condition.withLock {
            result = nil
            return self.isStopped
        }
        guard !isStopped, let runningCall else { return .failure(.reloaded) }
        do {
            let arguments = try PluginValueReader.arguments(arguments)
            startOperation(PluginOperation(command: command, arguments: arguments, call: runningCall))
        } catch {
            return .failure(PluginInvocationError(code: .invalidArguments, message: error.reason))
        }
        return condition.withLock {
            while true {
                if self.isStopped { return .failure(.reloaded) }
                if let result { return result }
                condition.wait()
            }
        }
    }

    /// Returns whether the command succeeded, and its result or the error for PluginLua.c.
    fileprivate func invoke(_ command: String, _ arguments: UnsafeBufferPointer<PluginLuaValue>)
        -> (succeeded: Bool, values: UnsafePointer<PluginLuaValue>) {
        // One call can run any number of operations.
        autoreleasepool {
            let result = perform(command, arguments)
            let values: PluginLuaValues
            let succeeded: Bool
            switch result {
            case .success(let json): (values, succeeded) = (PluginLuaValues(json), true)
            case .failure(let error): (values, succeeded) = (PluginLuaValues(error.json), false)
            }
            luaResult = values
            return (succeeded, values.start)
        }
    }

    fileprivate func add(_ command: PluginDefinitions.Command) { definitions.commands.append(command) }
    fileprivate func add(_ key: PluginDefinitions.Key) { definitions.keys.append(key) }
    fileprivate func add(_ handler: PluginDefinitions.Handler) { definitions.handlers.append(handler) }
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
    placeCount: Int, arguments: UnsafePointer<PluginLuaValue>, argumentCount: Int, position: PluginLuaPosition,
    message: UnsafeMutablePointer<CChar>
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
    let converted: JSON
    do {
        converted = try PluginValueReader.arguments(UnsafeBufferPointer(start: arguments, count: argumentCount))
    } catch {
        strlcpy(message, error.reason, Int(PluginLuaMessageSize))
        return false
    }
    Unmanaged<PluginRuntime>.fromOpaque(context).takeUnretainedValue()
        .add(PluginDefinitions.Key(stroke: stroke, command: String(command), places: surfaces, arguments: converted,
                                   position: PluginPosition(position)))
    return true
}

/// Runs below Lua frames, so it reports a problem by its result and never raises a Lua error.
private nonisolated func pluginAddHandler(
    context: UnsafeMutableRawPointer, event: PluginLuaText, function: Int32, message: UnsafeMutablePointer<CChar>
) -> Bool {
    let name = String(event)
    guard let event = PluginEvent.Name(rawValue: name) else {
        strlcpy(message, "“\(name)” isn't an event", Int(PluginLuaMessageSize))
        return false
    }
    Unmanaged<PluginRuntime>.fromOpaque(context).takeUnretainedValue()
        .add(PluginDefinitions.Handler(event: event, function: function))
    return true
}

/// Runs below Lua frames, so it reports a problem by its result and never raises a Lua error.
private nonisolated func pluginInvoke(
    context: UnsafeMutableRawPointer, command: PluginLuaText, arguments: UnsafePointer<PluginLuaValue>, argumentCount: Int,
    result: UnsafeMutablePointer<UnsafePointer<PluginLuaValue>?>
) -> Bool {
    let (succeeded, values) = Unmanaged<PluginRuntime>.fromOpaque(context).takeUnretainedValue()
        .invoke(String(command), UnsafeBufferPointer(start: arguments, count: argumentCount))
    result.pointee = values
    return succeeded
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
