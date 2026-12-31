import XCTest
@testable import Quetzal

@MainActor
final class PluginHostTests: XCTestCase {
    private var root: URL!
    private var folder: URL { root.appending(path: "plugins", directoryHint: .isDirectory) }
    private var registry: CommandRegistry!
    private var host: PluginHost!
    private var alerts: [PluginAlert] = []
    /// The session that the scene shows.
    private var shown: ChatSession?
    private lazy var scene = makeScene()
    /// What quetzal.test.echo got.
    private var echoed: [JSON] = []
    /// What quetzal.test.start returns.
    private var start = CommandStart.performed()
    /// What quetzal.test.hook waits for.
    private var hook: @MainActor () async throws -> Void = {}
    /// The sessions whose events the host receives.
    private var sessions: SessionStore!

    private nonisolated struct Echo: Codable, Equatable, Sendable { var value: JSON }

    private func makeScene() -> CommandScene {
        CommandScene(.mainWindow) { [weak self] in self?.shown.map { CommandConversation($0) } }
    }

    /// Built-in commands for the tests, next to the app's.
    private var testCommands: [RegisteredCommand] {
        func command(_ name: String, scene: CommandSceneKind = .application, perform: @escaping () -> CommandStart) -> RegisteredCommand {
            RegisteredCommand(CommandDefinition<NoArguments>(
                id: CommandID(rawValue: "quetzal.test.\(name)"), title: "Example", scene: scene
            ) { _, _ in perform() })
        }
        return [
            RegisteredCommand(CommandDefinition<Echo>(
                id: CommandID(rawValue: "quetzal.test.echo"), title: "Echo", scene: .application
            ) { [weak self] arguments, _ in
                self?.echoed.append(arguments.value)
                return .performed(arguments.value)
            }),
            command("start") { [weak self] in self?.start ?? .cancelled },
            command("hook") { [weak self] in
                .scheduled(Task {
                    try await self?.hook()
                    return .string("hooked")
                })
            },
            command("settings", scene: .settingsWindow) { .performed() }
        ]
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "PluginHostTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: URL(filePath: holdFile))
        registry = CommandRegistry()
        host = makeHost(folder)
        sessions = SessionStore(index: nil) {
            ChatSession(restoring: $0, settings: ModelSettings(model: nil, effort: nil), namer: .fallbackOnly)
        }
        host.receiveEvents(from: sessions)
        try registry.registerBuiltIns(CommandContribution(commands: AppDelegate.builtInCommands(plugins: host) + testCommands))
    }

    override func tearDown() async throws {
        try FileManager.default.removeItem(at: root)
        // Ends the threads of the plugins that are still loaded.
        host.reload()
    }

    /// Records the alerts instead of showing them.
    private func makeHost(_ folder: URL) -> PluginHost {
        PluginHost(folder: folder, registry: registry, alerts: PluginAlerts { [weak self] in self?.alerts.append($0) })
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
        XCTAssertEqual(registry.invoke(CommandInvocation(id: PluginHost.reloadCommand, arguments: NoArguments()), in: scene), .performed())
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
        try await waitUntil { !self.alerts.isEmpty }
        XCTAssertEqual(alerts.count, 1, "The former copy's error has no alert.")
    }

    func testEachPluginThatFailsToLoadHasItsOwnAlert() async throws {
        try write("a", "local = 1")
        try FileManager.default.createDirectory(at: folder.appending(path: "b"), withIntermediateDirectories: true)
        host.reload()
        try await waitUntil { self.alerts.count == 2 }
        // The two load at the same time, so either can fail first.
        XCTAssertEqual(alerts.sorted { $0.title < $1.title }, [
            PluginAlert(title: "Couldn't load the plugin “a”", message: "\(position("a", 1).file), line 1\n<name> expected near '='"),
            PluginAlert(title: "Couldn't load the plugin “b”", message: "\(position("b", nil).file)\ninit.lua is missing")
        ])
        XCTAssertEqual(host.statuses, ["a", "b"].map { PluginStatus(name: $0, state: .failed(failure($0)!)) })
    }

    func testErrorInACommandHasAnAlert() async throws {
        try write("review", command("run", "error('broken')"))
        host.reload()
        try await waitUntil { self.registered("review") }
        invoke("review.run")
        invoke("review.run")
        try await waitUntil { self.alerts.count == 2 }
        let alert = PluginAlert(title: "A command of the plugin “review” failed",
                                message: "\(position("review", 1).file), line 1\nbroken")
        XCTAssertEqual(alerts, [alert, alert])
        XCTAssertEqual(commands("review").map(\.id.rawValue), ["review.run"], "The plugin stays loaded.")
    }

    func testAReservedKeysAlertNamesTheKeyInTheUsualOrder() async throws {
        try write("review", "\(command("run", ""))\nquetzal.key('shift-cmd-z', 'run')")
        host.reload()
        try await waitUntil { !self.alerts.isEmpty }
        XCTAssertEqual(alerts.first?.message, "\(position("review", 2).file), line 2\n"
                       + "The key “cmd-shift-z” is reserved in at least one of its places.")
    }

    func testAlertMessageLeavesOutWhatErrorsLack() {
        XCTAssertEqual(PluginFailure(position: nil, message: "not enough memory").text, "not enough memory")
        XCTAssertEqual(PluginPosition(file: NSHomeDirectory() + "/.quetzal/plugins/a/init.lua", line: 3).text,
                       "~/.quetzal/plugins/a/init.lua, line 3")
    }

    func testLongAlertMessagesAreShortened() {
        func message(_ text: String) -> String {
            PluginAlert.loadingFailed("a", PluginFailure(position: nil, message: text)).message
        }
        let lines = Array(repeating: "line", count: 20).joined(separator: "\n")
        XCTAssertEqual(message(lines), lines)
        XCTAssertEqual(message(lines + "\nmore"), lines + "…")
        let characters = String(repeating: "é", count: 1000)
        XCTAssertEqual(message(characters), characters)
        XCTAssertEqual(message(characters + "é"), characters + "…")
    }

