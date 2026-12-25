import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import XCTest

/// AD-269, AD-342: what Home, Models and `glyvox doctor` say about a cloud speech or
/// refinement model its provider retires. Dates are compared with an injected time.
@MainActor
final class ModelRetirementTests: ControlTestCase {
    private func retirement(_ kind: ASRProviderKind, _ model: String) throws -> SpeechModelRetirement {
        try XCTUnwrap(SpeechModelRetirement.of(kind, model: model))
    }

    func testMessagesNameTheModelTheDateAndEachProfile() throws {
        let gpt = try retirement(.openAI, "gpt-4o-transcribe"), whisper = try retirement(.openRouter, "openai/whisper-1")
        let before = gpt.date.addingTimeInterval(-1), day = gpt.date, after = gpt.date.addingTimeInterval(90 * 86_400)
        func message(_ entry: SpeechModelRetirement, _ use: SpeechModelRetirementNotice.Use, _ now: Date) -> String {
            SpeechModelRetirementNotice(retirement: entry, use: use).message(at: now)
        }
        let date = gpt.dateText(.long), replacement = "The provider’s replacement, GPT-Transcribe, is already in Models."
        XCTAssertEqual(message(gpt, .appDefault, before), "GPT-4o Transcribe stops working on \(date). Choose another model. \(replacement)")
        XCTAssertEqual(message(whisper, .appDefault, before), "Whisper 1 may stop working on \(date). Choose another model.")
        for now in [day, after] {
            XCTAssertEqual(message(gpt, .appDefault, now), "GPT-4o Transcribe may have been retired on \(date). Choose another model. \(replacement)")
            XCTAssertEqual(message(whisper, .appDefault, now), "Whisper 1 may have been retired on \(date). Choose another model.")
        }
        let names = ["Email", "Notes"], list = ["“Email”", "“Notes”"].formatted(.list(type: .and))
        XCTAssertEqual(message(gpt, .profiles(names), before),
                       "GPT-4o Transcribe, used by \(list), stops working on \(date). Choose another model. \(replacement)")
        XCTAssertEqual(message(whisper, .profiles(names), before),
                       "Whisper 1, used by \(list), may stop working on \(date). Choose another model.")
        XCTAssertEqual(message(gpt, .profiles(["Email"]), after),
                       "GPT-4o Transcribe, used by “Email”, may have been retired on \(date). Choose another model. \(replacement)")
    }

    /// AD-344: whoever reads that a model goes away also reads that its replacement can be chosen now.
    func testMistralsReplacementIsNamedOnHomeAndInModels() throws {
        let voxtral = try retirement(.mistral, "voxtral-mini-latest"), date = voxtral.dateText(.long)
        let replacement = "The provider’s replacement, Voxtral Mini Transcribe 3 (Preview), is already in Models."
        func message(_ use: SpeechModelRetirementNotice.Use, _ now: Date) -> String {
            SpeechModelRetirementNotice(retirement: voxtral, use: use).message(at: now)
        }
        XCTAssertEqual(message(.appDefault, voxtral.date.addingTimeInterval(-1)),
                       "Voxtral Mini Transcribe stops working on \(date). Choose another model. \(replacement)")
        XCTAssertEqual(message(.profiles(["Email"]), voxtral.date),
                       "Voxtral Mini Transcribe, used by “Email”, may have been retired on \(date). Choose another model. \(replacement)")
        XCTAssertEqual(ModelRetirementTag.detail(voxtral),
                       "\(replacement) Date as of \(voxtral.checkedText(.long)). The provider may change it.")
    }

