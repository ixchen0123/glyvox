import Foundation
@testable import GlyvoxCore
import Synchronization
import XCTest

/// Practice once turned the refinement setting off and on again, so LM Studio unloaded the
/// user's model and the next dictation waited for it (AD-347).
@MainActor
final class PracticeModelTests: XCTestCase {
    func testPracticeLeavesTheRefinementModelLoaded() async throws {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container, settings = container.settings
        settings.llm.select(.openAICompatible)
        settings.llm.baseURL = "http://localhost:1234/v1"
        settings.llm.model = "first"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeLMStudio.self]
        FakeLMStudio.unloads.withLock { $0 = [] }
        let models = ModelLifecycle(settings: settings, factory: container.factory, engineStatus: container.engineStatus,
                                    profiles: container.profiles, lmStudio: LMStudioControl(session: URLSession(configuration: configuration)))
        models.start(preloadsSpeech: false)
        await models.loadLLMIfNeeded()
        XCTAssertEqual(models.llmStatus.state, .loaded(instance: "first-1"))

        // The watcher sees a change a moment later, and both at once if it is late. It follows the idle
        // time too and passes it on in the same step, so a new one shows that it has looked (AD-348).
        func watcherLooks(_ minutes: Int) async throws {
            settings.idleUnloadMinutes = minutes
            let deadline = ContinuousClock.now + .seconds(10)
            while await container.factory.idleUnloadMinutes != minutes {
                guard ContinuousClock.now < deadline else { return XCTFail("The watcher never saw \(minutes) minutes") }
                try await Task.sleep(for: .milliseconds(1))
            }
        }
        settings.beginOnboardingPractice()
        try await watcherLooks(10)
        // A model it gives up stops being loaded in that same step.
        XCTAssertEqual(models.llmStatus.state, .loaded(instance: "first-1"))
        settings.endOnboardingPractice()
        try await watcherLooks(5)
        XCTAssertEqual(models.llmStatus.state, .loaded(instance: "first-1"))
        XCTAssertEqual(FakeLMStudio.unloads.withLock { $0 }, [])

        // The same watcher does unload it once the user chooses another model.
        settings.llm.model = "second"
        let deadline = ContinuousClock.now + .seconds(10)
        while FakeLMStudio.unloads.withLock({ $0.isEmpty }), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(FakeLMStudio.unloads.withLock { $0 }, ["/api/v1/models/unload"])
    }
}

/// Answers in place of a server; nothing reaches the network.
private final class FakeLMStudio: URLProtocol {
    static let unloads = Mutex<[String]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        if url.path.hasSuffix("/unload") { Self.unloads.withLock { $0.append(url.path) } }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"models":[{"key":"first","loaded_instances":[{"id":"first-1"}]},{"key":"second","loaded_instances":[]}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
