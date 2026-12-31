import XCTest
@testable import Quetzal

@MainActor
final class PluginHostTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appending(path: "plugins", directoryHint: .isDirectory) }
    private var registry: CommandRegistry!
    private var host: PluginHost!
    private let scene = CommandScene(.mainWindow)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "PluginHostTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: URL(filePath: holdFile))
        registry = CommandRegistry()
        host = PluginHost(folder: folder, registry: registry)
        try registry.registerBuiltIns(CommandContribution(commands: host.builtInCommands))
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: root)
        // Ends the threads of the plugins that are still loaded.
        host.reload()
    }

    func testCommandAndKeyWorkAfterLoading() async throws {
        try write("review", """
        quetzal.command("open", { title = "Open Review", run = function(ctx) \(append("type(ctx)")) end })
        quetzal.key("cmd-shift-r", "open")
        """)
        host.reload()
        try await waitUntil { self.registered("review") }
        XCTAssertTrue(route("cmd-shift-r"))
        XCTAssertTrue(route("cmd-shift-r", focus: KeyContext(scene: .settingsWindow, surface: .other), in: CommandScene(.settingsWindow)))
        try await waitForLog("table\ntable\n")
        XCTAssertEqual(host.errors, [])
    }

    func testKeyWorksOnlyInItsPlaces() async throws {
        try write("review", """
        quetzal.command("open", { title = "Open", run = function() end })
        quetzal.key("j", "open", { place = "sidebar" })
        quetzal.key("k", "open", { place = { "transcript", "read-only-text" } })
        """)
        host.reload()
        try await waitUntil { self.registered("review") }
        XCTAssertTrue(route("j", surface: .sidebar))
        XCTAssertFalse(route("j", surface: .transcript))
        XCTAssertTrue(route("k", surface: .transcript))
        XCTAssertTrue(route("k", surface: .readOnlyText))
        XCTAssertFalse(route("k", surface: .sidebar))
    }

    func testKeyCanRunABuiltInCommand() async throws {
        try write("review", #"quetzal.key("cmd-shift-r", "quetzal.plugins.reload")"#)
        host.reload()
        try await waitUntil { self.registered("review") }
        try FileManager.default.removeItem(at: folder.appending(path: "review"))
        XCTAssertTrue(route("cmd-shift-r"))
        XCTAssertFalse(registered("review"))
    }

    func testCallsToAPluginRunInOrderWithoutOverlapping() async throws {
        try write("review", """
        local count = 0
        quetzal.command("run", { title = "Run", run = function()
          count = count + 1
          local call = count
          \(append("'start ' .. call"))
          os.execute("sleep 0.05")
          \(append("'end ' .. call"))
        end })
        """)
        host.reload()
        try await waitUntil { self.registered("review") }
        for _ in 0..<3 { invoke("review.run") }
        try await waitForLog("start 1\nend 1\nstart 2\nend 2\nstart 3\nend 3\n")
    }

    func testBusyPluginDelaysNeitherTheMainThreadNorOtherPlugins() async throws {
        try write("a-endless", "\(waitForRelease)")
        try write("busy", """
        quetzal.command("run", { title = "Run", run = function() \(waitForRelease) end })
        """)
        try write("review", command("run", append("'review'")))
        host.reload()
        try await waitUntil { self.registered("busy") && self.registered("review") }
        invoke("busy.run")
        invoke("review.run")
        try await waitForLog("review\n")
        XCTAssertFalse(registered("a-endless"))

        // Reloading works while init.lua and a call never end.
        try write("a-endless", command("run", append("'reloaded'")))
        host.reload()
        try await waitUntil { self.registered("a-endless") }
        invoke("a-endless.run")
        try await waitForLog("review\nreloaded\n")
        try release()
    }

    func testReloadAppliesEditsAndDropsDeletedPlugins() async throws {
        try write("edited", command("run", append("'old'")))
        try write("deleted", command("run", ""))
        host.reload()
        try await waitUntil { self.registered("edited") && self.registered("deleted") }
        try write("edited", command("run", append("'new'")))
        try FileManager.default.removeItem(at: folder.appending(path: "deleted"))
        XCTAssertEqual(registry.invoke(CommandInvocation(id: PluginHost.reloadCommand, arguments: NoArguments()), in: scene), .performed)
        XCTAssertFalse(registered("deleted"))
        try await waitUntil { self.registered("edited") }
        invoke("edited.run")
        try await waitForLog("new\n")
        XCTAssertFalse(registered("deleted"))
    }

    func testReloadDropsWaitingCallsAndErrorsOfRunningOnes() async throws {
        try write("review", """
        quetzal.command("run", { title = "Run", run = function()
          \(append("'started'"))
          \(waitForRelease)
          \(append("'finished'"))
          error("late")
        end })
        """)
        host.reload()
        try await waitUntil { self.registered("review") }
        invoke("review.run")
        invoke("review.run")
        try await waitForLog("started\n")
        host.reload()
        try await waitUntil { self.registered("review") }
        try release()
        try await waitForLog("started\nfinished\n")
        // A call of the new copy gives the former one time to run its waiting call or report its error.
        invoke("review.run")
        try await waitUntil { self.host.errors.count == 1 }
        XCTAssertEqual(try log(), "started\nfinished\nstarted\nfinished\n")
    }

    func testEachLoadErrorFailsOnlyItsPlugin() async throws {
        try write("syntax", "local a = 1\nlocal = 2")
        try write("runtime", "\(command("run", ""))\n\nerror('broken')")
        try FileManager.default.createDirectory(at: folder.appending(path: "missing"), withIntermediateDirectories: true)
        try write("Bad_name", "")
        try write("quetzal", "")
        try write("bad-key", "quetzal.key('cmd-nothing', 'run')")
        try write("bad-place", "quetzal.key('j', 'run', { place = 'nowhere' })")
        try write("reserved", "\(command("run", ""))\nquetzal.key('cmd-c', 'run')")
        try write("twice", "\(command("run", ""))\n\(command("run", ""))")
        try write("unknown", "\n\nquetzal.key('j', 'nothing')")
        try write("review", command("run", append("'review'")))
        // Files next to the plugins aren't plugins.
        try Data().write(to: folder.appending(path: "notes.txt"))
        host.reload()
        try await waitUntil { self.registered("review") && self.host.errors.count == 10 }

        XCTAssertEqual(failure("syntax")?.position, position("syntax", 2))
        XCTAssertEqual(failure("syntax")?.message, "<name> expected near '='")
        XCTAssertEqual(failure("runtime")?.position, position("runtime", 3))
        XCTAssertEqual(failure("runtime")?.message, "broken")
        XCTAssertEqual(failure("missing")?.position, position("missing", nil))
        XCTAssertEqual(failure("bad-key")?.position, position("bad-key", 1))
        XCTAssertEqual(failure("bad-key")?.message, "“cmd-nothing” isn't a key")
        XCTAssertEqual(failure("bad-place")?.message, "“nowhere” isn't a place")
        XCTAssertEqual(failure("reserved")?.position, position("reserved", 2))
        XCTAssertEqual(failure("twice")?.position, position("twice", 2))
        XCTAssertEqual(failure("unknown")?.position, position("unknown", 3))
        XCTAssertNotNil(failure("Bad_name"))
        XCTAssertNotNil(failure("quetzal"))
        for name in ["syntax", "runtime", "reserved", "twice"] { XCTAssertFalse(registered(name), name) }
        invoke("review.run")
        try await waitForLog("review\n")
    }

    func testSyntaxErrorHasItsLineAlsoWhenLuaKeepsTheWholePath() async throws {
        // Lua shortens a path longer than 59 bytes, as the test's own folder has.
        let short = URL(filePath: "/tmp/q\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: short) }
        try FileManager.default.createDirectory(at: short.appending(path: "a"), withIntermediateDirectories: true)
        try "\n\nlocal = 1".write(to: short.appending(path: "a/init.lua"), atomically: true, encoding: .utf8)
        let host = PluginHost(folder: short, registry: registry)
        host.reload()
        try await waitUntil { host.errors.count == 1 }
        XCTAssertEqual(host.errors.first?.failure.position?.line, 3)
        XCTAssertEqual(host.errors.first?.failure.message, "<name> expected near '='")
    }

    func testErrorInACommandHasItsPositionAndTheNextCommandRuns() async throws {
        try write("review", """
        local helper = require("helper")
        \(command("own", "local x = nil; x.y = 1"))
        \(command("module", "helper.fail()"))
        \(command("value", "error({})"))
        \(command("recursion", "local function f() return 1 + f() end; f()"))
        \(command("late", "quetzal.key('j', 'own')"))
        \(command("run", append("'review'")))
        """)
        let helper = folder.appending(path: "review/helper.lua")
        try "local M = {}\nfunction M.fail()\n  error('from helper')\nend\nreturn M".write(to: helper, atomically: true, encoding: .utf8)
        host.reload()
        try await waitUntil { self.registered("review") }
        for name in ["own", "module", "value", "recursion", "late", "run"] { invoke("review.\(name)") }
        try await waitForLog("review\n")
        try await waitUntil { self.host.errors.count == 5 }

        let failures = host.errors.map(\.failure)
        XCTAssertEqual(failures[0].position, position("review", 2))
        XCTAssertEqual(failures[1], PluginFailure(position: PluginPosition(file: helper.path(percentEncoded: false), line: 3),
                                                  message: "from helper"))
        XCTAssertEqual(failures[2], PluginFailure(position: position("review", 4), message: "(error object is a table value)"))
        XCTAssertEqual(failures[3].position, position("review", 5))
        XCTAssertTrue(failures[3].message.contains("stack overflow"), failures[3].message)
        XCTAssertEqual(failures[4], PluginFailure(position: position("review", 6),
                                                  message: "quetzal.key works only while init.lua runs"))
    }

    func testPluginReadsAProcess() async throws {
        try write("review", command("run", "local p = io.popen('echo output'); local text = p:read('l'); p:close(); \(append("text"))"))
        host.reload()
        try await waitUntil { self.registered("review") }
        invoke("review.run")
        try await waitForLog("output\n")
    }

    func testFolderOrderDecidesAKeyWhenTheFirstPluginLoadsLater() async throws {
        let key = "quetzal.key('cmd-shift-r', 'run')"
        try write("a", "\(waitForRelease)\n\(command("run", append("'a'")))\n\(key)")
        try write("b", "\(command("run", append("'b'")))\n\(key)")
        try write("c", "\(command("run", append("'c'")))\n\(key)")
        host.reload()
        try await waitUntil { self.registered("b") && self.registered("c") }
        XCTAssertTrue(route("cmd-shift-r"))
        try await waitForLog("b\n")
        XCTAssertEqual(host.conflicts.map(\.plugin), ["c"])
        XCTAssertEqual(host.conflicts.map(\.holder), ["b"])

        try release()
        try await waitUntil { self.registered("a") }
        XCTAssertTrue(route("cmd-shift-r"))
        try await waitForLog("b\na\n")
        XCTAssertEqual(host.conflicts.map(\.plugin), ["b", "c"])
        XCTAssertEqual(host.conflicts.map(\.holder), ["a", "a"])
        XCTAssertEqual(host.conflicts.first?.position, position("b", 2))
        invoke("c.run")
        try await waitForLog("b\na\nc\n")
        XCTAssertEqual(host.errors, [])
    }

    func testMissingPluginsFolderHasNoPlugins() {
        let host = PluginHost(folder: root.appending(path: "nothing"), registry: registry)
        host.reload()
        XCTAssertEqual(host.errors, [])
    }

    func testFixturesAndUnitTestsLoadNoPlugins() {
        XCTAssertNil(PluginHost.folder(arguments: ["Quetzal", "--ui-fixture", "settings"], environment: [:]))
        XCTAssertNil(PluginHost.folder(arguments: ["Quetzal"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]))
        XCTAssertEqual(PluginHost.folder(arguments: ["Quetzal"], environment: [:])?.path(percentEncoded: false),
                       NSHomeDirectory() + "/.quetzal/plugins/")
    }

    // MARK: Lua code

    private var logFile: String { root.appending(path: "log").path(percentEncoded: false) }
    private var holdFile: String { root.appending(path: "hold").path(percentEncoded: false) }
    /// Computes until release() or the end of the test, so that no thread goes on after it.
    private var waitForRelease: String { "while os.rename('\(holdFile)', '\(holdFile)') do end" }

    private func write(_ plugin: String, _ code: String) throws {
        let plugin = folder.appending(path: plugin, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        try code.write(to: plugin.appending(path: "init.lua"), atomically: true, encoding: .utf8)
    }

    private func command(_ name: String, _ body: String) -> String {
        "quetzal.command('\(name)', { title = 'Example', run = function() \(body) end })"
    }

    private func append(_ expression: String) -> String {
        "do local f = io.open('\(logFile)', 'a'); f:write(\(expression), '\\n'); f:close() end"
    }

    private func release() throws { try FileManager.default.removeItem(atPath: holdFile) }

    // MARK: Results

    private func registered(_ plugin: String) -> Bool {
        registry.invoker(for: CommandOwner(namespace: plugin), in: scene) != nil
    }

    private func invoke(_ id: String) {
        XCTAssertEqual(registry.invoke(CommandInvocation(id: CommandID(rawValue: id), arguments: NoArguments()), in: scene), .scheduled)
    }

    private func route(_ key: String, surface: KeySurface = .composer) -> Bool {
        route(key, focus: KeyContext(scene: .mainWindow, surface: surface, phase: .setup), in: scene)
    }

    private func route(_ key: String, focus: KeyContext, in scene: CommandScene) -> Bool {
        registry.route(KeyStroke(name: key)!, repeating: false, focus: KeyFocus(context: focus), in: scene)
    }

    private func failure(_ plugin: String) -> PluginFailure? { host.errors.first { $0.plugin == plugin }?.failure }

    private func position(_ plugin: String, _ line: Int?) -> PluginPosition {
        PluginPosition(file: folder.appending(path: "\(plugin)/init.lua").path(percentEncoded: false), line: line)
    }

    private func log() throws -> String {
        FileManager.default.fileExists(atPath: logFile) ? try String(contentsOfFile: logFile, encoding: .utf8) : ""
    }

    private func waitForLog(_ expected: String, line: UInt = #line) async throws {
        try await waitUntil(line: line) { (try? self.log()) == expected }
    }

    private func waitUntil(line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Timed out. Errors: \(host.errors). Log: \((try? log()) ?? "")", line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