    /// The details say whose date it is, so only OpenRouter's may be the maker's.
    func testDetailsSayWhereTheDateComesFrom() throws {
        let gpt = try retirement(.openAI, "gpt-4o-transcribe"), whisper = try retirement(.openRouter, "openai/whisper-1")
        let checked = gpt.checkedText(.long)
        XCTAssertEqual(ModelRetirementTag.detail(gpt),
                       "The provider’s replacement, GPT-Transcribe, is already in Models. Date as of \(checked). The provider may change it.")
        XCTAssertEqual(ModelRetirementTag.detail(whisper), "OpenAI’s date as of \(checked). OpenRouter hasn’t announced one.")
        let soniox = try retirement(.soniox, "stt-async-v5")
        XCTAssertEqual(ModelRetirementTag.label(soniox), "Switches automatically: \(soniox.dateText(.abbreviated))")
        XCTAssertEqual(ModelRetirementTag.detail(soniox),
                       "Soniox v6 takes over on \(soniox.dateText(.long)). You can choose it now or do nothing. Date as of \(checked). The provider may change it.")
        for entry in SpeechModelRetirement.all where !entry.isAnnounced {
            XCTAssertEqual(entry.kind, .openRouter)
            let maker = entry.model.hasPrefix("openai/") ? "OpenAI" : "Mistral"
            XCTAssertEqual(ModelRetirementTag.detail(entry), "\(maker)’s date as of \(checked). OpenRouter hasn’t announced one.")
        }
    }

    /// A retiring model still works, so it warns without blocking dictation or
    /// turning setup, `ready` or `ok` into a problem.
    func testRetiringModelWarnsWithoutCountingAsASetupProblem() async throws {
        container.settings.asr.select(.openAI)
        container.settings.asr.selectModel("gpt-transcribe")
        // The commands measure what is installed; until then nothing missing counts.
        let ready = try await data("status")["ready"], ok = try await data("doctor")["ok"]
        let issues = container.readiness.issueCount
        func warnings() async throws -> [[String: JSONValue]] {
            (try await data("doctor")["checks"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["id"] == "speech-retirement" }
        }
        let none = try await warnings()
        XCTAssertTrue(none.isEmpty)

        container.settings.asr.selectModel("gpt-4o-transcribe")
        XCTAssertEqual(container.readiness.issueCount, issues)
        let readyNow = try await data("status")["ready"], okNow = try await data("doctor")["ok"]
        XCTAssertEqual(readyNow, ready)
        XCTAssertEqual(okNow, ok)
        let found = try await warnings()
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?["state"], "warning")
        XCTAssertEqual(found.first?["next"], "glyvox models list --location cloud")
        XCTAssertTrue(found.first?["message"]?.stringValue?.contains("2027-02-26") == true)
        XCTAssertTrue(found.first?["message"]?.stringValue?.contains("GPT-Transcribe (gpt-transcribe), can be chosen now") == true)

        // The provider switches by itself: worth knowing, nothing to act on.
        container.settings.asr.select(.assemblyAI)
        container.settings.asr.selectModel("universal-3-5-pro")
        let replaced = try await warnings()
        XCTAssertEqual(replaced.count, 1)
        XCTAssertEqual(replaced.first?["state"], "ok")
        XCTAssertNil(replaced.first?["next"]?.stringValue)
        XCTAssertTrue(replaced.first?["message"]?.stringValue?.contains("AssemblyAI-STT-3.7 on 2027-03-01") == true)
        XCTAssertTrue(replaced.first?["message"]?.stringValue?.contains("assemblyai-stt-3-7 can be chosen now") == true)

        container.settings.asr.select(.mistral)
        container.settings.asr.selectModel("voxtral-mini-latest")
        let voxtral = try await warnings()
        XCTAssertEqual(voxtral.first?["state"], "warning")
        XCTAssertTrue(voxtral.first?["message"]?.stringValue?.contains("(voxtral-mini-transcribe-3-0), can be chosen now") == true)
    }