    func testAKeyConflictHasOneAlertUntilTheNextReload() async throws {
        let key = "quetzal.key('shift-cmd-r', 'run')"
        try write("a", waitForRelease)
        try write("b", "\(command("run", ""))\n\(key)")
        try write("c", "\(command("run", ""))\n\(key)")
        host.reload()
        try await waitUntil { !self.alerts.isEmpty }
        let alert = PluginAlert(title: "The plugin “c” can't use a key", message: "\(position("c", 2).file), line 2\n"
            + "“cmd-shift-r” doesn't run “c.run”, because the plugin “b” already uses this key.")
        XCTAssertEqual(alerts, [alert])

        // Once a has loaded, b and c are registered again with the same conflict.
        try release()
        try await waitUntil { self.registered("a") }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(alerts, [alert])
        host.reload()
        try await waitUntil { self.alerts.count == 2 }
        XCTAssertEqual(alerts, [alert, alert])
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
        let host = makeHost(short)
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
        try await waitUntil { self.alerts.count == 3 }
        XCTAssertEqual(alerts.map(\.title), ["c", "b", "c"].map { "The plugin “\($0)” can't use a key" })
        for (alert, holder) in zip(alerts, ["b", "a", "a"]) {
            XCTAssertTrue(alert.message.contains("the plugin “\(holder)” already uses this key"), alert.message)
        }
    }

    func testStatusesListCommandsAndTheirKeys() async throws {
        try write("z-review", """
        quetzal.command("open", { title = "Open Review", run = function() end })
        quetzal.command("approve", { title = "Approve", run = function() end })
        quetzal.key("shift-cmd-r", "open")
        quetzal.key("cmd-shift-l", "quetzal.plugins.reload")
        quetzal.key("j", "open", { place = { "transcript", "sidebar" } })
        """)
        try write("empty", "")
        try write("failed", "\(command("run", ""))\nquetzal.key('cmd-c', 'run')")
        host.reload()
        XCTAssertEqual(host.statuses, ["empty", "failed", "z-review"].map { PluginStatus(name: $0, state: .loading) })
        try await waitUntil { !self.host.statuses.contains { $0.state == .loading } }

        let failure = PluginFailure(position: position("failed", 2),
                                    message: "The key “cmd-c” is reserved in at least one of its places.")
        XCTAssertEqual(host.statuses, [
            PluginStatus(name: "empty", state: .loaded([], conflicts: [])),
            PluginStatus(name: "failed", state: .failed(failure)),
            PluginStatus(name: "z-review", state: .loaded([
                PluginStatus.Command(id: CommandID(rawValue: "z-review.open"), title: "Open Review", keys: [
                    PluginStatus.Key(stroke: KeyStroke(name: "cmd-shift-r")!, places: nil),
                    PluginStatus.Key(stroke: KeyStroke(name: "j")!, places: [.sidebar, .transcript])
                ]),
                PluginStatus.Command(id: CommandID(rawValue: "z-review.approve"), title: "Approve", keys: []),
                PluginStatus.Command(id: PluginHost.reloadCommand, title: "Reload Plugins", keys: [
                    PluginStatus.Key(stroke: KeyStroke(name: "cmd-shift-l")!, places: nil)
                ])
            ], conflicts: []))
        ])
        XCTAssertEqual(commands("z-review").flatMap(\.keys).map(\.text), ["cmd-shift-r", "j (sidebar, transcript)", "cmd-shift-l"])
    }

    func testStatusLeavesOutALostKey() async throws {
        try write("a", "\(command("run", ""))\nquetzal.key('j', 'run', { place = 'sidebar' })")
        try write("b", "\(command("run", ""))\nquetzal.key('j', 'run')\nquetzal.key('k', 'run')")
        host.reload()
        try await waitUntil { self.registered("a") && self.registered("b") }
        XCTAssertEqual(commands("a").flatMap(\.keys).map(\.text), ["j (sidebar)"])
        XCTAssertEqual(commands("b").flatMap(\.keys).map(\.text), ["k"])
        guard case .loaded(_, let conflicts) = host.statuses[1].state else { return XCTFail("b isn't loaded.") }
        XCTAssertEqual(conflicts.map(\.holder), ["a"])
        XCTAssertEqual(conflicts, host.conflicts)
    }

    func testReloadCommandUpdatesTheStatusesWhileAPluginNeverFinishes() async throws {
        try write("a-endless", waitForRelease)
        try write("deleted", command("run", ""))
        try write("edited", command("old", ""))
        host.reload()
        try await waitUntil { self.registered("deleted") && self.registered("edited") }
        XCTAssertEqual(host.statuses.first, PluginStatus(name: "a-endless", state: .loading))
        XCTAssertEqual(commands("edited").map(\.id.rawValue), ["edited.old"])

        try FileManager.default.removeItem(at: folder.appending(path: "deleted"))
        try write("edited", command("new", ""))
        host.invokeReload()
        XCTAssertEqual(host.statuses.map(\.name), ["a-endless", "edited"])
        try await waitUntil { self.registered("edited") }
        XCTAssertEqual(commands("edited").map(\.id.rawValue), ["edited.new"])
        XCTAssertEqual(host.statuses.first, PluginStatus(name: "a-endless", state: .loading))
    }

    func testStatusesAreObservable() async throws {
        try write("review", command("run", ""))
        host.reload()
        let changed = expectation(description: "loaded")
        withObservationTracking { _ = host.statuses } onChange: { changed.fulfill() }
        await fulfillment(of: [changed], timeout: 10)
    }

    func testCreatingThePluginsFolder() throws {
        let new = root.appending(path: "new/plugins", directoryHint: .isDirectory)
        let host = makeHost(new)
        for _ in 0..<2 { XCTAssertEqual(try host.createFolder(), new) }
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: new.path(percentEncoded: false), isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
        XCTAssertThrowsError(try makeHost(URL(filePath: holdFile).appending(path: "plugins")).createFolder())
    }

    func testUnreadablePluginsFolderHasAnError() throws {
        let file = root.appending(path: "file")
        try Data().write(to: file)
        let host = makeHost(file)
        host.reload()
        XCTAssertNotNil(host.folderError)
        XCTAssertEqual(host.statuses, [])
        try FileManager.default.removeItem(at: file)
        host.reload()
        XCTAssertNil(host.folderError)
    }

    func testMissingPluginsFolderHasNoPlugins() {
        let host = makeHost(root.appending(path: "nothing"))
        host.reload()
        XCTAssertEqual(host.errors, [])
        XCTAssertNil(host.folderError)
    }

    func testFixturesAndUnitTestsLoadNoPlugins() {
        XCTAssertNil(PluginHost.folder(arguments: ["Quetzal", "--ui-fixture", "settings"], environment: [:]))
        XCTAssertNil(PluginHost.folder(arguments: ["Quetzal"], environment: ["XCTestConfigurationFilePath": "/tmp/x"]))
        XCTAssertEqual(PluginHost.folder(arguments: ["Quetzal"], environment: [:])?.path(percentEncoded: false),
                       NSHomeDirectory() + "/.quetzal/plugins/")
    }

    // MARK: Invoking built-in commands

    private let targetGone = "target-gone: What the command acts on has changed or no longer exists."

