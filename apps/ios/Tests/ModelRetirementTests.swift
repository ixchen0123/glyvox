import GlyvoxCore
import XCTest
@testable import Glyvox

/// What the iPhone says about a cloud model its provider retires (AD-349), and where. Dates come
/// from Core's lists and are compared with an injected time.
@MainActor
final class ModelRetirementTests: XCTestCase {
    /// Settings and profiles in a folder of their own.
    private func stores() throws -> (settings: AppSettings, profiles: ProfileStore) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("glyvox-retirement-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: folder.appendingPathComponent("preferences").path))
        return (AppSettings(defaults: defaults), ProfileStore(directory: folder))
    }

    private func speech(_ kind: ASRProviderKind, _ model: String) throws -> SpeechModelRetirement {
        try XCTUnwrap(SpeechModelRetirement.of(kind, model: model))
    }

    func testHomeRemindsOnlyWhoeverUsesASpeechModelThatStops() throws {
        let (settings, profiles) = try stores()
        func reminded() -> String? { SpeechModelRetirement.needingChoice(profiles: profiles, settings: settings)?.model }
        settings.asr.select(.apple)
        XCTAssertNil(reminded())
        for entry in SpeechModelRetirement.all {
            settings.asr.select(entry.kind)
            settings.asr.selectModel(entry.model)
            // The provider's own switch needs nobody, so only the Speech model page explains it.
            XCTAssertEqual(reminded(), entry.replacement == nil ? entry.model : nil)
            // A reminder never changes the choice.
            XCTAssertEqual(settings.asr.speechModelID, entry.model)
        }
        settings.asr.select(.openAI)
        settings.asr.selectModel("gpt-transcribe")
        XCTAssertNil(reminded())
    }

    func testHomeRemindsOfARefinementModelOnlyWhileTheProfileRefines() throws {
        let (settings, profiles) = try stores()
        func reminded() -> Bool { RefinementModelRetirement.needingChoice(profiles: profiles, settings: settings) != nil }
        profiles.setActive(RefinementProfile.cleanID)
        settings.llm.select(.anthropic)
        settings.llm.model = "claude-opus-4-5"
        XCTAssertTrue(reminded())
        profiles.setActive(RefinementProfile.verbatimID)
        XCTAssertFalse(reminded())
        profiles.setActive(RefinementProfile.cleanID)
        settings.llm.select(.gemini)
        settings.llm.model = "gemini-2.5-pro"
        XCTAssertFalse(reminded())
        settings.llm.select(.none)
        XCTAssertFalse(reminded())
    }

    func testSpeechSentencesNameTheDayAndWhatCanBeChosenNow() throws {
        let gpt = try speech(.openAI, "gpt-4o-transcribe"), whisper = try speech(.openRouter, "openai/whisper-1")
        let date = gpt.dateText(.long), checked = gpt.checkedText(.long), before = gpt.date.addingTimeInterval(-1)
        let next = "The provider’s replacement, GPT-Transcribe, can be chosen now."
        XCTAssertEqual(gpt.message(at: before), "GPT-4o Transcribe stops working on \(date). Choose another model. \(next)")
        XCTAssertEqual(whisper.message(at: before), "Whisper 1 may stop working on \(date). Choose another model.")
        XCTAssertEqual(gpt.detail(at: before), "Stops working on \(date). \(next) Date as of \(checked). The provider may change it.")
        XCTAssertEqual(whisper.detail(at: before),
                       "May stop working on \(date). OpenAI’s date as of \(checked). OpenRouter hasn’t announced one.")
        XCTAssertEqual(gpt.message(at: gpt.date), "GPT-4o Transcribe may have been retired on \(date). Choose another model. \(next)")
        XCTAssertEqual(whisper.message(at: gpt.date), "Whisper 1 may have been retired on \(date). Choose another model.")
        XCTAssertTrue(gpt.detail(at: gpt.date).hasPrefix("May have been retired on \(date). "))

        let soniox = try speech(.soniox, "stt-async-v5")
        for now in [soniox.date.addingTimeInterval(-1), soniox.date] {
            XCTAssertEqual(soniox.detail(at: now),
                           "Soniox v6 takes over on \(soniox.dateText(.long)). You can choose it now or do nothing. Date as of \(checked). The provider may change it.")
        }
    }

    func testTheModelMenuMarksEachRetiringModel() throws {
        let short = try speech(.openAI, "gpt-4o-transcribe").dateText(.abbreviated)
        XCTAssertEqual(try speech(.openAI, "gpt-4o-transcribe").label, "Retirement: \(short)")
        XCTAssertEqual(try speech(.openRouter, "openai/whisper-1").label, "Expected retirement: \(short)")
        let soniox = try speech(.soniox, "stt-async-v5")
        XCTAssertEqual(soniox.label, "Switches automatically: \(soniox.dateText(.abbreviated))")
    }

    func testRefinementSentencesSayThatDictationGoesOnWithRawText() throws {
        let opus = try XCTUnwrap(RefinementModelRetirement.of(.anthropic, model: "claude-opus-4-5"))
        let date = opus.dateText(.long), before = opus.date.addingTimeInterval(-1)
        XCTAssertEqual(opus.message(at: before),
                       "Claude Opus 4.5 stops working on \(date). Dictation will then use raw text without refinement. Choose another refinement model.")
        XCTAssertEqual(opus.detail(at: before), "Stops working on \(date). Dictation will then use raw text.")
        XCTAssertEqual(opus.message(at: opus.date),
                       "Claude Opus 4.5 may have been retired on \(date). If so, dictation uses raw text without refinement. Choose another refinement model.")
        XCTAssertEqual(opus.detail(at: opus.date), "May have been retired on \(date). If refinement fails, choose another model.")
        let gemini = try XCTUnwrap(RefinementModelRetirement.of(.gemini, model: "gemini-2.5-pro"))
        XCTAssertEqual(gemini.detail(at: gemini.date),
                       "From \(gemini.dateText(.long)), Gemini 3.8 Flash answers instead. You don’t need to do anything.")
    }
}