    /// The model, the day and what becomes of a dictation afterwards.
    func testRefinementMessagesSayThatDictationGoesOnWithRawText() throws {
        let opus = try XCTUnwrap(RefinementModelRetirement.of(.anthropic, model: "claude-opus-4-5"))
        let date = opus.dateText(.long), before = opus.date.addingTimeInterval(-1)
        XCTAssertEqual(opus.message(at: before),
                       "Claude Opus 4.5 stops working on \(date). Dictation will then use raw text without refinement. Choose another refinement model.")
        XCTAssertEqual(opus.detail(at: before), "Stops working on \(date). Dictation will then use raw text.")
        for now in [opus.date, opus.date.addingTimeInterval(90 * 86_400)] {
            XCTAssertEqual(opus.message(at: now),
                           "Claude Opus 4.5 may have been retired on \(date). If so, dictation uses raw text without refinement. Choose another refinement model.")
            XCTAssertEqual(opus.detail(at: now), "May have been retired on \(date). If refinement fails, choose another model.")
        }
        let gemini = try XCTUnwrap(RefinementModelRetirement.of(.gemini, model: "gemini-2.5-pro"))
        for now in [gemini.date.addingTimeInterval(-1), gemini.date] {
            XCTAssertEqual(gemini.detail(at: now),
                           "From \(gemini.dateText(.long)), Gemini 3.8 Flash answers instead. You don’t need to do anything.")
        }
    }

    func testARetiringRefinementModelWarnsWithoutCountingAsASetupProblem() async throws {
        container.settings.llm.select(.openAI)
        container.settings.llm.model = "gpt-6-luna"
        // The commands measure what is installed; until then nothing missing counts.
        let ready = try await data("status")["ready"], ok = try await data("doctor")["ok"]
        let issues = container.readiness.issueCount
        func checks(at now: Date) -> [ReadinessChecks.Check] {
            ReadinessChecks(container: container).retirements(at: now).filter { $0.id == "refinement-retirement" }
        }
        let mini = try XCTUnwrap(RefinementModelRetirement.of(.openAI, model: "gpt-4.1-mini"))
        XCTAssertTrue(checks(at: mini.date).isEmpty)

        container.settings.llm.model = "gpt-4.1-mini"
        XCTAssertEqual(container.readiness.issueCount, issues)
        let readyNow = try await data("status")["ready"], doctor = try await data("doctor")
        XCTAssertEqual(readyNow, ready)
        XCTAssertEqual(doctor["ok"], ok)
        let listed = (doctor["checks"]?.arrayValue ?? []).compactMap(\.objectValue).filter { $0["id"] == "refinement-retirement" }
        XCTAssertEqual(listed.count, 1)
        for (now, words) in [(mini.date.addingTimeInterval(-1), "is due to stop working on 2027-01-14"), (mini.date, "may have been retired on 2027-01-14")] {
            let found = try XCTUnwrap(checks(at: now).first)
            XCTAssertEqual(found.state, .warning)
            XCTAssertEqual(found.next, "glyvox refinement models openAI")
            XCTAssertTrue(found.message.contains("GPT-4.1 Mini") && found.message.contains(words) && found.message.contains("raw text"), found.message)
        }

        // Nothing is refined, so there is nothing to choose.
        container.profiles.setActive(RefinementProfile.verbatimID)
        XCTAssertTrue(checks(at: mini.date).isEmpty)
        container.profiles.setActive(RefinementProfile.cleanID)
        let kept = container.settings.llm.model
        container.settings.llm.select(.none)
        XCTAssertTrue(checks(at: mini.date).isEmpty)
        XCTAssertEqual(kept, "gpt-4.1-mini", "Glyvox never replaces the choice")

        // Google answers with another model by itself: worth knowing, nothing to act on.
        container.settings.llm.select(.gemini)
        container.settings.llm.model = "gemini-2.5-flash"
        let answered = try XCTUnwrap(checks(at: mini.date).first)
        XCTAssertEqual(answered.state, .ok)
        XCTAssertNil(answered.next)
        XCTAssertTrue(answered.message.contains("Gemini 3.5 Flash Lite from 2026-12-01"), answered.message)
    }