    /// Loads plugin and waits until its commands are registered.
    private func load(_ plugin: String, _ code: String, line: UInt = #line) async throws {
        try write(plugin, code)
        host.reload()
        try await waitUntil(line: line) { self.registered(plugin) }
    }

    /// Runs commands of the plugin review one after another in the shown conversation and returns what they logged.
    private func run(_ names: String..., line: UInt = #line) async throws -> [String] {
        let before = try log().split(separator: "\n").count
        for name in names { invoke("review.\(name)") }
        try await waitUntil(line: line) { ((try? self.log()) ?? "").split(separator: "\n").count == before + names.count }
        return try log().split(separator: "\n").dropFirst(before).map(String.init)
    }

    func testACommandUsesTheResultOfAnother() async throws {
        try await load("review", command("run", """
        local first = ctx:invoke("quetzal.test.echo", { value = { text = "first", list = { 1, 2 } } })
        ctx:invoke("quetzal.test.echo", { value = first.text .. #first.list })
        """))
        invoke("review.run")
        try await waitUntil { self.echoed.count == 2 }
        XCTAssertEqual(echoed, [.object(["text": .string("first"), "list": .array([.integer(1), .integer(2)])]), .string("first2")])
        XCTAssertEqual(host.errors, [])
    }

    func testValuesKeepTheirTypesInBothDirections() async throws {
        try await load("review", """
        \(command("arguments", """
        for _, value in ipairs({ true, false, 3, 3.5, "é\\0x", {}, { 1, "a" }, { a = { b = {} } }, math.mininteger }) do
          ctx:invoke("quetzal.test.echo", { value = value })
        end
        \(append("'done'"))
        """))
        \(command("result", """
        local r = ctx:invoke("quetzal.test.start")
        assert(r.list[1] == 1 and r.list[2] == nil and r.list[3] == 3 and r.none == nil and next(r.empty) == nil)
        assert(math.type(r.integer) == "integer" and math.type(r.number) == "float" and r.off == false and r.text == "é\\0x")
        \(append("'done'"))
        """))
        \(command("nothing", append("tostring(ctx:invoke('quetzal.test.start'))")))
        """)
        _ = try await run("arguments")
        XCTAssertEqual(echoed, [.bool(true), .bool(false), .integer(3), .number(3.5), .string("é\0x"), .object([:]),
                                .array([.integer(1), .string("a")]), .object(["a": .object(["b": .object([:])])]), .integer(.min)])
        start = .performed(.object(["list": .array([.integer(1), .null, .integer(3)]), "none": .null, "empty": .array([]),
                                    "integer": .integer(2), "number": .number(0.5), "off": .bool(false), "text": .string("é\0x")]))
        _ = try await run("result")
        for result in [CommandStart.performed(), .scheduled(nil)] {
            start = result
            let logged = try await run("nothing")
            XCTAssertEqual(logged, ["nil"])
        }
        XCTAssertEqual(host.errors, [])
    }

    func testValuesThatCantBeConvertedAreErrorsThatNameThem() async throws {
        let cases: [(value: String, reason: String)] = [
            ("{ value = { a = print } }", "arguments.value.a is a function"),
            ("{ value = io.stdout }", "arguments.value is a userdata"),
            ("{ value = coroutine.create(print) }", "arguments.value is a thread"),
            ("{ value = '\\xff' }", "arguments.value isn't valid UTF-8"),
            ("{ value = 0 / 0 }", "arguments.value isn't a finite number"),
            ("{ value = { math.huge } }", "arguments.value[1] isn't a finite number"),
            ("{ value = { 1, nil, 3 } }", "arguments.value is a list with missing items"),
            ("{ value = { 1, a = 2 } }", "arguments.value mixes a list with named fields"),
            ("{ [true] = 1 }", "arguments has a key that is neither a name nor a position"),
            ("{ value = { [1.5] = 1 } }", "arguments.value has a key that is neither a name nor a position"),
            ("nested(32)", "arguments has tables nested more than 32 levels deep"),
            ("cyclic", "arguments has tables nested more than 32 levels deep"),
            ("'text'", "The arguments must be a table with named fields."),
            ("{ 1 }", "The arguments must be a table with named fields."),
            ("nil", "“value” is missing."),
            ("{ value = 1, valeu = 2 }", "There is no argument “valeu”.")
        ]
        try await load("review", """
        \(defineTry)
        -- A table with count tables inside it.
        local function nested(count)
          local t = {}
          for _ = 1, count do t = { value = t } end
          return t
        end
        local cyclic = {}
        cyclic.a, cyclic.b = cyclic, cyclic
        \(command("run", """
        for _, value in ipairs({ \(cases.map { "function() return \($0.value) end" }.joined(separator: ", ")) }) do
          \(append("try(ctx, 'quetzal.test.echo', value())"))
        end
        \(append("try(ctx, 'quetzal.test.echo', nested(31))"))
        """))
        """)
        invoke("review.run")
        try await waitForLog(cases.map { "invalid-arguments: \($0.reason)\n" }.joined() + "ok\n")
        XCTAssertEqual(echoed.count, 1)
    }

    func testEachFailureHasItsCodeAndReason() async throws {
        try await load("review", """
        \(defineTry)
        \(command("start", append("try(ctx, 'quetzal.test.start')")))
        \(command("unknown", append("try(ctx, 'quetzal.nothing')")))
        \(command("own", append("try(ctx, 'review.start')")))
        \(command("window", append("try(ctx, 'quetzal.test.settings')")))
        \(command("session", append("try(ctx, 'quetzal.approval.list')")))
        \(command("identifier", append("try(ctx, 'quetzal.approval.allow', { snapshot = 'x' })")))
        """)
        struct Failure: LocalizedError { var errorDescription: String? { "The disk is full." } }
        let cases: [(start: CommandStart, error: String)] = [
            (.unavailable(.disabled("Nothing to send.")), "unavailable: Nothing to send."),
            (.unavailable(.staleTarget), targetGone),
            (.unavailable(.staleRegistration), "reloaded: The command was removed or registered again."),
            (.invalidArguments("“a” is empty."), "invalid-arguments: “a” is empty."),
            (.unknownCommand, "unknown-command: There is no command “quetzal.test.start”."),
            (.cancelled, "cancelled: The command was canceled."),
            (.scheduled(Task { throw CancellationError() }), "cancelled: The command was canceled."),
            (.scheduled(Task { throw Failure() }), "failed: The disk is full."),
            (.scheduled(Task { throw CommandUnavailableReason.staleTarget }), targetGone),
            (.scheduled(Task { throw CommandUnavailableReason.disabled("Too late.") }), "unavailable: Too late.")
        ]
        for (start, error) in cases {
            self.start = start
            let logged = try await run("start")
            XCTAssertEqual(logged, [error])
        }
        let logged = try await run("unknown", "own", "window", "session", "identifier")
        XCTAssertEqual(logged[0], "unknown-command: There is no command “quetzal.nothing”.")
        XCTAssertEqual(logged[1], "unknown-command: “review.start” isn't a built-in command. ctx:invoke runs only commands that "
                       + "start with “quetzal.”. Call the plugin's own functions directly.")
        XCTAssertEqual(logged[2], "unavailable: The command doesn't run in this window.")
        XCTAssertEqual(logged[3], "unavailable: The command needs a session, and none was shown.")
        XCTAssertTrue(logged[4].hasPrefix("invalid-arguments: “snapshot”: "), logged[4])
        XCTAssertEqual(host.errors, [])
    }

