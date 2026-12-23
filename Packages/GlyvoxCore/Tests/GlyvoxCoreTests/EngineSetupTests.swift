import XCTest
@testable import GlyvoxCore

/// AD-276: the recording check, Home's app rules and the menu-bar icon share one
/// judgement of the speech and refinement setup. Facts are injected.
final class EngineSetupTests: XCTestCase {
    private func facts(installed: Bool? = true, key: EngineSetupFacts.Key? = .saved,
                       apple: EngineSetupFacts.AppleIntelligence? = .available, cli: Bool? = true) -> EngineSetupFacts {
        EngineSetupFacts(installed: { _ in installed }, key: { _ in key }, appleIntelligence: { apple }, cliInstalled: { _ in cli })
    }

    func testSpeech() {
        let local = ASRConfig(kind: .senseVoice, language: "en"), cloud = ASRConfig(kind: .groq, model: "whisper-large-v3", language: "en")
        let custom = ASRConfig(kind: .openAICompatible, model: "m", language: "en")
        XCTAssertEqual(facts().speech(local), .ready)
        XCTAssertEqual(facts(installed: nil).speech(local), .checking)
        XCTAssertEqual(facts(installed: false).speech(local), .issue(.speechModelMissing))
        XCTAssertEqual(facts().speech(cloud), .ready)
        XCTAssertEqual(facts(key: nil).speech(cloud), .checking)
        XCTAssertEqual(facts(key: .missing).speech(cloud), .issue(.speechKeyMissing))
        XCTAssertEqual(facts(key: .locked).speech(cloud), .issue(.speechKeyLocked))
        // A custom server may need no key, but a locked one is refused.
        for key in [EngineSetupFacts.Key.missing, nil] { XCTAssertEqual(facts(key: key).speech(custom), .ready) }
        XCTAssertEqual(facts(key: .locked).speech(custom), .issue(.speechKeyLocked))
        XCTAssertEqual(facts().speech(ASRConfig(kind: .openAICompatible, baseURL: "not a server", model: "m", language: "en")), .issue(.speechEndpoint))
        XCTAssertEqual(facts().speech(ASRConfig(kind: .openAICompatible, model: " ", language: "en")), .issue(.speechModelUnchosen))
        // The missing model comes before the key, which is not even read (AD-289).
        var unread = facts()
        unread.key = { _ in XCTFail("the key was read"); return .missing }
        XCTAssertEqual(unread.speech(ASRConfig(kind: .groq, language: "en")), .issue(.speechModelUnchosen))
        // A saved model that is not listed is used as it is.
        XCTAssertEqual(facts().speech(ASRConfig(kind: .groq, model: "a-newer-model", language: "en")), .ready)
        let english = WhisperModelVariant.allCases.first(where: \.isEnglishOnly)!.rawValue
        guard case .issue(.speechLanguage) = facts().speech(ASRConfig(kind: .whisperKit, whisperModel: english, language: "zh")) else {
            return XCTFail("an English-only model cannot take Chinese")
        }
    }

    func testRefinement() {
        let groq = LLMConfig(kind: .groq, model: "m")
        XCTAssertEqual(facts(key: .missing, apple: nil, cli: false).refinement(LLMConfig(kind: .none)), .ready)
        XCTAssertEqual(facts(key: nil).refinement(groq), .checking)
        XCTAssertEqual(facts(key: .missing).refinement(groq), .issue(.refinementKeyMissing))
        XCTAssertEqual(facts(key: .locked).refinement(groq), .issue(.refinementKeyLocked))
        XCTAssertEqual(facts(apple: nil).refinement(LLMConfig(kind: .appleIntelligence)), .checking)
        XCTAssertEqual(facts(apple: .unavailable("Off")).refinement(LLMConfig(kind: .appleIntelligence)), .issue(.appleIntelligence("Off")))
        XCTAssertEqual(facts(cli: nil).refinement(LLMConfig(kind: .codex)), .checking)
        XCTAssertEqual(facts(cli: false).refinement(LLMConfig(kind: .codex)), .issue(.refinementCLI))
        XCTAssertEqual(facts(key: .missing).refinement(LLMConfig(kind: .openAICompatible, model: "m")), .ready)
        XCTAssertEqual(facts().refinement(LLMConfig(kind: .openAICompatible, baseURL: "not a server")), .issue(.refinementEndpoint))
        // Without a model (AD-284): a missing or locked key comes first, one still being
        // looked for does not hide it. Command-line tools choose their own.
        let unchosen = LLMConfig(kind: .groq)
        XCTAssertEqual(facts().refinement(unchosen), .issue(.refinementModelUnchosen))
        XCTAssertEqual(facts(key: nil).refinement(unchosen), .issue(.refinementModelUnchosen))
        XCTAssertEqual(facts(key: .missing).refinement(unchosen), .issue(.refinementKeyMissing))
        XCTAssertEqual(facts().refinement(LLMConfig(kind: .openAICompatible)), .issue(.refinementModelUnchosen))
        XCTAssertEqual(facts().refinement(LLMConfig(kind: .codex)), .ready)
    }

    /// The recording check refuses with the shared judgement's own message.
    func testTheRecordingCheckThrowsTheSameIssue() {
        let environment = RecordingPrerequisites.Environment(
            microphoneAuthorized: false, accessibilityAuthorized: false, devices: [], defaultDeviceID: nil,
            readCredential: { _ in nil }, installed: { _ in false }, appleIntelligenceUnavailable: { "Off" })
        func refusal(_ asr: ASRConfig, _ llm: LLMConfig = LLMConfig(kind: .none)) -> String? {
            do { try RecordingPrerequisites.checkEngines(asr: asr, llm: llm, refinementEnabled: true, environment: environment); return nil }
            catch { return error.localizedDescription }
        }
        let custom = ASRConfig(kind: .openAICompatible, model: "m", language: "en")
        XCTAssertNil(refusal(custom))
        XCTAssertEqual(refusal(ASRConfig(kind: .senseVoice, language: "en")), EngineSetupIssue.speechModelMissing.message)
        XCTAssertEqual(refusal(ASRConfig(kind: .groq, model: "whisper-large-v3", language: "en")), EngineSetupIssue.speechKeyMissing.message)
        XCTAssertEqual(refusal(ASRConfig(kind: .groq, language: "en")), RecordingPrerequisites.missingSpeechModel)
        XCTAssertEqual(refusal(custom, LLMConfig(kind: .groq)), EngineSetupIssue.refinementKeyMissing.message)
        XCTAssertEqual(refusal(custom, LLMConfig(kind: .appleIntelligence)), "Off")
        XCTAssertEqual(refusal(custom, LLMConfig(kind: .openAICompatible, baseURL: "not a server")), EngineSetupIssue.refinementEndpoint.message)
        XCTAssertEqual(refusal(custom, LLMConfig(kind: .openAICompatible)), RecordingPrerequisites.missingRefinementModel)
    }
}
