import XCTest
@testable import GlyvoxCore

/// AD-351: the iPhone's list of speech models marked the model in use whether or not its files
/// were there, while Home and the recording check refused it. All three read one judgement now.
final class LocalModelStateTests: XCTestCase {
    private let model = ASRConfig(kind: .senseVoice, language: "en")

    func testTheListHomeAndTheRecordingCheckAgree() {
        for installed in [true, false, nil] as [Bool?] {
            let listed = EngineSetupFacts.localModel(model) { _ in installed }
            let facts = EngineSetupFacts(installed: { _ in installed }, key: { _ in nil }, appleIntelligence: { nil }, cliInstalled: { _ in nil })
            XCTAssertEqual(listed, facts.speech(model))
            guard let installed else { continue }
            let environment = RecordingPrerequisites.Environment(
                microphoneAuthorized: false, accessibilityAuthorized: false, devices: [], defaultDeviceID: nil,
                readCredential: { _ in nil }, installed: { _ in installed })
            var refusal: EngineSetupIssue?
            do { try RecordingPrerequisites.checkEngines(asr: model, llm: LLMConfig(kind: .none), refinementEnabled: false, environment: environment) }
            catch { refusal = (error as? RecordingPrerequisiteError)?.issue }
            XCTAssertEqual(listed.issue, refusal)
            XCTAssertEqual(refusal == nil, installed)
        }
    }

    func testAModelInUseWithoutItsFilesOffersItsDownload() {
        let missing = EngineSetupStatus.issue(.speechModelMissing)
        XCTAssertEqual(LocalModelState(missing, isSelected: true), .inUseMissing)
        XCTAssertEqual(LocalModelState(missing, isSelected: false), .notInstalled)
        XCTAssertEqual(LocalModelState(.ready, isSelected: true), .inUse)
        XCTAssertEqual(LocalModelState(.ready, isSelected: false), .installed)
        // Until the files were looked at, the model in use keeps its mark.
        XCTAssertEqual(LocalModelState(.checking, isSelected: true), .inUse)
        XCTAssertEqual(LocalModelState(.checking, isSelected: false), .notInstalled)
        XCTAssertEqual([.inUse, .installed, .notInstalled, .inUseMissing].map(\LocalModelState.hasFiles), [true, true, false, false])
    }

    /// Home's button opens the page that fixes the problem it names.
    @MainActor func testASetupProblemNamesItsPage() throws {
        final class Recorder: AudioRecording, @unchecked Sendable {
            var isRecording: Bool { false }
            var levelHandler: (@Sendable (Float) -> Void)?
            var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
            func start(microphone: MicrophonePreference) throws { XCTFail("Nothing may record") }
            func stop() -> [Float] { [] }
            func cancel() {}
        }
        let folder = TestScratch.directory.appendingPathComponent("setup-page-\(UUID())")
        let suite = "setup-page-\(UUID())"
        defer { try? FileManager.default.removeItem(at: folder); TestScratch.removeDefaults(suite) }
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        var microphone = true, installed = false
        let dictation = MobileDictation(settings: settings, profiles: ProfileStore(directory: folder), dictionary: DictionaryStore(directory: folder),
                                        factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }), history: nil, recorder: Recorder()) {
            RecordingPrerequisites.Environment(
                microphoneAuthorized: microphone, accessibilityAuthorized: false, devices: [Microphone(id: 1, uid: "fixture", name: "Fixture")],
                defaultDeviceID: 1, readCredential: { _ in nil }, installed: { _ in installed }, appleIntelligenceUnavailable: { "Off" })
        }
        settings.asr = model
        settings.llm = LLMConfig(kind: .none)
        XCTAssertEqual(dictation.setupProblem(), .init(message: EngineSetupIssue.speechModelMissing.message, page: .speechModel))
        XCTAssertEqual(dictation.readinessIssue(), EngineSetupIssue.speechModelMissing.message)
        XCTAssertThrowsError(try dictation.start())
        installed = true
        XCTAssertNil(dictation.setupProblem())

        settings.asr = ASRConfig(kind: .groq, model: "whisper-large-v3", language: "en")
        XCTAssertEqual(dictation.setupProblem()?.page, .speechModel, "A missing key is added there")
        settings.asr = model
        for refinement in [LLMConfig(kind: .appleIntelligence), LLMConfig(kind: .groq, model: "m")] {
            settings.llm = refinement
            XCTAssertEqual(dictation.setupProblem()?.page, .refinement)
        }
        microphone = false
        XCTAssertEqual(dictation.setupProblem(), .init(message: RecordingPrerequisites.microphoneNotAllowed, page: nil))
    }
}