    func testAnUncaughtFailureEndsTheCommandWithItsPosition() async throws {
        try await load("review", """
        quetzal.command("run", { title = "Run", run = function(ctx)
          ctx:invoke("quetzal.nothing")
          \(append("'after'"))
        end })
        quetzal.command("again", { title = "Again", run = function(ctx)
          local ok, err = pcall(ctx.invoke, ctx, "quetzal.nothing")
          error(err)
        end })
        """)
        invoke("review.run")
        invoke("review.again")
        try await waitUntil { self.host.errors.count == 2 }
        let message = "There is no command “quetzal.nothing”."
        XCTAssertEqual(host.errors.map(\.failure), [PluginFailure(position: position("review", 2), message: message),
                                                    PluginFailure(position: position("review", 7), message: message)])
        XCTAssertEqual(try log(), "")
    }

    func testCtxWorksOnlyWhileItsCommandRunsAlsoInACoroutine() async throws {
        try await load("review", """
        \(defineTry)
        local former
        \(command("keep", "former = ctx; \(append("'kept'"))"))
        \(command("late", append("try(former, 'quetzal.test.echo', { value = 1 })")))
        \(command("dot", "local ok, err = pcall(ctx.invoke, 'quetzal.test.echo'); \(append("err.code"))"))
        \(command("coroutine", "coroutine.wrap(function() \(append("ctx:invoke('quetzal.test.hook')")) end)()"))
        """)
        let logged = try await run("keep", "late", "dot", "coroutine")
        XCTAssertEqual(logged, ["kept", "unavailable: ctx and event work only while their function runs.", "invalid-arguments", "hooked"])
        XCTAssertEqual(echoed, [])
    }

    func testAFinalizerCantReplaceTheResultThatIsRead() async throws {
        start = .performed(.array((1...50).map { .object(["text": .string("item \($0)")]) }))
        try await load("review", command("run", """
        collectgarbage("generational")
        local refused = 0
        for _ = 1, 500 do
          setmetatable({}, { __gc = function()
            local ok, err = pcall(ctx.invoke, ctx, "quetzal.test.echo", { value = "other" })
            if not ok and err.code == "unavailable" then refused = refused + 1 end
          end })
          local result = ctx:invoke("quetzal.test.start")
          for i = 1, 50 do assert(result[i].text == "item " .. i) end
        end
        \(append("tostring(refused > 0)"))
        """))
        let logged = try await run("run")
        XCTAssertEqual(logged, ["true"])
        XCTAssertEqual(host.errors, [])
    }

    func testKeysPassTheirArguments() async throws {
        try write("review", """
        quetzal.key("j", "quetzal.test.echo", { arguments = { value = { text = "LGTM" } } })
        quetzal.key("k", "quetzal.test.echo", { place = "sidebar", arguments = { value = 2 } })
        """)
        try write("extra", "\n\(command("run", ""))\nquetzal.key('l', 'run', { arguments = { text = 1 } })")
        try write("missing", "\nquetzal.key('m', 'quetzal.test.echo')")
        try write("function", "quetzal.key('n', 'quetzal.test.echo', { arguments = { value = print } })")
        host.reload()
        try await waitUntil { self.registered("review") && self.host.errors.count == 3 }
        XCTAssertTrue(route("j"))
        XCTAssertTrue(route("k", surface: .sidebar))
        XCTAssertEqual(echoed, [.object(["text": .string("LGTM")]), .integer(2)])
        XCTAssertEqual(failure("extra"), PluginFailure(position: position("extra", 3), message:
            "The key's arguments don't fit the command “extra.run”. There is no argument “text”."))
        XCTAssertEqual(failure("missing"), PluginFailure(position: position("missing", 2), message:
            "The key's arguments don't fit the command “quetzal.test.echo”. “value” is missing."))
        XCTAssertEqual(failure("function"), PluginFailure(position: position("function", 1), message: "arguments.value is a function"))
    }

    // MARK: Waiting and reloading

    func testAReloadEndsTheWaitButNotTheOperation() async throws {
        var release: CheckedContinuation<Void, Never>?
        var wasCancelled: Bool?
        hook = {
            await withCheckedContinuation { release = $0 }
            wasCancelled = Task.isCancelled
        }
        try await load("review", """
        \(defineTry)
        \(command("wait", append("ctx:invoke('quetzal.test.hook')")))
        \(command("try", append("try(ctx, 'quetzal.test.hook')")))
        """)
        invoke("review.wait")
        try await waitUntil { release != nil }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(try log(), "", "The command waits for the result.")
        release?.resume()
        try await waitForLog("hooked\n")

        (release, wasCancelled) = (nil, nil)
        invoke("review.try")
        try await waitUntil { release != nil }
        host.reload()
        try await waitForLog("hooked\nreloaded: The plugins were reloaded.\n")
        XCTAssertNil(wasCancelled)
        release?.resume()
        try await waitUntil { wasCancelled != nil }
        XCTAssertEqual(wasCancelled, false)

        // The late result doesn't reach the new copy.
        hook = {}
        try await waitUntil { self.registered("review") }
        invoke("review.wait")
        try await waitForLog("hooked\nreloaded: The plugins were reloaded.\nhooked\n")
    }

    func testAnOperationAfterAReloadIsAnErrorAndDoesNothing() async throws {
        try await load("review", """
        \(defineTry)
        \(command("run", "\(append("'started'")) \(waitForRelease) for _ = 1, 2 do \(append("try(ctx, 'quetzal.test.echo', { value = 1 })")) end"))
        """)
        invoke("review.run")
        try await waitForLog("started\n")
        host.reload()
        try await waitUntil { self.registered("review") }
        try release()
        let reloaded = "reloaded: The plugins were reloaded.\n"
        try await waitForLog("started\n\(reloaded)\(reloaded)")
        XCTAssertEqual(echoed, [])
    }

