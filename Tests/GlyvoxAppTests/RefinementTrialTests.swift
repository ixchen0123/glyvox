import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import Synchronization
import XCTest

/// AD-244: setup saves a subscription only after a good answer. Stand-in refiners only;
/// nothing starts Claude Code or Codex.
@MainActor
final class OnboardingRefinementTrialTests: XCTestCase {
    private struct StubRefiner: Refiner {
        let id = "stub"
        let answer: @Sendable (RefineRequest) async throws -> String
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            RefineResult(text: try await answer(request), engine: id, latencyMs: 1, promptVersion: "test")
        }
    }

    private func trial(_ answer: @escaping @Sendable (RefineRequest) async throws -> String) -> RefinementTrial {
        RefinementTrial(makeRefiner: { _ in StubRefiner(answer: answer) }, isOffline: { false }, isSignedOut: { _ in false })
    }

    func testOnlyAGoodAnswerIsSavedAndEverythingElseLeavesRefinementAlone() async {
        let isolated = IsolatedContainer()
        defer { isolated.tearDown() }
        let container = isolated.container
        container.settings.llm.select(.none)
        let off = container.settings.llm
        let choice = OnboardingRefinementTrial()

        // Failed: nothing saved, and the press is not repeated.
        choice.start(.codex, in: container, using: trial { _ in throw RefinerError.http(status: 429, body: "") })
        XCTAssertEqual(choice.phase, .checking(.codex))
        XCTAssertEqual(container.settings.llm, off, "Nothing is saved while checking")
        await choice.finished()
        XCTAssertEqual(choice.phase, .failed(.codex, .limitReached))
        XCTAssertEqual(container.settings.llm, off)

        // Cancelled: back to the choice.
        let (running, signal) = AsyncStream.makeStream(of: Void.self)
        choice.start(.claudeCode, in: container, using: trial { request in
            signal.yield()
            try? await Task.sleep(for: .seconds(30))
            return request.transcript
        })
        for await _ in running { break }
        choice.cancel()
        XCTAssertEqual(choice.phase, .idle)
        XCTAssertEqual(container.settings.llm, off)

        // Quitting cancels it as well (AD-279), before anything asks the tool about its login.
        let (asking, asked) = AsyncStream.makeStream(of: Void.self)
        choice.start(.claudeCode, in: container, using: RefinementTrial(makeRefiner: { _ in
            StubRefiner { _ in asked.yield(); try await Task.sleep(for: .seconds(30)); throw RefinerError.timeout }
        }, isOffline: { false }, isSignedOut: { _ in XCTFail("The tool would start again"); return false }))
        for await _ in asking { break }
        container.beginShutdown()
        XCTAssertEqual(choice.phase, .idle)
        XCTAssertEqual(container.settings.llm, off)

        // Another choice made during the check stays.
        choice.start(.claudeCode, in: container, using: trial { $0.transcript })
        container.settings.llm.select(.appleIntelligence)
        await choice.finished()
        XCTAssertEqual(choice.phase, .idle)
        XCTAssertEqual(container.settings.llm.kind, .appleIntelligence)
        container.settings.llm.select(.none)

        // Answered: saved.
        choice.start(.claudeCode, in: container, using: trial { $0.transcript })
        await choice.finished()
        XCTAssertEqual(choice.phase, .confirmed(.claudeCode))
        XCTAssertEqual(container.settings.llm.kind, .claudeCode)
    }

    /// Home names a found tool only once it was measured, only while refinement is off and
    /// only for a profile that refines.
    func testHomeNamesAFoundToolOnlyWhileRefinementIsOff() async {
        let facts = SetupFacts(measurer: { inputs in
            var values = SetupFacts.Values()
            if inputs.llm.kind == .none { values.subscriptionTools = [.claudeCode] }
            return values
        }, measuresDuringRenders: false)
        let off = SetupFacts.Inputs(speech: ASRConfig(kind: .openAI, language: "en"), llm: LLMConfig(kind: .none))
        XCTAssertEqual(facts.values(for: off).subscriptionTools, [])
        XCTAssertTrue(facts.values(for: off).pending.isEmpty, "Looking for tools is never a setup step")
        await facts.refresh(off)
        XCTAssertEqual(facts.values(for: off).subscriptionTools, [.claudeCode])
        // Another speech model keeps the answer until its own refresh lands.
        var other = off
        other.speech = ASRConfig(kind: .groq, language: "en")
        XCTAssertEqual(facts.values(for: other).subscriptionTools, [.claudeCode])
        other.llm.select(.claudeCode)
        XCTAssertEqual(facts.values(for: other).subscriptionTools, [])
    }

    func testOpeningRefinementIsForgottenWhenAnotherPageOpens() {
        let navigation = Navigation()
        navigation.openRefinement()
        XCTAssertEqual(navigation.page, .models)
        XCTAssertTrue(navigation.scrollsToRefinement)
        navigation.page = .history
        XCTAssertFalse(navigation.scrollsToRefinement)
    }

    /// `glyvox` never sends subscription users to an API key, and never repeats a tool's
    /// own message, which can hold the text that was sent.
    func testCommandFailuresMatchHowTheProviderSignsIn() throws {
        let tool = LLMConfig(kind: .claudeCode), cloud = LLMConfig(kind: .openAI)
        let refused = try XCTUnwrap(RefinementRun.failure(RefinerError.http(status: 401, body: ""), tool) as? ControlError)
        XCTAssertEqual(refused.code, .setupRequired)
        XCTAssertFalse("\(refused.message) \(refused.next ?? "")".lowercased().contains("key"))
        let ended = try XCTUnwrap(RefinementRun.failure(RefinerError.toolFailed(name: "Codex", message: "secret words"), tool) as? ControlError)
        XCTAssertEqual(ended.code, .internal)
        XCTAssertFalse(ended.message.contains("secret words"))
        XCTAssertFalse(ended.message.contains("HTTP"))
        let key = try XCTUnwrap(RefinementRun.failure(RefinerError.http(status: 401, body: ""), cloud) as? ControlError)
        XCTAssertEqual(key.code, .setupRequired)
        XCTAssertTrue(key.message.contains("API key"))
    }

    /// AD-440: `glyvox refine` sent a long text at once with the time limit of a dictation.
    func testACommandRefinesALongTextInPartsWithTimeForEach() async throws {
        let clean = try XCTUnwrap(RefinementProfile.defaults.first { $0.id == RefinementProfile.cleanID })
        let text = Array(repeating: "We all met on Monday morning and looked at the whole plan again.", count: 60).joined(separator: " ")
        let request = RefineRequest(transcript: text, profile: clean, context: .empty, family: .general, dictionary: [])
        let asked = Mutex<[(text: String, seconds: TimeInterval)]>([])
        func run(_ kind: LLMProviderKind, failing: Int? = nil) async throws -> String {
            asked.withLock { $0 = [] }
            var config = LLMConfig(kind: kind)
            config.timeoutSeconds = 20
            return try await RefinementRun.refined(request, by: config) { part, config in
                let index = asked.withLock { $0.append((part.transcript, config.timeoutSeconds)); return $0.count - 1 }
                if index == failing { throw RefinerError.incompleteOutput }
                return RefineResult(text: part.transcript + " Done.", engine: "test", latencyMs: 1, promptVersion: "test")
            }
        }
        let refined = try await run(.appleIntelligence), parts = asked.withLock { $0 }
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertEqual(parts.map(\.text).joined(separator: " "), text, "Nothing is left out or sent twice")
        XCTAssertEqual(refined, parts.map { $0.text + " Done." }.joined(separator: " "))
        XCTAssertTrue(parts.allSatisfy { $0.seconds > 60 }, "\(parts.map(\.seconds))")

        let whole = try await run(.openAICompatible)
        XCTAssertEqual(whole, text + " Done.")
        XCTAssertEqual(asked.withLock { $0.count }, 1)
        XCTAssertGreaterThan(asked.withLock { $0[0].seconds }, 60)

        // A command returns refined text or an error, never a mix it does not mention.
        do {
            _ = try await run(.appleIntelligence, failing: 1)
            XCTFail("A part that failed must be reported")
        } catch { XCTAssertTrue(error is ControlError, "\(error)") }
    }

    /// AD-473: `glyvox refine` and Settings' Test give the number that was said, like a dictation.
    func testCommandsAndTheTestPutAChangedNumberBack() async throws {
        let clean = try XCTUnwrap(RefinementProfile.defaults.first { $0.id == RefinementProfile.cleanID })
        func request(_ text: String) -> RefineRequest {
            RefineRequest(transcript: text, profile: clean, context: .empty, family: .general, dictionary: [], speechLanguages: ["zh", "en"])
        }
        struct Fixed: Refiner {
            let id = "fixed", answer: String
            func refine(_ request: RefineRequest) async throws -> RefineResult { RefineResult(text: answer, engine: id, latencyMs: 1, promptVersion: "test") }
        }
        for (spoken, answer, expected) in [
            ("meet at six with the whole team", "Meet at seven with the whole team.", "Meet at six with the whole team."),
            ("meet at six with the whole team", "Meet at 6 with the whole team.", "Meet at 6 with the whole team."),
            ("會議改到下午三點半", "會議改到下午四點半。", "會議改到下午三點半。"),
        ] {
            let refiner = Fixed(answer: answer)
            let command = try await RefinementRun.refined(request(spoken), by: LLMConfig(kind: .openAICompatible)) { part, _ in try await refiner.refine(part) }
            XCTAssertEqual(command, expected)
            let trial = try await RefinementTrial.answer(from: refiner, to: request(spoken))
            XCTAssertEqual(trial.text, expected)
        }
    }

    /// A discarded answer names its own reason (AD-385), never another one's.
    func testCommandsSayWhyAnAnswerWasDiscarded() {
        let reasons: [(RefinementFidelity.Violation, String)] = [
            (.omitsMost, "left out most of the text"), (.includesReasoning, "wrote its reasoning into the text"),
            (.changesLanguage, "changed the language of the text"), (.repeatsEarlierDictation, "repeated an earlier dictation"),
            (.actsOnSpeech, "acted on the text instead of rewriting it"), (.addsUnspoken, "added something the text does not say"),
            (.undoesCorrection, "did not follow a correction in the text"),
        ]
        for (violation, did) in reasons {
            let error = RefinementRun.rejection(violation, LLMConfig(kind: .claudeCode))
            XCTAssertEqual(error.code, .internal)
            XCTAssertEqual(error.message, "\(RefinementNames.name(.claudeCode)) \(did), so the result was discarded.")
        }
    }
}
