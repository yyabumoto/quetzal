import XCTest
@testable import Quetzal

/// Checks that a plugin can give the arguments of every built-in command.
@MainActor
final class BuiltInCommandTests: XCTestCase {
    /// Arguments of each built-in command, with a value in every field.
    private let samples: [String: any Codable & Equatable & Sendable] = [
        "quetzal.approval.allow": ApprovalCommands.Allow(snapshot: UUID()),
        "quetzal.approval.decline": ApprovalCommands.Decline(approval: UUID()),
        "quetzal.approval.list": NoArguments(),
        "quetzal.plugins.reload": NoArguments()
    ]

    private nonisolated struct Received: Codable, Sendable {
        let id: String
        let arguments: JSON
    }

    func testArgumentsOfEveryBuiltInCommandGoThroughAPlugin() async throws {
        let app = CommandRegistry()
        let unused = PluginHost(folder: URL(filePath: "/nonexistent"), registry: app, alerts: PluginAlerts { _ in })
        try app.registerBuiltIns(CommandContribution(commands: AppDelegate.builtInCommands(plugins: unused)))
        let commands = app.builtInCommands
        XCTAssertEqual(commands.map(\.id.rawValue), samples.keys.sorted(), "Add arguments of a new command to samples.")

        let received = try await sendThroughAPlugin(samples.mapValues { try CommandArguments.encode($0) })
        for command in commands {
            guard let sample = samples[command.id.rawValue], let json = received[command.id.rawValue] else {
                XCTFail("\(command.id.rawValue) has no arguments.")
                continue
            }
            do {
                let arguments = try command.convert(json)
                XCTAssertTrue(isEqual(sample, arguments), "\(command.id.rawValue): \(sample) became \(arguments)")
            } catch {
                XCTFail("\(command.id.rawValue): \(error.reason)")
            }
        }
    }

    private func isEqual<Sample: Equatable>(_ sample: Sample, _ arguments: any Sendable) -> Bool {
        arguments as? Sample == sample
    }

    /// Returns what values become when a plugin gets them as the result of a command and uses them as arguments.
    private func sendThroughAPlugin(_ values: [String: JSON]) async throws -> [String: JSON] {
        let folder = FileManager.default.temporaryDirectory.appending(path: "BuiltInCommandTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appending(path: "pass"), withIntermediateDirectories: true)
        try """
        quetzal.command("run", { title = "Run", run = function(ctx)
          for id, value in pairs(ctx:invoke("quetzal.test.values")) do
            ctx:invoke("quetzal.test.receive", { id = id, arguments = value })
          end
        end })
        """.write(to: folder.appending(path: "pass/init.lua"), atomically: true, encoding: .utf8)

        let registry = CommandRegistry()
        var received: [String: JSON] = [:]
        try registry.registerBuiltIns(CommandContribution(commands: [
            RegisteredCommand(CommandDefinition<NoArguments>(
                id: CommandID(rawValue: "quetzal.test.values"), title: "Values", scene: .application
            ) { _, _ in .performed(.object(values)) }),
            RegisteredCommand(CommandDefinition<Received>(
                id: CommandID(rawValue: "quetzal.test.receive"), title: "Receive", scene: .application
            ) { arguments, _ in
                received[arguments.id] = arguments.arguments
                return .performed()
            })
        ]))
        let host = PluginHost(folder: folder, registry: registry, alerts: PluginAlerts { _ in })
        defer {
            try? FileManager.default.removeItem(at: folder)
            // Ends the plugin's thread.
            host.reload()
        }
        host.reload()
        let run = CommandInvocation(id: CommandID(rawValue: "pass.run"), arguments: NoArguments())
        let scene = CommandScene(.application)
        let deadline = ContinuousClock.now + .seconds(10)
        while registry.availability(of: run, in: scene) != .available, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(registry.invoke(run, in: scene), .scheduled(nil))
        while received.count < values.count, host.errors.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(host.errors, [])
        return received
    }
}
