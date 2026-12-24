@testable import GlyvoxCore
import XCTest

/// What the interface review of 2026-12-25 found (AD-345): advice that loses dictations, and
/// controls that said something other than what they do.
@MainActor
final class InterfaceReviewTests: XCTestCase {
    /// A folder where the database file belongs, so History cannot be opened until it is moved.
    private func blockedHistory() -> IsolatedContainer {
        IsolatedContainer(seed: { data in
            try FileManager.default.createDirectory(at: data.appendingPathComponent("history.sqlite"), withIntermediateDirectories: true)
        })
    }

    private func unblock(_ fixture: IsolatedContainer) throws {
        try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("data/history.sqlite"))
    }

    private func problems(_ container: AppContainer, readError: String? = nil) -> [HistoryProblem] {
        HistoryProblem.shown(isOpen: container.history != nil, storageError: container.pipeline.historyStorageError, readError: readError)
    }

    private func asksToRestart(_ text: String) -> Bool {
        ["restart", "reopen", "relaunch"].contains { text.localizedCaseInsensitiveContains($0) }
    }

    // MARK: - History that is not open

    func testAClosedHistoryHasOneNoticeAndItsButtonOpensIt() async throws {
        let fixture = blockedHistory()
        defer { fixture.tearDown() }
        let container = fixture.container
        XCTAssertNil(container.history)

        // A read error is never beside it: Reload History cannot work while nothing is open.
        let shown = problems(container, readError: "Reading failed.")
        XCTAssertEqual(shown.count, 1)
        guard case .storage(let message)? = shown.first else { return XCTFail("\(shown)") }
        XCTAssertFalse(asksToRestart(message), message)
        XCTAssertEqual(GeneralHandlers.unsaved(container), ["history"], "glyvox doctor must know about it")

        // Still blocked: the notice stays, and its button can be pressed again.
        await container.pipeline.retryHistorySave()
        XCTAssertNil(container.history)
        guard case .storage(let again)? = problems(container).first else { return XCTFail("The notice left while History is closed") }
        XCTAssertFalse(asksToRestart(again), again)
        XCTAssertFalse(container.pipeline.isSavingHistory)

        try unblock(fixture)
        await container.pipeline.retryHistorySave()
        XCTAssertNotNil(container.history)
        XCTAssertEqual(problems(container), [])
        XCTAssertEqual(problems(container, readError: "Reading failed."), [.read("Reading failed.")])
        XCTAssertEqual(GeneralHandlers.unsaved(container), [])
    }

    /// A stopped cleanup left History closed without a word, and no button to open it.
    func testAStoppedCleanupKeepsTheNoticeOfAClosedHistory() async throws {
        for scope in [DataCleanupScope.history, .historyAndAudio, .reset] {
            let fixture = blockedHistory()
            defer { fixture.tearDown() }
            let pipeline = fixture.container.pipeline
            try pipeline.beginDataMaintenance()
            try await pipeline.prepareDataRemoval(scope)
            pipeline.endDataMaintenance()
            XCTAssertEqual(problems(fixture.container).count, 1, "\(scope)")

            try unblock(fixture)
            await pipeline.retryHistorySave()
            XCTAssertNotNil(fixture.container.history, "\(scope)")
            XCTAssertEqual(problems(fixture.container), [], "\(scope)")
        }
    }

    func testACleanupOpensHistoryInsteadOfAskingToReopenGlyvox() async throws {
        let fixture = blockedHistory()
        defer { fixture.tearDown() }
        let container = fixture.container
        do {
            _ = try await container.cleanupPreview()
            XCTFail("Nothing can be counted yet")
        } catch { XCTAssertFalse(asksToRestart(error.localizedDescription), error.localizedDescription) }
        let unavailable = try await container.cleanupPreview(allowUnavailable: true)
        XCTAssertFalse(unavailable.countsAvailable, "Reset still works without History")

        try unblock(fixture)
        let preview = try await container.cleanupPreview()
        XCTAssertTrue(preview.countsAvailable)
        XCTAssertNotNil(container.history)
    }

    /// Recording needs a new launch then, but only once nothing would be lost by it.
    func testReopeningIsSuggestedOnlyOnceNothingWaitsInMemory() async throws {
        let fixture = blockedHistory()
        defer { fixture.tearDown() }
        let container = fixture.container
        XCTAssertFalse(container.needsReopeningToRecord, "Dictations would be lost")
        try unblock(fixture)
        await container.pipeline.retryHistorySave()
        XCTAssertNil(container.meeting)
        XCTAssertTrue(container.needsReopeningToRecord)
        container.pipeline.historyStorageError = "History could not be saved."
        XCTAssertFalse(container.needsReopeningToRecord)

        let usual = IsolatedContainer()
        defer { usual.tearDown() }
        XCTAssertFalse(usual.container.needsReopeningToRecord)
    }

    func testAModelThatIsStillStoppingAsksForNoRestart() throws {
        let message = try XCTUnwrap(TranscriberError.modelLoadStillStopping.errorDescription)
        XCTAssertFalse(asksToRestart(message), message)
    }

    // MARK: - Refinement timeout

    func testTheTimeoutShowsTheSecondsInUse() {
        var llm = LLMConfig(kind: .openAI)
        llm.timeoutSeconds = 20
        XCTAssertEqual(llm.shownTimeout, 20)
        XCTAssertEqual(llm.timeoutRange, 3...120)
        for kind in LLMProviderKind.allCases where kind.isCLI {
            var tool = llm
            tool.kind = kind
            XCTAssertEqual(tool.shownTimeout, 60, "\(kind)")
            XCTAssertEqual(tool.timeoutRange, 60...120, "\(kind)")
            // Looking at the field, or leaving it as it is, saves nothing.
            var draft = NumberDraft(tool.shownTimeout)
            XCTAssertNil(draft.commit(over: tool.shownTimeout, in: tool.timeoutRange), "\(kind)")
            draft.type("30")
            XCTAssertNil(draft.commit(over: tool.shownTimeout, in: tool.timeoutRange), "\(kind) ignores less than a minute")
            draft.type("90")
            XCTAssertEqual(draft.commit(over: tool.shownTimeout, in: tool.timeoutRange), 90, "\(kind)")
            XCTAssertEqual(tool.timeoutSeconds, 20, "The saved number is another provider's too")
            tool.timeoutSeconds = 100
            XCTAssertEqual(tool.shownTimeout, 100, "\(kind)")
        }
    }

    // MARK: - Smaller ones

    func testHomeInvitesADictationOnlyWhenOneWouldWork() {
        XCTAssertTrue(HomePage.invitesFirstDictation(isFirstRun: true, issues: 0))
        XCTAssertFalse(HomePage.invitesFirstDictation(isFirstRun: true, issues: 1))
        XCTAssertFalse(HomePage.invitesFirstDictation(isFirstRun: false, issues: 0))
    }

    func testAnUntouchedPromptHasNothingToSave() {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        let store = fixture.container.profiles, drafts = EditingDrafts()
        XCTAssertFalse(drafts.canSaveBase(to: store))
        drafts.type("Keep it short.", for: .base, in: store)
        XCTAssertTrue(drafts.canSaveBase(to: store))
        drafts.type(" \n", for: .base, in: store)
        XCTAssertFalse(drafts.canSaveBase(to: store), "Never empty")
        drafts.type(store.baseRules, for: .base, in: store)
        XCTAssertFalse(drafts.canSaveBase(to: store))

        // Changed by the command meanwhile: the open editor still has nothing of its own.
        store.setBaseRules("From the command.")
        XCTAssertFalse(drafts.canSaveBase(to: store))
        drafts.saveBase(to: store)
        XCTAssertEqual(store.baseRules, "From the command.")
    }

    func testALongReviewCountsItsRows() {
        let short = ReviewSession(review: ReviewSamples.review(.three, language: "en"))
        XCTAssertFalse(short.scrolls)
        let long = ReviewSession(review: ReviewSamples.review(.overflow, language: "en"))
        XCTAssertTrue(long.scrolls)
        XCTAssertEqual(long.position, 1)
        long.focus(3, announce: false)
        XCTAssertEqual(long.position, 4)
        // Past the last row, Paste is next.
        long.focus(nil, announce: false)
        XCTAssertEqual(long.position, long.rows.count)
    }

    func testScriptConversionIsMentionedOnlyWhereChineseIsPossible() {
        var asr = ASRConfig(kind: .parakeet)
        asr.language = "es"
        XCTAssertFalse(asr.canWriteChinese)
        XCTAssertEqual(String(localized: asr.withoutRefinementNote), "Vocabulary still applies")
        asr.language = "zh"
        XCTAssertTrue(asr.canWriteChinese)
        XCTAssertEqual(String(localized: asr.withoutRefinementNote), "Vocabulary and script conversion still apply")
        // Under Auto a saved script counts, whatever languages this Mac lists.
        asr.language = ""
        asr.chineseScript = .traditional
        XCTAssertTrue(asr.canWriteChinese)
    }
}
