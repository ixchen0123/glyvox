import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// Runs `glyvox` commands through the router, as the socket does, on isolated data.
@MainActor
class ControlTestCase: XCTestCase {
    var fixture: IsolatedContainer!
    var container: AppContainer { fixture.container }

    override func setUp() async throws {
        fixture = IsolatedContainer()
        container.settings.commandLineEnabled = true
    }

    override func tearDown() async throws {
        container.controlServer.stop()
        fixture.tearDown()
        fixture = nil
    }

    func run(_ command: String, _ args: [String: JSONValue] = [:],
             client: Int = ControlProtocol.version) async -> ControlReply {
        let request = ControlRequest(v: client, command: command, args: args)
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        return await ControlRouter(container: container, staging: staging)
            .perform(request, cancellation: ControlCancellation()) { _ in }
    }

    func data(_ command: String, _ args: [String: JSONValue] = [:]) async throws -> [String: JSONValue] {
        switch await run(command, args) {
        case .result(let result): return result.data
        case .failure(let error): throw error
        case .event: throw ControlError(.internal, "An event is not a reply.")
        }
    }

    func error(_ command: String, _ args: [String: JSONValue] = [:],
               client: Int = ControlProtocol.version) async -> ControlError? {
        if case .failure(let error) = await run(command, args, client: client) { error } else { nil }
    }
}
