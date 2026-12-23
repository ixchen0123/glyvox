import Foundation
import GlyvoxControl
import GlyvoxCore
import XCTest

/// AD-269: what Home, Models and `glyvox doctor` say about a cloud speech model
/// its provider retires. Dates are compared with an injected time.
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
        let date = gpt.dateText(.long)
        XCTAssertEqual(message(gpt, .appDefault, before), "GPT-4o Transcribe stops working on \(date). Choose another model.")
        XCTAssertEqual(message(whisper, .appDefault, before), "Whisper 1 may stop working on \(date). Choose another model.")
        for now in [day, after] {
            XCTAssertEqual(message(gpt, .appDefault, now), "GPT-4o Transcribe may have been retired on \(date). Choose another model.")
            XCTAssertEqual(message(whisper, .appDefault, now), "Whisper 1 may have been retired on \(date). Choose another model.")
        }
        let names = ["Email", "Notes"], list = ["“Email”", "“Notes”"].formatted(.list(type: .and))
        XCTAssertEqual(message(gpt, .profiles(names), before),
                       "GPT-4o Transcribe, used by \(list), stops working on \(date). Choose another model.")
        XCTAssertEqual(message(whisper, .profiles(names), before),
                       "Whisper 1, used by \(list), may stop working on \(date). Choose another model.")
        XCTAssertEqual(message(gpt, .profiles(["Email"]), after),
                       "GPT-4o Transcribe, used by “Email”, may have been retired on \(date). Choose another model.")
    }

    /// The details say whose date it is, so only OpenRouter's may be the maker's.
    func testDetailsSayWhereTheDateComesFrom() throws {
        let gpt = try retirement(.openAI, "gpt-4o-transcribe"), whisper = try retirement(.openRouter, "openai/whisper-1")
        let checked = gpt.checkedText(.long)
        XCTAssertEqual(ModelRetirementTag.detail(gpt), "Date as of \(checked). The provider may change it.")
        XCTAssertEqual(ModelRetirementTag.detail(whisper), "OpenAI’s date as of \(checked). OpenRouter hasn’t announced one.")
        let soniox = try retirement(.soniox, "stt-async-v5")
        XCTAssertEqual(ModelRetirementTag.label(soniox), "Switches automatically: \(soniox.dateText(.abbreviated))")
        XCTAssertEqual(ModelRetirementTag.detail(soniox),
                       "Soniox v6 takes over on \(soniox.dateText(.long)). You don’t need to do anything. Date as of \(checked). The provider may change it.")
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
        let issues = container.readiness.issueCount
        let ready = try await data("status")["ready"], ok = try await data("doctor")["ok"]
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

        // The provider switches by itself: worth knowing, nothing to act on.
        container.settings.asr.select(.assemblyAI)
        container.settings.asr.selectModel("universal-3-5-pro")
        let replaced = try await warnings()
        XCTAssertEqual(replaced.count, 1)
        XCTAssertEqual(replaced.first?["state"], "ok")
        XCTAssertNil(replaced.first?["next"]?.stringValue)
        XCTAssertTrue(replaced.first?["message"]?.stringValue?.contains("AssemblyAI-STT-3.7 on 2027-03-01") == true)
    }
}