    func testAPluginCanReloadThePlugins() async throws {
        try await load("review", """
        \(defineTry)
        \(command("reload", "\(append("try(ctx, 'quetzal.plugins.reload')")) ctx:invoke('quetzal.test.echo', { value = 1 })"))
        \(command("run", append("'run'")))
        """)
        invoke("review.reload")
        try await waitForLog("reloaded: The plugins were reloaded.\n")
        try await waitUntil { self.registered("review") }
        invoke("review.run")
        try await waitForLog("reloaded: The plugins were reloaded.\nrun\n")
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(echoed, [])
        XCTAssertEqual(host.errors, [])
        XCTAssertEqual(alerts, [])
    }

    func testOperationsGoOnWhenAnEarlierNamedPluginFinishesLoading() async throws {
        try write("a", waitForRelease)
        try await load("b", command("run", """
        ctx:invoke("quetzal.test.echo", { value = 1 })
        ctx:invoke("quetzal.test.hook")
        ctx:invoke("quetzal.test.echo", { value = 2 })
        """))
        let former = try XCTUnwrap(registry.invoker(for: CommandOwner(namespace: "b"), in: scene))
        hook = {
            try self.release()
            try await self.waitUntil { self.registered("a") }
        }
        invoke("b.run")
        try await waitUntil { self.echoed.count == 2 }
        XCTAssertEqual(echoed, [.integer(1), .integer(2)])
        XCTAssertEqual(former.invoke(CommandInvocation(id: CommandID(rawValue: "b.run"), arguments: NoArguments())),
                       .unavailable(.staleRegistration), "b wasn't registered again.")
        XCTAssertEqual(host.errors, [])
    }

    // MARK: Conversations

    func testACallKeepsTheConversationThatItWasInvokedIn() async throws {
        let a = try await ApprovalSession(), b = try await ApprovalSession()
        try await a.emit(ApprovalSession.request("in a"))
        try await b.emit(ApprovalSession.request("in b"))
        let details = append("ctx:invoke('quetzal.approval.list')[1].details[1]")
        try await load("review", """
        \(command("hold", waitForRelease))
        \(command("list", details))
        \(command("switch", "\(details) ctx:invoke('quetzal.test.hook') \(details)"))
        """)
        shown = a.session
        hook = { self.shown = b.session }
        invoke("review.switch")
        try await waitForLog("in a\nin a\n")
        XCTAssertTrue(shown === b.session)

        // Also when the user moves on before the call starts.
        shown = a.session
        invoke("review.hold")
        invoke("review.list")
        shown = b.session
        invoke("review.list")
        shown = nil
        try release()
        try await waitForLog("in a\nin a\nin a\nin b\n")
        await a.session.close()
        await b.session.close()
    }

    func testAConversationShownLaterIsntUsed() async throws {
        let a = try await ApprovalSession()
        try await load("review", "\(defineTry)\n"
                       + command("run", "ctx:invoke('quetzal.test.hook') \(append("try(ctx, 'quetzal.approval.list')"))"))
        hook = { self.shown = a.session }
        let logged = try await run("run")
        XCTAssertEqual(logged, ["unavailable: The command needs a session, and none was shown."])
        await a.session.close()
    }

    func testClosingTheConversationOrTheWindowFailsOnlyLaterOperations() async throws {
        let list = append("try(ctx, 'quetzal.approval.list')"), echo = append("try(ctx, 'quetzal.test.echo', { value = 1 })")
        try await load("review", "\(defineTry)\n\(command("run", "\(list) ctx:invoke('quetzal.test.hook') \(list) \(echo)"))\n"
                       + command("list", list))
        let other = try await ApprovalSession()
        try await other.emit(ApprovalSession.request())
        let sessionClosed = "target-gone: The session was closed.", windowClosed = "target-gone: The window was closed."
        var expected = ""
        for (name, end, error) in [
            ("Close Session", { $0.session.closeKeepingRecordImmediately() }, sessionClosed),
            ("Resumed after Close Session", {
                await $0.session.closeKeepingRecord()
                try await $0.resume()
            }, sessionClosed),
            ("Window closed", { [unowned self] _ in scene.invalidate() }, windowClosed)
        ] as [(String, @MainActor (ApprovalSession) async throws -> Void, String)] {
            let approvals = try await ApprovalSession()
            shown = approvals.session
            hook = { try await end(approvals) }
            invoke("review.run")
            expected += "ok\n\(error)\n\(error)\n"
            try await waitForLog(expected)
            if !scene.isLive { scene = makeScene() }

            shown = other.session
            invoke("review.list")
            expected += "ok\n"
            try await waitForLog(expected)
            XCTAssertEqual(other.session.approvals.count, 1, name)
            await approvals.session.close()
        }
        XCTAssertEqual(echoed, [])
        XCTAssertEqual(host.errors, [])
        await other.session.close()
    }

