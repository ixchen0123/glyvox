import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-342: cloud refinement models their provider retires. Dates are compared with an
/// injected time, and replies come from a fake network without any key.
@MainActor
final class RefinementModelRetirementTests: XCTestCase {
    private func date(_ text: String) throws -> Date { try XCTUnwrap(ISO8601DateFormatter().date(from: text)) }

    private func retirement(_ kind: LLMProviderKind, _ model: String) throws -> RefinementModelRetirement {
        try XCTUnwrap(RefinementModelRetirement.of(kind, model: model), "\(kind) \(model)")
    }

    func testEveryRetirementHasOneDayAndAnOfficialSource() throws {
        let hosts: [LLMProviderKind: String] = [.openAI: "developers.openai.com", .anthropic: "platform.claude.com", .gemini: "aistudio.google.com"]
        var ids: Set<String> = [], titles: Set<String> = []
        for entry in RefinementModelRetirement.all {
            XCTAssertEqual(entry.source.host, hosts[entry.kind], entry.title)
            XCTAssertEqual(entry.source.scheme, "https")
            for model in entry.models {
                XCTAssertTrue(ids.insert("\(entry.kind.rawValue)/\(model)").inserted, "\(model) is listed twice")
                XCTAssertEqual(RefinementModelRetirement.of(entry.kind, model: model), entry)
            }
            XCTAssertTrue(titles.insert(entry.title).inserted, "Two days for \(entry.title)")
        }
        // Google answers for exactly the models the request rules already treat that way.
        let answered = RefinementModelRetirement.all.filter { $0.replacement != nil }
        XCTAssertTrue(answered.allSatisfy { $0.kind == .gemini })
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: answered.map { ($0.models[0], $0.replacement) }), GeminiModelID.routed)
    }

    func testTheModelThatIsReallySentIsMatched() throws {
        let days: [(LLMProviderKind, String, String, String)] = [
            (.openAI, "gpt-4o", "GPT-4o", "2027-01-14"),
            (.openAI, "gpt-4o-2024-08-06", "GPT-4o", "2027-01-14"),
            // Not the day of the alias, and not its name either.
            (.openAI, "gpt-4o-2024-05-13", "gpt-4o-2024-05-13", "2026-10-23"),
            (.openAI, "gpt-4.1-mini-2025-04-14", "GPT-4.1 Mini", "2027-01-14"),
            (.openAI, "ft:gpt-4.1-mini-2025-04-14:fixture::abc123", "GPT-4.1 Mini", "2027-01-14"),
            (.openAI, "ft:gpt-4o-2024-08-06:fixture:notes:abc123:ckpt-step-88", "GPT-4o", "2027-01-14"),
            (.openAI, "gpt-5.1", "GPT-5.1", "2027-04-01"),
            (.anthropic, "claude-opus-4-5", "Claude Opus 4.5", "2027-01-22"),
            (.anthropic, "claude-opus-4-5-20251101", "Claude Opus 4.5", "2027-01-22"),
            (.gemini, "gemini-2.5-pro", "Gemini 2.5 Pro", "2026-12-01"),
            (.gemini, "models/gemini-2.5-pro", "Gemini 2.5 Pro", "2026-12-01"),
        ]
        for (kind, model, title, day) in days {
            let entry = try retirement(kind, model)
            XCTAssertEqual(entry.title, title, model)
            XCTAssertEqual(entry.date, try date(day + "T00:00:00Z"), model)
        }
        let unknown: [(LLMProviderKind, String)] = [
            (.openAI, ""), (.openAI, "gpt-4o-2025-01-01"), (.openAI, "gpt-4o-audio"), (.openAI, "gpt-5.4-mini"),
            (.openAI, "ft:gpt-6-luna:fixture::abc123"), (.openAI, "ft:"), (.openAI, "gpt-4o:fixture"),
            (.anthropic, "claude-haiku-4-5-20251001"), (.gemini, "gemini-2.5-flash-lite"), (.gemini, "gemini-3.1-flash-lite"),
            // Another host may keep a model, and the tools manage their own.
            (.openRouter, "openai/gpt-4o"), (.openRouter, "gpt-4o"), (.openAICompatible, "gpt-4o"), (.groq, "gpt-4o"),
            (.codex, "gpt-5.1"), (.claudeCode, "claude-opus-4-5"), (.none, "gpt-4o"),
        ]
        for (kind, model) in unknown { XCTAssertNil(RefinementModelRetirement.of(kind, model: model), "\(kind) \(model)") }
    }

    /// Off, a profile that keeps exact words and practice send nothing to the model.
    func testOnlyAModelDictationRefinesWithIsInUse() throws {
        let suite = "glyvox.refinement-retirement.\(UUID().uuidString)"
        let folder = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            TestScratch.removeDefaults(suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let settings = AppSettings(defaults: TestScratch.defaults(suite)), profiles = ProfileStore(directory: folder)
        func inUse() -> String? { RefinementModelRetirement.inUse(profiles: profiles, settings: settings)?.models[0] }
        settings.llm.select(.openAI)
        XCTAssertNil(inUse(), "No model is chosen")
        settings.llm.model = "gpt-4.1-mini"
        XCTAssertEqual(inUse(), "gpt-4.1-mini")
        settings.beginOnboardingPractice()
        XCTAssertNil(inUse(), "Practice never refines")
        settings.endOnboardingPractice()
        settings.llm.select(.openAI)

        profiles.setActive(RefinementProfile.verbatimID)
        XCTAssertNil(inUse(), "Verbatim never refines")
        profiles.addAppRule(.family(.email), profileID: RefinementProfile.cleanID)
        XCTAssertNil(inUse(), "The rules are off")
        profiles.setChoosesProfileByApp(true)
        XCTAssertEqual(inUse(), "gpt-4.1-mini", "Email is refined")
        profiles.setChoosesProfileByApp(false)

        profiles.setActive(RefinementProfile.cleanID)
        settings.llm.select(.none)
        XCTAssertNil(inUse(), "Refinement is off")
        settings.llm.select(.openAI)
        XCTAssertEqual(inUse(), "gpt-4.1-mini", "The choice is kept")
        settings.llm.model = "gpt-6-luna"
        XCTAssertNil(inUse())
    }

    /// The request always goes out. Only a reply that says the model is gone, on or
    /// after the day, is explained as a retirement.
    func testOnlyAMissingModelOnOrAfterTheDayIsExplainedAsRetired() throws {
        let entry = try retirement(.openAI, "gpt-4o"), before = entry.date.addingTimeInterval(-1), after = entry.date.addingTimeInterval(90 * 86_400)
        let missing = #"{"error":{"message":"The model `gpt-4o` does not exist","code":"model_not_found"}}"#
        let option = #"{"error":{"message":"Unsupported parameter: 'temperature' is not supported with gpt-4o.","code":"unsupported_parameter"}}"#
        for (status, body) in [(404, missing), (400, missing), (403, missing)] {
            guard case .modelUnavailable("gpt-4o") = RefinerError.refused(status: status, body: body, model: "gpt-4o", kind: .openAI, now: before) else {
                XCTFail("\(status) before the day")
                continue
            }
            for now in [entry.date, after] {
                guard case .modelRetired("GPT-4o") = RefinerError.refused(status: status, body: body, model: "gpt-4o", kind: .openAI, now: now) else {
                    XCTFail("\(status) on \(now)")
                    continue
                }
            }
        }
        // Gone without saying so.
        for status in [404, 410] {
            guard case .modelRetired = RefinerError.refused(status: status, body: "", model: "gpt-4o", kind: .openAI, now: after) else {
                XCTFail("\(status)")
                continue
            }
        }
        // Anything else keeps the provider's own message, and so does a model without a day.
        for (status, body) in [(400, option), (401, missing), (429, missing), (500, missing)] {
            guard case .http(status, body) = RefinerError.refused(status: status, body: body, model: "gpt-4o", kind: .openAI, now: after) else {
                XCTFail("\(status) is not a retirement")
                continue
            }
        }
        for kind in [LLMProviderKind.openRouter, .openAICompatible] {
            guard case .modelUnavailable = RefinerError.refused(status: 404, body: missing, model: "gpt-4o", kind: kind, now: after) else {
                XCTFail("\(kind) has announced nothing")
                continue
            }
        }
        XCTAssertEqual(RefinerError.modelRetired("GPT-4o").errorDescription,
                       "GPT-4o may have been retired. Choose another refinement model in Models.")
        XCTAssertEqual(RefinementFailure(RefinerError.modelRetired("GPT-4o")), .retired)
    }

    func testEveryWireComparesItsReplyWithTheDay() async throws {
        let cases: [(wire: String, kind: LLMProviderKind, model: String)] = [
            ("chat", .openAI, "gpt-4.1"), ("anthropic", .anthropic, "claude-opus-4-5-20251101"), ("gemini", .gemini, "gemini-2.5-pro"),
        ]
        for (wire, kind, model) in cases {
            let entry = try retirement(kind, model)
            for (now, retired) in [(entry.date.addingTimeInterval(-1), false), (entry.date, true)] {
                let fixture = RefinerCompatibilityFixture(mode: .modelMissing, wire: wire)
                defer { fixture.close() }
                do {
                    switch wire {
                    case "anthropic":
                        var refiner = AnthropicRefiner(baseURL: fixture.url, model: model, apiKey: "k", session: fixture.session)
                        refiner.now = { now }
                        _ = try await refiner.refine(fixture.request())
                    case "gemini":
                        var refiner = GeminiRefiner(baseURL: fixture.url, model: model, apiKey: "k", session: fixture.session)
                        refiner.now = { now }
                        _ = try await refiner.refine(fixture.request())
                    default:
                        var refiner = OpenAICompatibleRefiner(baseURL: fixture.url, model: model, apiKey: "k", provider: kind, session: fixture.session)
                        refiner.now = { now }
                        _ = try await refiner.refine(fixture.request())
                    }
                    XCTFail("\(wire): a missing model is an error")
                } catch RefinerError.modelRetired(let title) {
                    XCTAssertTrue(retired, "\(wire) before the day")
                    XCTAssertEqual(title, entry.title)
                } catch {
                    XCTAssertFalse(retired, "\(wire): \(error)")
                }
                XCTAssertFalse(fixture.bodies.isEmpty, "\(wire): the request goes out")
            }
        }
    }
}
