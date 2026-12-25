import XCTest
@testable import Glyvox
@testable import GlyvoxCore

/// AD-367: the question before an online service receives anything, its answers, and where they are kept.
@MainActor
final class ServiceConsentsTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("consents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Beside the fixture's data, so removing the folder removes them too.
        defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func service(_ llm: LLMConfig) throws -> OnlineService { try XCTUnwrap(OnlineService(llm)) }

    func testAgreeDoesWhatWasAskedAndCancelChangesNothing() throws {
        let consents = ServiceConsents(defaults: defaults), settings = AppSettings(defaults: defaults)
        settings.llm = LLMConfig(kind: .none)
        var chosen = settings.llm
        chosen.selectOnPhone(.openAI)

        let question = try XCTUnwrap(consents.asking(OnlineService(chosen)) { settings.llm = chosen })
        XCTAssertEqual(question.service.name, LLMProviderKind.openAI.title)
        // Cancel only closes the question.
        XCTAssertEqual(settings.llm.kind, .none)
        XCTAssertTrue(consents.ids.isEmpty)
        XCTAssertFalse(consents.ledger.allows(question.service))

        consents.agree(to: question)
        XCTAssertEqual(settings.llm.kind, .openAI)
        XCTAssertTrue(consents.ledger.allows(question.service))

        // Asked once: another model of the same service is chosen at once.
        var asked = false
        XCTAssertNil(consents.asking(OnlineService(LLMConfig(kind: .openAI, model: "another"))) { asked = true })
        XCTAssertTrue(asked)
        // The same company's speech service is another question.
        XCTAssertNotNil(consents.asking(OnlineService(ASRConfig(kind: .openAI))) { XCTFail("chosen without an answer") })
    }

    func testNothingToAskIsDoneAtOnce() {
        let consents = ServiceConsents(defaults: defaults)
        var done = 0
        XCTAssertNil(consents.asking(OnlineService(ASRConfig(kind: .apple))) { done += 1 })
        XCTAssertNil(consents.asking(OnlineService(LLMConfig(kind: .appleIntelligence))) { done += 1 })
        // A server is asked about once it has an address, and again for another one.
        XCTAssertNil(consents.asking(OnlineService(LLMConfig(kind: .openAICompatible, baseURL: ""))) { done += 1 })
        XCTAssertEqual(done, 3)
        for address in ["http://192.168.1.20:1234/v1", "http://192.168.1.21:1234/v1"] {
            let question = consents.asking(OnlineService(LLMConfig(kind: .openAICompatible, baseURL: address))) {}
            XCTAssertNotNil(question, address)
            question.map(consents.agree(to:))
        }
        XCTAssertEqual(consents.services.map(\.name), ["http://192.168.1.20:1234", "http://192.168.1.21:1234"])
    }

    func testAnswersLastUntilWithdrawnAndUnknownOnesStay() throws {
        defaults.set(["speech:later-service"], forKey: "ios.agreedServices")
        let openAI = try service(LLMConfig(kind: .openAI)), groq = try service(LLMConfig(kind: .groq))
        let first = ServiceConsents(defaults: defaults)
        XCTAssertTrue(first.services.isEmpty)
        first.agree(to: openAI); first.agree(to: groq); first.agree(to: groq)

        let next = ServiceConsents(defaults: defaults)
        XCTAssertEqual(next.services, [openAI, groq])
        XCTAssertTrue(next.ledger.allows(openAI))
        var stopped: [OnlineService] = []
        next.onWithdraw = { service in
            XCTAssertFalse(next.ledger.allows(service), "refused before its work is stopped")
            stopped.append(service)
        }
        next.withdraw(openAI)
        XCTAssertEqual(stopped, [openAI])
        XCTAssertFalse(next.ledger.allows(openAI))
        XCTAssertTrue(next.ledger.allows(groq))
        XCTAssertEqual(ServiceConsents(defaults: defaults).ids, ["speech:later-service", groq.id])
    }

    /// The app's own container asks these answers: without them the factory allows everything, as on the Mac.
    func testTheAppRefusesWhatWasNotAgreedToAndPlainHTTPOutside() throws {
        let container = MobileContainer(defaults: defaults, directory: folder)
        defer { try? container.history?.close() }
        let openAI = try XCTUnwrap(OnlineService(ASRConfig(kind: .openAI)))
        XCTAssertNotNil(container.factory.refusal(to: openAI))
        container.consents.agree(to: openAI)
        XCTAssertNil(container.factory.refusal(to: openAI))
        container.consents.withdraw(openAI)
        XCTAssertNotNil(container.factory.refusal(to: openAI))

        let open = try service(LLMConfig(kind: .openAICompatible, baseURL: "http://8.8.8.8:1234/v1"))
        XCTAssertNil(container.consents.asking(open) {}, "nothing to ask about an address that is refused")
        container.consents.agree(to: open)
        XCTAssertEqual(container.factory.refusal(to: open)?.localizedDescription, OwnServerConnection.httpsNeeded)

        // localhost may still be saved from an earlier version.
        let here = try service(LLMConfig(kind: .openAICompatible, baseURL: "http://localhost:1234/v1"))
        XCTAssertFalse(here.canReceive, "never listed as waiting for an answer")
        XCTAssertEqual(container.factory.refusal(to: here)?.localizedDescription, OwnServerConnection.isThisDeviceMessage)
    }

    /// A new transcription takes the options chosen now, and one under way keeps its own service.
    func testTranscribeAsksAboutTheServiceThatWouldReceiveTheRecording() throws {
        let history = try HistoryStore(directory: folder), factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil })
        defer { try? history.close() }
        let runner = MediaJobRunner(history: history, directory: folder, factory: factory, credentialReader: { _ in nil })
        let controller = TranscribeController(history: history, factory: factory, directory: folder, speech: ASRConfig(), defaults: defaults,
                                              runner: runner, requestMicrophone: { false },
                                              activity: LiveActivityController(system: FixtureActivities()))
        let asset = try history.saveRecording(samples: [Float](repeating: 0.1, count: 16_000), source: .meeting)
        var document = try history.createDocument(asset: asset, title: "Talk", configuration: MediaConfiguration(engine: .soniox))
        controller.configuration = MediaConfiguration(identifySpeakers: false, localModel: .apple)
        XCTAssertNil(controller.service(for: document))
        document.remoteJobID = "22222222-2222-4222-8222-222222222222"
        XCTAssertEqual(controller.service(for: document)?.id, "speech:soniox")
    }
}