    func testDisconnectingKeepsTheConversation() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        let count = append("#ctx:invoke('quetzal.approval.list')")
        try await approvals.emit(ApprovalSession.request())
        try await load("review", command("run", "\(count) ctx:invoke('quetzal.test.hook') \(count)"))
        hook = { try await approvals.disconnect() }
        invoke("review.run")
        try await waitForLog("1\n0\n")
        XCTAssertEqual(host.errors, [])
        await approvals.session.close()
    }

    // MARK: Approvals

    private typealias Answer = ControlledAgentClient.Answer

    func testAPluginAllowsAndDeclinesApprovals() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        let test = ApprovalSession.request("swift test"), remove = ApprovalSession.request("rm -rf .", id: "b", item: "other")
        try await approvals.emit(test, remove)
        try await load("review", command("run", """
        for _, approval in ipairs(ctx:invoke("quetzal.approval.list")) do
          if approval.canAllow and approval.details[1] == "swift test" then
            ctx:invoke("quetzal.approval.allow", { snapshot = approval.snapshot })
          else
            ctx:invoke("quetzal.approval.decline", { approval = approval.approval })
          end
        end
        \(append("#ctx:invoke('quetzal.approval.list')"))
        """))
        let logged = try await run("run")
        XCTAssertEqual(logged, ["0"])
        let answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: test, allow: true), Answer(request: remove, allow: false)])
        XCTAssertEqual(host.errors, [])
        await approvals.session.close()
    }

    func testOnlyTheLatestSnapshotCanBeAllowedAlsoWithNullAndEmptyLists() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        func request(_ reason: JSON) -> ApprovalRequest {
            ApprovalRequest(id: .string("a"), kind: .command, key: ApprovalSession.request().key, params: .object([
                "command": .string("ls"), "reason": reason, "list": .array([]), "table": .object([:]),
                "items": .array([.null, .integer(1), .null])
            ]))
        }
        let first = request(.null), changed = request(.string("changed"))
        try await approvals.emit(first)
        try await load("review", """
        \(approver)
        \(command("again", append("tostring(saved.snapshot ~= ctx:invoke('quetzal.approval.list')[1].snapshot)")))
        """)
        var logged = try await run("read")
        try await approvals.emit(changed)
        // Reading the changed details doesn't make the former identifier valid, and neither does changing them back.
        logged += try await run("again", "allow")
        try await approvals.emit(first)
        logged += try await run("again", "allow")
        XCTAssertEqual(logged, ["read", "true", targetGone, "true", targetGone])
        var answers = await approvals.client.answers
        XCTAssertEqual(answers, [])
        XCTAssertNil(approvals.session.notice, "Only the card shows a notice.")

        logged = try await run("read", "allow")
        XCTAssertEqual(logged, ["read", "ok"])
        answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: first, allow: true)])
        await approvals.session.close()
    }

    func testTheCardAndPluginsShareASnapshot() async throws {
        try write("other", approver)
        try await load("review", approver)
        try await waitUntil { self.registered("other") }
        for answersOnCard in [true, false] {
            let approvals = try await ApprovalSession()
            shown = approvals.session
            let request = ApprovalSession.request()
            try await approvals.emit(request)
            let card = approvals.session.approvalSnapshots[0]
            _ = try await run("read")
            let lines = try log()
            invoke("other.read")
            try await waitForLog(lines + "read\n")
            // The same details again, and another pending request.
            try await approvals.emit(request, ApprovalSession.request("pwd", id: "b", item: "other"))
            if answersOnCard {
                registry.answer(card, allow: true, in: approvals.session)
                try await waitUntil { approvals.session.approvals.count == 1 }
            } else {
                let logged = try await run("allow")
                XCTAssertEqual(logged, ["ok"])
            }
            let answers = await approvals.client.answers
            XCTAssertEqual(answers, [Answer(request: request, allow: true)])
            XCTAssertNil(approvals.session.notice)
            await approvals.session.close()
        }
    }

    func testIdentifiersOfAnotherConversationAreRefused() async throws {
        let a = try await ApprovalSession(), b = try await ApprovalSession()
        let request = ApprovalSession.request()
        try await a.emit(request)
        try await b.emit(request)
        try await load("review", approver)
        shown = a.session
        var logged = try await run("read")
        shown = b.session
        logged += try await run("allow", "decline")
        XCTAssertEqual(logged, ["read", targetGone, targetGone])
        for approvals in [a, b] {
            let answers = await approvals.client.answers
            XCTAssertEqual(answers, [])
            XCTAssertEqual(approvals.session.approvals, [request])
            await approvals.session.close()
        }
    }

    func testIdentifiersOfAnotherConnectionAreRefused() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        let request = ApprovalSession.request()
        try await approvals.emit(request)
        try await load("review", approver)
        var logged = try await run("read")
        try await approvals.disconnect()
        try await approvals.resume()
        try await approvals.emit(request)
        logged += try await run("allow", "decline")
        XCTAssertEqual(logged, ["read", targetGone, targetGone])
        XCTAssertEqual(approvals.clients.count, 2)
        for client in approvals.clients {
            let answers = await client.answers
            XCTAssertEqual(answers, [])
        }
        // The conversation is the same, so its approvals can be read and answered.
        logged = try await run("read", "allow")
        XCTAssertEqual(logged, ["read", "ok"])
        let answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: request, allow: true)])
        await approvals.session.close()
    }

    func testAnApprovalWithoutRequiredDetailsCanOnlyBeDeclined() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        let request = ApprovalSession.request(nil)
        try await approvals.emit(request)
        try await load("review", approver)
        var logged = try await run("read", "allow")
        XCTAssertEqual(logged, ["read", "unavailable: The approval can't be allowed, because required details are missing."])
        var answers = await approvals.client.answers
        XCTAssertEqual(answers, [])
        logged = try await run("decline")
        XCTAssertEqual(logged, ["ok"])
        answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: request, allow: false)])
        await approvals.session.close()
    }

    func testAnApprovalCanBeDeclinedAfterItsDetailsChanged() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        try await approvals.emit(ApprovalSession.request("ls"))
        try await load("review", approver)
        var logged = try await run("read")
        let changed = ApprovalSession.request("rm")
        try await approvals.emit(changed)
        logged += try await run("decline")
        XCTAssertEqual(logged, ["read", "ok"])
        let answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: changed, allow: false)])
        await approvals.session.close()
    }

    // MARK: Events

    /// Lets the store take the session, which starts its events.
    @discardableResult
    private func adopt(_ approvals: ApprovalSession) throws -> SessionID {
        try XCTUnwrap(sessions.adopt(approvals.session, in: RepositoryID(), repositoryIdentity: .folder("/temporary/work")))
    }

    private func on(_ event: String, _ body: String) -> String { "quetzal.on('\(event)', function(event) \(body) end)" }

    func testAPluginReceivesEachEventWithItsValues() async throws {
        let approvals = try await ApprovalSession()
        try await load("review", PluginEvent.Name.allCases.map { name in
            on(name.rawValue, """
            local fields = {}
            for key, value in pairs(event) do if key ~= "invoke" then fields[key] = value end end
            event:invoke("quetzal.test.echo", { value = { name = "\(name.rawValue)", fields = fields } })
            """)
        }.joined(separator: "\n") + "\n" + on("approval-waiting", """
        event:invoke("quetzal.test.echo", { value = event:invoke("quetzal.approval.list")[1] })
        """))
        func expect(_ name: String, _ fields: [String: JSON], sessionName: String? = "question", line: UInt = #line) {
            var fields = fields
            fields["agent"] = .string("codex")
            fields["worktree"] = .string("/temporary/work")
            fields["sessionName"] = sessionName.map(JSON.string)
            XCTAssertEqual(echoed.first, .object(["name": .string(name), "fields": .object(fields)]), line: line)
        }

        let id = try adopt(approvals)
        try await waitUntil { self.echoed.count == 1 }
        expect("session-started", [:], sessionName: nil)

        try await approvals.respond("turn")
        try await waitUntil { self.sessions.record(id)?.name != nil }
        for (command, isUpdate) in [("ls", false), ("rm", true)] {
            echoed = []
            try await approvals.emit(ApprovalSession.request(command))
            try await waitUntil { self.echoed.count == 2 }
            let snapshot = approvals.session.approvalSnapshots[0]
            let approval = JSON.object([
                "snapshot": .string(snapshot.id.uuidString), "approval": .string(snapshot.approval.uuidString),
                "title": .string("Run command"), "details": .array([.string(command)]), "canAllow": .bool(true),
                "kind": .string("item/commandExecution/requestApproval"),
                "parameters": .object(["command": .string(command)]), "changes": .object([:])
            ])
            expect("approval-waiting", ["approval": approval, "isUpdate": .bool(isUpdate)])
            XCTAssertEqual(echoed.last, approval)
        }

        let error = "a\0b \"c\" 'd'\n$(e)\\"
        for (index, (status, reason)) in [("failed", error), ("completed", nil), ("interrupted", nil)].enumerated() {
            echoed = []
            try await approvals.complete(index == 0 ? "turn" : "t\(index)", status, error: reason)
            try await waitUntil { self.echoed.count == 1 }
            var fields = ["status": JSON.string(status)]
            fields["error"] = reason.map(JSON.string)
            expect("response-finished", fields)
        }

        echoed = []
        try await approvals.disconnect()
        try await waitUntil { self.echoed.count == 1 }
        expect("session-closed", ["reason": .string("disconnected")])
        XCTAssertEqual(host.errors, [])

        let claude = SessionRecord(id: SessionID(), provider: .claudeCode, cliSessionID: "thread", worktree: "/temporary/work", name: nil)
        XCTAssertEqual(PluginEvent(.started, of: claude).values["agent"], .string("claude-code"))
        await approvals.session.close()
    }

    func testABusyFunctionDelaysNeitherTheSessionNorOtherPlugins() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try write("other", on("response-finished", "event:invoke('quetzal.test.echo', { value = event.status })"))
        try await load("busy", on("response-finished", "\(append("'start ' .. event.status")) \(waitForRelease) \(append("'end'"))"))
        try await waitUntil { self.registered("other") }
        try await approvals.respond("t1")
        try await approvals.complete("t1")
        try await waitForLog("start completed\n")
        try await approvals.respond("t2")
        try await approvals.complete("t2", "failed")
        XCTAssertEqual(approvals.session.phase, .ready)
        try await waitUntil { self.echoed.count == 2 }
        XCTAssertEqual(echoed, [.string("completed"), .string("failed")])
        XCTAssertEqual(try log(), "start completed\n")
        try release()
        try await waitForLog("start completed\nend\nstart failed\nend\n")
        await approvals.session.close()
    }

    func testAFailingFunctionStopsNeitherTheNextOneNorLaterEvents() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try await load("review", """
        \(on("response-finished", "event.status = 'changed'; event.invoke = nil; error('broken')"))
        \(on("response-finished", append("event.status .. ' ' .. type(event.invoke)")))
        """)
        try await approvals.complete("t1")
        try await approvals.complete("t2", "failed")
        try await waitForLog("completed function\nfailed function\n")
        try await waitUntil { self.alerts.count == 2 }
        let failure = PluginError(plugin: "review", failure: PluginFailure(position: position("review", 1), message: "broken"))
        XCTAssertEqual(host.errors, [failure, failure])
        let alert = PluginAlert(title: "The plugin “review” failed on the event “response-finished”",
                                message: "\(position("review", 1).file), line 1\nbroken")
        XCTAssertEqual(alerts, [alert, alert])
        await approvals.session.close()
    }

    func testAnEventsOperationsUseItsConversationAndNotTheShownOne() async throws {
        let a = try await ApprovalSession(), b = try await ApprovalSession()
        try adopt(a)
        try adopt(b)
        let other = ApprovalSession.request("in b")
        try await b.emit(other)
        try await load("review", """
        \(defineTry)
        \(on("approval-waiting", """
        \(append("event:invoke('quetzal.approval.list')[1].details[1]"))
        \(append("try(event, 'quetzal.approval.allow', { snapshot = event.approval.snapshot })"))
        """))
        """)
        let first = ApprovalSession.request("first"), second = ApprovalSession.request("second", id: "b")
        shown = b.session
        try await a.emit(first)
        try await waitForLog("first\nok\n")
        // Without a window or a shown conversation.
        shown = nil
        scene.invalidate()
        try await a.emit(second)
        try await waitForLog("first\nok\nsecond\nok\n")

        var answers = await a.client.answers
        XCTAssertEqual(answers, [Answer(request: first, allow: true), Answer(request: second, allow: true)])
        answers = await b.client.answers
        XCTAssertEqual(answers, [])
        XCTAssertEqual(b.session.approvals, [other])
        await a.session.close()
        await b.session.close()
    }

    func testOnlyTheLatestEventOfAnApprovalCanAllowIt() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try await load("review", """
        \(defineTry)
        \(on("approval-waiting", """
        if not event.isUpdate then \(waitForRelease) end
        \(append("event.approval.details[1] .. ' ' .. try(event, 'quetzal.approval.allow', { snapshot = event.approval.snapshot })"))
        """))
        """)
        let changed = ApprovalSession.request("rm")
        try await approvals.emit(ApprovalSession.request("ls"), changed)
        try release()
        try await waitForLog("ls \(targetGone)\nrm ok\n")
        let answers = await approvals.client.answers
        XCTAssertEqual(answers, [Answer(request: changed, allow: true)])
        await approvals.session.close()
    }

    func testOperationsFailAfterCloseSessionAndWorkAfterADisconnect() async throws {
        try await load("review", """
        \(defineTry)
        \(on("session-closed", """
        \(waitForRelease)
        \(append("event.reason .. ' ' .. try(event, 'quetzal.test.echo', { value = 1 })"))
        \(append("try(event, 'quetzal.approval.list')"))
        if event.reason == 'disconnected' then \(append("#event:invoke('quetzal.approval.list')")) end
        """))
        """)
        let closed = try await ApprovalSession(), resumed = try await ApprovalSession(), disconnected = try await ApprovalSession()
        for approvals in [closed, resumed, disconnected] { try adopt(approvals) }
        try await disconnected.emit(ApprovalSession.request())
        await closed.session.closeKeepingRecord()
        await resumed.session.closeKeepingRecord()
        try await resumed.resume()
        try await disconnected.disconnect()
        try release()
        let gone = "target-gone: The session was closed."
        try await waitForLog("closed \(gone)\n\(gone)\nclosed \(gone)\n\(gone)\ndisconnected ok\nok\n0\n")
        XCTAssertEqual(echoed, [.integer(1)])
        for approvals in [closed, resumed, disconnected] { await approvals.session.close() }
    }

    func testAnEventBelongsToNoWindow() async throws {
        let approvals = try await ApprovalSession()
        shown = approvals.session
        scene = CommandScene(.settingsWindow)
        try await load("review", "\(defineTry)\n\(on("session-started", append("try(event, 'quetzal.test.settings')")))")
        try adopt(approvals)
        try await waitForLog("unavailable: The command doesn't run in this window.\n")
        await approvals.session.close()
    }

    func testEventsAndCommandsRunInTheOrderInWhichTheyHappened() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try await load("review", """
        \(command("hold", waitForRelease))
        \(command("run", append("'command'")))
        \(on("response-finished", append("event.status")))
        """)
        for name in ["hold", "run"] { invoke("review.\(name)") }
        try await approvals.complete("t1")
        invoke("review.run")
        try await approvals.complete("t2", "failed")
        try await approvals.complete("t3", "interrupted")
        invoke("review.run")
        XCTAssertEqual(try log(), "")
        try release()
        try await waitForLog("command\ncompleted\ncommand\nfailed\ninterrupted\ncommand\n")
        await approvals.session.close()
    }

    func testAfterAReloadOnlyNewRegistrationsReceiveEvents() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try await load("review", on("response-finished", "\(append("'old ' .. event.status")) \(waitForRelease) \(append("'old end'"))"))
        try await approvals.complete("t1")
        try await approvals.complete("t2", "failed")
        try await waitForLog("old completed\n")
        try await load("review", on("response-finished", append("'new ' .. event.status")))
        try release()
        try await waitForLog("old completed\nold end\n")
        try await approvals.complete("t3", "interrupted")
        try await waitForLog("old completed\nold end\nnew interrupted\n")

        try await load("review", command("run", append("'run'")))
        try await approvals.complete("t4")
        invoke("review.run")
        try await waitForLog("old completed\nold end\nnew interrupted\nrun\n")
        XCTAssertEqual(host.errors, [])
        await approvals.session.close()
    }

    func testAPluginDoesntReceiveEventsThatHappenWhileItLoads() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try write("review", "\(on("response-finished", append("event.status")))\n\(waitForRelease)")
        host.reload()
        try await approvals.complete("t1")
        XCTAssertFalse(registered("review"))
        try release()
        try await waitUntil { self.registered("review") }
        try await approvals.complete("t2", "failed")
        try await waitForLog("failed\n")
        await approvals.session.close()
    }

    func testAnEventArrivesOnceAfterAnEarlierNamedPluginFinishesLoading() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try write("a", waitForRelease)
        try await load("b", "\(on("response-finished", append("event.status")))\n\(command("run", append("'run'")))")
        try await approvals.complete("t1")
        try await waitForLog("completed\n")
        try release()
        try await waitUntil { self.registered("a") }
        try await approvals.complete("t2", "failed")
        invoke("b.run")
        try await waitForLog("completed\nfailed\nrun\n")
        await approvals.session.close()
    }

    func testARegistrationWithoutAnEventOrFunctionIsALoadError() async throws {
        try write("unknown", "\(command("run", ""))\n\(on("nothing", ""))")
        try write("nameless", "\nquetzal.on(nil, function() end)")
        try write("no-function", "\n\nquetzal.on('session-started')")
        try write("caught", "local ok, message = pcall(quetzal.on, 'nothing', print)\n\(command("run", append("message")))")
        host.reload()
        try await waitUntil { self.registered("caught") && self.host.errors.count == 3 }
        XCTAssertEqual(failure("unknown"), PluginFailure(position: position("unknown", 2), message: "“nothing” isn't an event"))
        XCTAssertFalse(registered("unknown"))
        XCTAssertEqual(failure("nameless")?.position, position("nameless", 2))
        XCTAssertEqual(failure("no-function"), PluginFailure(
            position: position("no-function", 3), message: "bad argument #2 to 'on' (function expected, got no value)"))
        invoke("caught.run")
        try await waitForLog("“nothing” isn't an event\n")
    }

    func testRegisteringAfterLoadingIsAnErrorAndAddsNothing() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try await load("review", "\(command("late", on("response-finished", append("'late'"))))\n\(command("run", append("'run'")))")
        invoke("review.late")
        try await waitUntil { self.host.errors.count == 1 }
        XCTAssertEqual(failure("review"), PluginFailure(position: position("review", 1),
                                                        message: "quetzal.on works only while init.lua runs"))
        try await approvals.complete("t1")
        invoke("review.run")
        try await waitForLog("run\n")
        await approvals.session.close()
    }

    func testAKeptEventHasItsValuesButCantInvoke() async throws {
        let approvals = try await ApprovalSession()
        try adopt(approvals)
        try await load("review", """
        \(defineTry)
        local former
        \(on("response-finished", """
        if former then \(append("former.error .. ' ' .. try(former, 'quetzal.test.echo', { value = 1 })")) end
        former = event
        """))
        """)
        try await approvals.complete("t1", "failed", error: "first")
        try await approvals.complete("t2", "failed", error: "second")
        try await waitForLog("first unavailable: ctx and event work only while their function runs.\n")
        XCTAssertEqual(echoed, [])
        await approvals.session.close()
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
        "quetzal.command('\(name)', { title = 'Example', run = function(ctx) \(body) end })"
    }

    /// Defines try, which returns "ok" or the code and message of the error.
    private let defineTry = """
    local function try(ctx, id, arguments) \
    local ok, err = pcall(ctx.invoke, ctx, id, arguments); \
    if ok then return 'ok' end; \
    return err.code .. ': ' .. err.message end
    """

    /// Commands that keep the first pending approval of a conversation and answer it later, maybe in another one.
    private var approver: String {
        """
        \(defineTry)
        local saved
        \(command("read", "saved = ctx:invoke('quetzal.approval.list')[1]; \(append("'read'"))"))
        \(command("allow", append("try(ctx, 'quetzal.approval.allow', { snapshot = saved.snapshot })")))
        \(command("decline", append("try(ctx, 'quetzal.approval.decline', { approval = saved.approval })")))
        """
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
        XCTAssertEqual(registry.invoke(CommandInvocation(id: CommandID(rawValue: id), arguments: NoArguments()), in: scene), .scheduled(nil))
    }

    private func route(_ key: String, surface: KeySurface = .composer) -> Bool {
        route(key, focus: KeyContext(scene: .mainWindow, surface: surface, phase: .setup), in: scene)
    }

    private func route(_ key: String, focus: KeyContext, in scene: CommandScene) -> Bool {
        registry.route(KeyStroke(name: key)!, repeating: false, focus: KeyFocus(context: focus), in: scene)
    }

    /// The commands listed for a loaded plugin.
    private func commands(_ plugin: String) -> [PluginStatus.Command] {
        guard case .loaded(let commands, _) = host.statuses.first(where: { $0.name == plugin })?.state else { return [] }
        return commands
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