    /// AD-391: Home, Models and `doctor` give OpenRouter's own date for a speech model in one voice.
    func testOpenRoutersSpeechDateReadsTheSameEverywhereAndIsNotASetupProblem() async throws {
        let settings = container.settings, dates = settings.openRouterDates
        let lastDay = SpeechModelRetirement.day(2099, 1, 14), model = "openai/whisper-1"
        settings.asr.select(.openRouter)
        settings.asr.selectModel(model)
        func checks(at now: Date) -> [ReadinessChecks.Check] {
            ReadinessChecks(container: container).retirements(at: now).filter { $0.id == "speech-retirement" }
        }
        let maker = try retirement(.openRouter, model)
        XCTAssertEqual(ModelRetirementTag(settings.asr, dates: dates)?.label, ModelRetirementTag.label(maker))
        let issues = container.readiness.issueCount

        dates.fetch = { _ in lastDay }
        dates.delivered(transcribedBy: settings.asr) { true }
        await dates.request?.value
        XCTAssertEqual(container.readiness.issueCount, issues)
        let found = checks(at: lastDay)
        XCTAssertEqual(found.map(\.message), ["OpenRouter may remove Whisper 1, used by the app default, after 2099-01-14."],
                       "The maker's date is not repeated beside it")
        XCTAssertEqual(found.first?.state, .warning)
        XCTAssertEqual(found.first?.next, "glyvox models list --location cloud")
        XCTAssertTrue(checks(at: lastDay.addingTimeInterval(86_400)).isEmpty)

        let notice = try XCTUnwrap(settings.openRouterSpeechNotices(profiles: container.profiles, at: lastDay).first)
        XCTAssertEqual(notice.message, "OpenRouter may remove Whisper 1 after \(notice.notice.dateText()). Choose another model.")
        let bound = OpenRouterDates.SpeechNotice(model: model, notice: notice.notice, use: .profiles(["Email"]))
        XCTAssertEqual(bound.message, "OpenRouter may remove Whisper 1, used by “Email”, after \(notice.notice.dateText()). Choose another model.")
        let tag = try XCTUnwrap(ModelRetirementTag(settings.asr, dates: dates))
        XCTAssertEqual(tag.label, "Expected retirement: \(notice.notice.dateText(.abbreviated))")
        XCTAssertFalse(tag.detail.contains("hasn’t announced"), tag.detail)
        XCTAssertTrue(tag.detail.hasSuffix("The provider may change it."), tag.detail)
    }

    /// OpenRouter's own date never reads as the maker retiring the model, and `doctor` only
    /// repeats what an earlier dictation learned.
    func testOpenRoutersDateNamesOpenRouterAndIsNotASetupProblem() async throws {
        let dates = container.settings.openRouterDates, lastDay = RefinementModelRetirement.day(2027, 1, 14)
        XCTAssertNil(dates.fetch, "Isolated data never reaches OpenRouter")
        container.settings.llm.select(.openRouter)
        container.settings.llm.model = "openai/gpt-4.1-mini"
        func checks(at now: Date) -> [ReadinessChecks.Check] { ReadinessChecks(container: container).retirements(at: now) }
        XCTAssertTrue(checks(at: lastDay).isEmpty)
        let issues = container.readiness.issueCount

        dates.fetch = { _ in lastDay }
        dates.delivered(refinedBy: container.settings.llm) { true }
        await dates.request?.value
        XCTAssertEqual(container.readiness.issueCount, issues)
        let found = try XCTUnwrap(checks(at: lastDay).first)
        XCTAssertEqual(found.id, "refinement-retirement")
        XCTAssertEqual(found.state, .warning)
        XCTAssertEqual(found.message, "OpenRouter may remove GPT-4.1 Mini, used for refinement, after 2027-01-14. Dictation would then use the raw text.")
        XCTAssertEqual(found.next, "glyvox refinement models openRouter")
        XCTAssertTrue(checks(at: lastDay.addingTimeInterval(86_400)).isEmpty)

        let notice = try XCTUnwrap(dates.notice(for: container.settings.llm, at: lastDay)), date = notice.dateText()
        XCTAssertEqual(notice.message,
                       "OpenRouter may remove GPT-4.1 Mini after \(date). Dictation would then use raw text without refinement. Choose another refinement model.")
        XCTAssertEqual(notice.detail, "OpenRouter may remove this model after \(date). Dictation would then use raw text.")
        container.profiles.setActive(RefinementProfile.verbatimID)
        XCTAssertTrue(checks(at: lastDay).isEmpty)
    }
}
