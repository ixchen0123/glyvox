import AppKit
import Foundation
import XCTest
@testable import GlyvoxCore

/// AD-104: flags, send decisions, profile destinations, the Edit shortcut and
/// local measurements. Every OS boundary is injected; nothing is pasted, no key
/// is posted and no real History or preferences are read.
final class HighRiskFlagsTests: XCTestCase {
    func testReviewMapsAmountsToOriginalAudioAndExactRepeatedOccurrence() throws {
        var speech = Transcript(text: "🎙 原本 3 後來 3", engine: "test", latencyMs: 0)
        speech.cues = [.init(text: "3", start: 1, end: 1.3), .init(text: "3", start: 11, end: 11.4)]
        let final = "🎙 原本 3 後來 5"
        let review = DictationReview(transcript: speech, final: final,
            flags: HighRiskFlags.flags(raw: speech.text, final: final), sampleCount: 240_000)
        XCTAssertEqual(review.items.count, 1)
        let item = try XCTUnwrap(review.items.first)
        XCTAssertEqual(item.answer, .choose)
        XCTAssertTrue(item.reasons.contains(.number))
        XCTAssertFalse(item.isApproximate)
        XCTAssertTrue(item.samples.contains(11 * 16_000))
        XCTAssertFalse(item.samples.contains(16_000))
        XCTAssertEqual((final as NSString).replacingCharacters(in: item.range, with: item.original), speech.text)
        for (a, b) in [("-5", "5"), ("20%", "20"), ("5", "+5")] {
            XCTAssertFalse(HighRiskFlags.flags(raw: a, final: b).isEmpty)
        }
    }

    func testReorderedAndSwappedAmountsAreMarkedToCheck() throws {
        for (raw, final) in [("林小姐 300 元，陳先生 500 元", "陳先生 500 元，林小姐 300 元"),
                             ("訂金 3,000，尾款 7,000", "訂金 7,000，尾款 3,000")] {
            let review = DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0), final: final,
                flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 16_000)
            XCTAssertTrue(review.items.contains { $0.reasons.contains(.number) }, raw)
            XCTAssertEqual(review.proposed, final)
        }
        let speech = Transcript(text: "訂金 3,000，尾款 7,000", engine: "test", latencyMs: 1)
        let omitted = DictationReview(transcript: speech, final: "訂金 3,000",
            flags: HighRiskFlags.flags(raw: speech.text, final: "訂金 3,000"), sampleCount: 16_000)
        let removal = try XCTUnwrap(omitted.items.first)
        XCTAssertEqual(removal.proposed, "")
        XCTAssertEqual(removal.range.length, 0)
        XCTAssertTrue(removal.original.contains("7,000"))
    }


    /// Ordinary cleanup stays unflagged; changed numbers, flipped negations, introduced
    /// names and speech-guard corrections are flagged by kind.
    func testOrdinaryCleanupIsQuietAndRiskyChangesAreFlaggedByKind() {
        let flags = HighRiskFlags.flags(raw: "um so i think we should ship it tomorrow you know",
                                        final: "So I think we should ship it tomorrow.")
        XCTAssertEqual(flags, [])

        // Numbers, both ways.
        let added = HighRiskFlags.flags(raw: "set the timeout to fifteen seconds", final: "Set the timeout to 50 seconds.")
        XCTAssertEqual(added.map(\.kind), [.number])
        XCTAssertEqual(added.first?.text, "50")
        let removed = HighRiskFlags.flags(raw: "use port 8080 please", final: "Use the default port, please.")
        XCTAssertEqual(removed.map(\.text), ["8080"])
        XCTAssertEqual(HighRiskFlags.flags(raw: "port ８０８０", final: "Port 8080."), [], "Full-width digits read as ASCII")

        // Negation in English and Chinese.
        let english = HighRiskFlags.flags(raw: "do not restart the server", final: "Restart the server.")
        XCTAssertEqual(english.map(\.kind), [.negation])
        XCTAssertEqual(english.first?.text, "not")
        let chinese = HighRiskFlags.flags(raw: "今天先不要部署", final: "今天先部署。")
        XCTAssertEqual(chinese.map(\.kind), [.negation])
        XCTAssertEqual(HighRiskFlags.flags(raw: "我沒有空", final: "我没有空。"), [],
                       "Script conversion keeps the same count of negations")

        // Names refinement introduced, unless Vocabulary trusts them.
        let names = HighRiskFlags.flags(raw: "deploy it with kuber netes", final: "Deploy it with Kubernetes.")
        XCTAssertEqual(names.map(\.kind), [.newTerm])
        XCTAssertEqual(names.first?.text, "Kubernetes")
        XCTAssertEqual(HighRiskFlags.flags(raw: "deploy it with kuber netes", final: "Deploy it with Kubernetes.",
                                           vocabulary: ["Kubernetes"]), [])
        XCTAssertEqual(HighRiskFlags.flags(raw: "ask claude to review", final: "Ask Claude to review."), [],
                       "A name the speech already contained only changed case")

        // Speech-guard corrections.
        let recognition = HighRiskFlags.flags(raw: "hello there", final: "Hello there.", adjustments: [.repetitionTrimmed])
        XCTAssertEqual(recognition.map(\.kind), [.recognition])
        XCTAssertEqual(HighRiskFlags.flags(raw: "hello there", final: "Hello there.", adjustments: [.punctuationAdded]), [])
    }

    func testSwappedNumbersDroppedRepeatsAndMovedNegationHoldSend() {
        for (raw, final, expected) in [
            ("從 15 秒改成 50 秒", "從 50 秒改成 15 秒。", ["50", "15"]),
            ("A 3 B 3", "A 3 B", ["3"]),
            ("A 3 B", "A 3 B 3", ["3"]),
            ("A 3 B 4", "A 3 B 4.", [])
        ] {
            let flags = HighRiskFlags.flags(raw: raw, final: final)
            XCTAssertEqual(HighRiskFlags.holdingSend(flags).filter { $0.kind == .number }.map(\.text), expected)
        }
        for (raw, final) in [("只合併，不發布", "不合併，只發布。"),
                             ("不要取消訂單，取消退款", "取消訂單，不要取消退款"),
                             ("do not merge, publish", "Merge, do not publish.")] {
            let flags = HighRiskFlags.flags(raw: raw, final: final)
            XCTAssertEqual(HighRiskFlags.holdingSend(flags).map(\.kind), [.negation])
            let review = DictationReview(transcript: Transcript(text: raw, engine: "test", latencyMs: 1),
                                         final: final, flags: flags, sampleCount: 80_000)
            XCTAssertTrue(review.items.contains { $0.reasons.contains(.negation) }, raw)
        }
        XCTAssertEqual(HighRiskFlags.flags(raw: "只合併不要發布", final: "只合併，不要發布。"), [])
        XCTAssertEqual(HighRiskFlags.flags(raw: "do not merge", final: "Do not merge."), [])
    }

    func testSpokenChineseNumbersCompareByValue() {
        // Refinement writing a spoken amount in digits keeps its value: never flagged.
        for (raw, final) in [("改成三百份", "改成 300 份。"), ("二〇二六年", "2026 年"), ("三點五公斤", "3.5 公斤"),
                             ("兩千五百元", "2,500 元"), ("十二點", "12 點"), ("三百", "三百。")] {
            XCTAssertEqual(HighRiskFlags.flags(raw: raw, final: final).filter { $0.kind == .number }, [], raw)
        }
        // A different value is flagged whichever way it is written.
        for (raw, final) in [("改成三百份", "改成三千份。"), ("改成三百份", "改成 3,000 份。"),
                             ("十點開會", "11 點開會。"), ("三點五公斤", "3.6 公斤")] {
            XCTAssertFalse(HighRiskFlags.flags(raw: raw, final: final).filter { $0.kind == .number }.isEmpty, raw)
        }
    }

    func testReviewUsesApproximateChunkTimeEvenWhenTheFinalChunkIsShort() throws {
        var speech = Transcript(text: "週三 15 場，週五 15 場", engine: "test", latencyMs: 0)
        speech.cues = [.init(text: "週三 15 場，", start: 0, end: 24, isApproximate: true),
                       .init(text: "週五 15 場", start: 48, end: 50, isApproximate: true)]
        let final = "週三 15 場，週五 50 場"
        let review = DictationReview(transcript: speech, final: final,
            flags: HighRiskFlags.flags(raw: speech.text, final: final), sampleCount: 50 * 16_000)
        let change = try XCTUnwrap(review.items.first)
        XCTAssertTrue(change.isApproximate)
        XCTAssertTrue(change.samples.contains(49 * 16_000))
        XCTAssertEqual(change.samples.count, 6 * 16_000)
        XCTAssertEqual(change.samples.upperBound, 50 * 16_000)
        XCTAssertEqual(change.original, "15")
        XCTAssertEqual(change.proposed, "50")
    }

    func testNewAmountNearEndNeverPresentsAnExactMatchOrDefaultsToStart() throws {
        let raw = "Please make these changes before Friday and remember the deadline."
        let final = "Please make these changes before Friday and remember the deadline at 5."
        let review = DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0), final: final,
            flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 60 * 16_000)
        let added = try XCTUnwrap(review.items.first { $0.reasons.contains(.number) })
        XCTAssertEqual(added.answer, .choose)
        XCTAssertEqual(added.original, "")
        XCTAssertEqual(added.proposed, "at 5")
        XCTAssertTrue(added.isApproximate)
        XCTAssertGreaterThan(added.samples.lowerBound, 45 * 16_000)
    }

    func testReviewMarksChangedAmountsAndDroppedNegationsSeparately() throws {
        for (raw, final, from, to) in [("不要付 15 元", "付 5 元", "15", "5"), ("from 15.5%", "now 5%", "15.5%", "5%"),
                                       ("有 ５００ 筆", "有 50 筆", "５００", "50")] {
            let review = DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0), final: final,
                flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 240_000)
            let amount = try XCTUnwrap(review.items.first { $0.reasons.contains(.number) }, raw)
            XCTAssertTrue(amount.original.contains(from), amount.original)
            XCTAssertTrue(amount.proposed.contains(to), amount.proposed)
        }
        let raw = "do not delete my notes", final = "Delete my notes."
        let review = DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0), final: final,
            flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 48_000)
        let negation = try XCTUnwrap(review.items.first)
        XCTAssertEqual(negation.reasons, [.negation])
        XCTAssertTrue(negation.original.contains("not"))
        XCTAssertEqual(negation.range.length, 0)
    }

    func testUncertainWordsAreMarkedWhetherOrNotRefinementChangedThem() throws {
        for (cue, final) in [("fri", "meet friday"), ("user", "meet user_service"), ("5", "meet 15")] {
            var speech = Transcript(text: "meet " + cue, engine: "test", latencyMs: 0)
            speech.cues = [.init(text: cue, start: 1, end: 1.5, uncertain: true)]
            let flags = [DictationFlag(kind: .recognition, text: cue, snippet: "meet " + cue)]
            let changed = DictationReview(transcript: speech, final: final, flags: flags,
                                           sampleCount: 48_000, cueIndices: [0: 0])
            let mark = try XCTUnwrap(changed.items.first, final)
            XCTAssertTrue(mark.mayBeMisheard)
            XCTAssertTrue(mark.reasons.contains(.uncertain), final)
            XCTAssertEqual(mark.original, cue)
            speech.text = final
            speech.cues = [.init(text: String(final.dropFirst(5)), start: 1, end: 1.5, uncertain: true)]
            let unchanged = DictationReview(transcript: speech, final: final, flags: flags,
                                             sampleCount: 48_000, cueIndices: [0: 0])
            XCTAssertEqual(unchanged.items.map(\.proposed), [String(final.dropFirst(5))], final)
            XCTAssertTrue(unchanged.items.allSatisfy { $0.reasons.contains(.uncertain) && $0.answer == .type })
        }
    }

    func testReviewComparesFullIdentifiersAndOnlyRestoresWithMatchingContext() throws {
        for (source, replacement) in [("user_service_prod", "user_service"), ("getUserName", "getUser"),
                                      ("--dry-run", "--dry"), ("prod/config.json", "config.json")] {
            let raw = "use " + source, final = "Use " + replacement + "."
            let review = DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0),
                final: final, flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 120_000)
            let found = try XCTUnwrap(review.items.first { $0.reasons.contains(.identifier) }, source)
            XCTAssertEqual(found.original, source)
            XCTAssertEqual(found.proposed, replacement)
            XCTAssertEqual((final as NSString).replacingCharacters(in: found.range, with: found.original), "Use " + source + ".")
        }
        let raw = "Use user_service_prod and user_service", final = "Use user_service."
        let review = DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0),
            final: final, flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 120_000)
        XCTAssertTrue(review.items.contains { $0.reasons.contains(.identifier) })
    }

    func testUnchangedNumbersWithReassignedLabelsRequireContextButNeverGuessAnEdit() {
        for (raw, final) in [
            ("甲 300 元，乙 500 元", "乙 300 元，甲 500 元"),
            ("tom 15, may 50", "May 15, Tom 50."),
            ("buy 20 apples and 30 pears", "buy 20 pears and 30 apples"),
            ("Ana 20, Luis 30", "Luis 20, Ana 30"),
            ("東京 １０、大阪 ２０", "大阪 10、東京 20")
        ] {
            let flags = HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final))
            XCTAssertEqual(flags.filter { $0.kind == .number }.count, 2, raw)
        }
        for (raw, final) in [
            ("tom 15 may 50", "Tom 15, May 50."),
            ("甲 300，乙 300", "乙 300，甲 300"),
            ("上午 10 下午 3", "上午 10、下午 3。"),
            ("15 minutes then 50 minutes", "15 minutes, then 50 minutes."),
            ("from 5 to 20", "From 5 up to 20.")
        ] {
            XCTAssertFalse(HighRiskFlags.flags(raw: raw, final: final).contains { $0.kind == .number }, raw)
        }
    }

    func testMultipleNegationsTrackTheChangedActionAndItsContext() throws {
        for (raw, final, affected) in [
            ("不要刪除，先儲存，不要發布", "不要刪除，不要儲存，先發布", "儲存"),
            ("不要删除，先保存，不要发布", "不要删除，不要保存，先发布", "保存"),
            ("do not open the file, do not merge, publish", "Do not open the file, merge, do not publish.", "publish"),
            ("no borrar el archivo, no copiar, publicar", "No borrar el archivo, copiar, no publicar.", "publicar"),
            ("don’t open, do not save, close", "Don't open, save, do not close.", "close")
        ] {
            let flags = HighRiskFlags.holdingSend(HighRiskFlags.flags(raw: raw, final: final))
            let first = try XCTUnwrap(flags.first { $0.kind == .negation }, raw)
            XCTAssertTrue(first.snippet.contains(affected), first.snippet)
        }
        for (raw, final) in [
            ("do not merge, do not publish", "Do not publish. Do not merge."),
            ("不要刪除，不要發布", "不要發布，不要刪除。"),
            ("不要删除，不要发布", "不要删除、不要发布。"),
            ("do not open now", "Don't open now."),
            ("no guardar, no abrir", "No abrir, no guardar."),
            ("今日は行かない", "今日は行かない。"),
            ("take notes without notifications", "Take notes without notifications.")
        ] {
            XCTAssertFalse(HighRiskFlags.flags(raw: raw, final: final).contains { $0.kind == .negation }, raw)
        }
    }

    func testReviewListsAtMostTwentyChecksAndCountsTheRest() {
        for count in [19, 20, 21, 25] {
            let speech = Transcript(text: Array(repeating: "1", count: count).joined(separator: " and "),
                                    engine: "test", latencyMs: 1)
            let final = Array(repeating: "2", count: count).joined(separator: " and ")
            let review = DictationReview(transcript: speech, final: final,
                flags: HighRiskFlags.flags(raw: speech.text, final: final), sampleCount: 16_000)
            XCTAssertEqual(review.items.count, min(count, ReviewMarks.maximumListed))
            XCTAssertEqual(review.unlisted, max(0, count - ReviewMarks.maximumListed))
            XCTAssertEqual(review.proposed, final)
        }
        // Rewording alone has nothing to check: the panel does not open.
        let raw = "so basically the meeting went really really well overall"
        let final = "The meeting went well."
        XCTAssertTrue(DictationReview(transcript: .init(text: raw, engine: "test", latencyMs: 0), final: final,
            flags: HighRiskFlags.flags(raw: raw, final: final), sampleCount: 16_000).items.isEmpty)
    }

    func testHoldingTermCanDisplaceAdvisoryIdentifiersButDuplicateIsNotOverflow() {
        let identifiers = (1...20).map { "file_\($0)" }.joined(separator: " ")
        let repeated = identifiers + " file_1"
        let duplicate = HighRiskFlags.assess(raw: repeated, final: repeated, identifiersHoldSend: false)
        XCTAssertEqual(duplicate.flags.count, 20)
        XCTAssertFalse(duplicate.overflow)
        let result = HighRiskFlags.assess(raw: identifiers, final: identifiers + " NASA", identifiersHoldSend: false)
        XCTAssertEqual(result.flags.count, 20)
        XCTAssertTrue(result.overflow)
        XCTAssertEqual(HighRiskFlags.holdingSend(result.flags).map(\.text), ["NASA"])
    }

    /// AD-403: the recording window shows the changed number itself, not the first one written alike, with its whole unit.
    func testSnippetsShowTheChangedAmountWithItsUnit() {
        for (raw, final, snippets) in [
            ("花五百元，買五百公克的麵粉", "花 500 元，買 500 公斤的麵粉", ["…500 元，買 500 公斤的麵粉"]),
            ("第十五號倉庫有五公克的米", "第 15 號倉庫有 5 公斤的米", ["…15 號倉庫有 5 公斤的米"]),
            ("it covers about fifty square meters in all", "It covers about 50 square feet in all.", ["…s about 50 square feet…"]),
            ("i paid six thousand yen", "I paid US$6,000.", ["…paid US$6,000."]),
        ] {
            let flags = HighRiskFlags.flags(raw: raw, final: final).filter { $0.kind == .number }
            XCTAssertEqual(flags.first.map { [$0.snippet] }, snippets, raw)
            XCTAssertTrue(flags.allSatisfy(\.holdsSend), raw)
        }
    }

    /// Identifiers flag and can stop holding the send; snippets carry context and are bounded.
    func testIdentifiersFlagAndCanStopHoldingTheSendWithBoundedSnippets() {
        let flags = HighRiskFlags.flags(raw: "open user_settings.json and fix fetchUser", final: "Open user_settings.json and fix fetchUser.")
        XCTAssertEqual(Set(flags.map(\.text)), ["user_settings.json", "fetchUser"])
        XCTAssertTrue(flags.allSatisfy { $0.kind == .identifier && $0.holdsSend })
        let relaxed = HighRiskFlags.flags(raw: "open user_settings.json", final: "Open user_settings.json.", identifiersHoldSend: false)
        XCTAssertEqual(relaxed.count, 1)
        XCTAssertEqual(HighRiskFlags.holdingSend(relaxed), [])

        XCTAssertEqual(HighRiskFlags.snippet(for: "8080", in: "Please use port 8080 on the staging host"), "…se port 8080 on the…")
        let many = (0..<40).map { "v\($0)x" }.joined(separator: " ")
        XCTAssertEqual(HighRiskFlags.flags(raw: many, final: many).count, HighRiskFlags.maximumStored)
    }
}

@MainActor
final class SendDecisionTests: XCTestCase {
    private let flag = DictationFlag(kind: .number, text: "50", snippet: "to 50 seconds")

    /// Automatic send only for AI apps, code editors, terminals and apps the user made a rule for
    /// (AD-360); Shift waits longer and respects confirmation.
    func testAutomaticSendIsOnlyForAIChatsAndShiftSendRespectsConfirmation() {
        func automatic(_ bundleID: String?, _ delivered: TextDeliveryStatus = .delivered, rules: [String] = []) -> SendDecision {
            DictationPipeline.sendDecision(request: .auto, delivered: delivered, bundleID: bundleID, flags: [],
                                           options: SpeedOptions(ownRuleApps: rules))
        }
        let send = SendDecision.send(window: DictationPipeline.aiSendWindow)
        let unlisted = SendDecision.blocked("Pasted, not sent.")
        for app in ["com.openai.chat", "com.openai.codex", "com.anthropic.claudefordesktop", "com.google.GeminiMacOS",
                    "com.google.antigravity-ide", "com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.apple.Terminal"] {
            XCTAssertEqual(automatic(app), send, app)
        }
        // An installed web app can be Gmail as easily as ChatGPT, and an unknown app can be a chat.
        for app in ["com.google.Chrome.app.abcdef", "com.apple.Safari.WebApp.1234", "com.apple.Notes", "example.new-chat"] {
            XCTAssertEqual(automatic(app), unlisted, app)
            XCTAssertEqual(automatic(app, rules: ["another.app"]), unlisted, app)
            XCTAssertEqual(automatic(app, rules: ["another.app", app.uppercased()]), send, "\(app) has its own rule")
        }
        XCTAssertEqual(automatic(nil), unlisted)
        for person in ["com.apple.mail", "com.tinyspeck.slackmacgap", "com.apple.MobileSMS", "com.apple.Safari", "com.google.Chrome", "com.openai.atlas",
                       "com.mirror-browser", "org.mozilla.nightly", "net.librewolf.librewolf", "io.ungoogled-software.ungoogled-chromium",
                       "com.tdesktop.Telegram", "org.mozilla.thunderbird", "us.zoom.xos"] {
            for rules in [[], [person]] { XCTAssertEqual(automatic(person, rules: rules), .none, person) }
        }
        for rules in [[], ["dev.warp.Warp-Stable"]] {
            XCTAssertEqual(automatic("dev.warp.Warp-Stable", .sentUnverified, rules: rules),
                           .blocked("Pasted, not sent: this app can't confirm the paste."), "Never automatic without confirmation")
        }

        var shiftOptions = SpeedOptions()
        XCTAssertEqual(DictationPipeline.sendDecision(request: .shift, delivered: .delivered, bundleID: "com.tinyspeck.slackmacgap",
                                                      flags: [], options: shiftOptions), .send(window: DictationPipeline.personSendWindow))
        guard case .blocked = DictationPipeline.sendDecision(request: .shift, delivered: .sentUnverified, bundleID: "dev.zed.Zed",
                                                             flags: [], options: shiftOptions) else { return XCTFail("Unconfirmed paste must not send") }
        shiftOptions.sendsWhenUnconfirmed = true
        XCTAssertEqual(DictationPipeline.sendDecision(request: .shift, delivered: .sentUnverified, bundleID: "dev.zed.Zed",
                                                      flags: [], options: shiftOptions), .send(window: DictationPipeline.personSendWindow))
        guard case .blocked = DictationPipeline.sendDecision(request: .shift, delivered: .delivered, bundleID: "com.apple.mail",
                                                             flags: [], options: shiftOptions) else { return XCTFail("Mail does not send with Return") }
        XCTAssertEqual(DictationPipeline.sendDecision(request: .shift, delivered: .notDelivered, bundleID: "com.openai.chat",
                                                      flags: [], options: shiftOptions), .none)
        XCTAssertEqual(DictationPipeline.sendDecision(request: nil, delivered: .delivered, bundleID: "com.openai.chat",
                                                      flags: [flag], options: shiftOptions), .none)
    }

    /// AD-360 only takes sends away: whatever is sent now was sent by the rule before it.
    func testAutomaticSendReachesNoAppItDidNotReachBefore() {
        func sentBefore(_ bundleID: String?, _ delivered: TextDeliveryStatus) -> Bool {
            !DictationPipeline.isBrowser(bundleID) && delivered == .delivered
                && ![.email, .workChat, .personalChat].contains(AppFamily.classify(bundleID: bundleID))
        }
        let apps: [String?] = [nil, "", "example.app", "com.google.Chrome.app.abcdef", "com.apple.Safari.WebApp.1234", "com.microsoft.edgemac.app.abcdef"]
            + DictationPipeline.browserBundlePrefixes + DictationPipeline.otherPeopleAppPrefixes
            + SpeedMetricsSnapshot.aiDestinationPrefixes + AppFamily.bundlePrefixes(for: Set(AppFamily.allCases))
        var sent = 0
        for app in apps {
            for delivered in [TextDeliveryStatus.delivered, .sentUnverified, .notDelivered] {
                for rules in [[], [app ?? ""]] {
                    let decision = DictationPipeline.sendDecision(request: .auto, delivered: delivered, bundleID: app, flags: [],
                                                                  options: SpeedOptions(ownRuleApps: rules))
                    guard case .send = decision else { continue }
                    sent += 1
                    XCTAssertTrue(sentBefore(app, delivered), "\(app ?? "no app") \(delivered) \(rules)")
                }
            }
        }
        XCTAssertGreaterThan(sent, 2 * SpeedMetricsSnapshot.aiDestinationPrefixes.count)
        for prefix in SpeedMetricsSnapshot.aiDestinationPrefixes {
            XCTAssertFalse(DictationPipeline.neverSendsAutomatically(in: prefix), prefix)
        }
    }

    func testAdvisoryIdentifiersCannotHideAnAutomaticSendHold() {
        let words = (1...20).map { "file_\($0)" }.joined(separator: " ")
        let flags = HighRiskFlags.flags(raw: words, final: words + " NASA", identifiersHoldSend: false)
        let decision = DictationPipeline.sendDecision(request: .auto, delivered: .delivered, bundleID: "com.openai.chat",
                                                       flags: flags, options: SpeedOptions())
        guard case .hold(let held) = decision else { return XCTFail("The new term must block Return") }
        XCTAssertEqual(held.map(\.text), ["NASA"])
    }

    /// Holding flags keep the text pasted without sending; the held notice lists at most three.
    func testHoldingFlagsKeepTheTextUnsentAndTheNoticeListsAtMostThree() {
        XCTAssertEqual(DictationPipeline.sendDecision(request: .auto, delivered: .delivered, bundleID: "com.openai.chat",
                                                      flags: [flag], options: SpeedOptions()), .hold([flag]))
        let quiet = DictationFlag(kind: .identifier, text: "fetchUser", snippet: "fix fetchUser", holdsSend: false)
        XCTAssertEqual(DictationPipeline.sendDecision(request: .auto, delivered: .delivered, bundleID: "com.openai.chat",
                                                      flags: [quiet], options: SpeedOptions()), .send(window: DictationPipeline.aiSendWindow))

        let flags = (1...5).map { DictationFlag(kind: .number, text: "\($0)", snippet: "n\($0)") }
        let notice = DictationPipeline.heldNotice(flags, handling: .showAndWait)
        XCTAssertTrue(notice.contains("“n1”") && notice.contains("“n3”"))
        XCTAssertFalse(notice.contains("“n4”"))
        XCTAssertFalse(DictationPipeline.heldNotice(flags, handling: .pasteOnly).contains("“n1”"))
    }
}

final class ProfileOutputTests: XCTestCase {
    /// Older profile files decode without output or send; cursor delivery follows the app
    /// default only without the profile's own choice; Shift shortcuts cannot lock a send.
    func testProfileOutputDecodingCursorDeliveryAndShiftShortcuts() throws {
        let json = #"{"id":"6B1F0C1E-0000-4000-8000-000000000001","name":"Clean","symbol":"sparkles","usesLLM":true,"task":"","instructions":"x","isBuiltIn":true}"#
        let profile = try JSONDecoder().decode(RefinementProfile.self, from: Data(json.utf8))
        XCTAssertNil(profile.output)
        XCTAssertFalse(profile.sendsAutomatically)
        XCTAssertFalse(profile.reviewBeforePasting)
        var updated = profile
        updated.output = ProfileOutput(kind: .file, filePath: "~/Notes/{date}.md")
        updated.sendsAutomatically = true
        updated.reviewBeforePasting = true
        let roundTrip = try JSONDecoder().decode(RefinementProfile.self, from: JSONEncoder().encode(updated))
        XCTAssertEqual(roundTrip, updated)

        var cursor = RefinementProfile(name: "AI", instructions: "")
        XCTAssertTrue(cursor.deliversToCursor(appDefault: .cursor))
        XCTAssertFalse(cursor.deliversToCursor(appDefault: .script))
        cursor.output = .copy
        XCTAssertFalse(cursor.deliversToCursor(appDefault: .cursor))
        cursor.output = .cursor
        XCTAssertTrue(cursor.deliversToCursor(appDefault: .script))

        XCTAssertTrue(Hotkey(keyCode: 49, modifiers: Hotkey.maskShift | Hotkey.maskCommand).usesShift)
        XCTAssertTrue(Hotkey(keyCode: 60, isModifierOnly: true).usesShift)
        XCTAssertFalse(Hotkey.controlOption.usesShift)
    }

    /// Duplicates keep output and send; practice never sends or writes elsewhere; speed
    /// settings persist and profile shortcuts are bounded.
    @MainActor
    func testDuplicationPracticeAndSpeedSettingsPersistence() throws {
        do {
            let directory = TestScratch.directory.appendingPathComponent("speed-profiles-\(UUID())")
            defer { try? FileManager.default.removeItem(at: directory) }
            let store = ProfileStore(directory: directory)
            var clean = store.activeProfile
            clean.output = .copy
            clean.sendsAutomatically = true
            store.update(clean)
            let copy = try XCTUnwrap(store.duplicate(id: clean.id))
            XCTAssertEqual(copy.output, .copy)
            XCTAssertTrue(copy.sendsAutomatically)
        }

        do {
            let suite = "speed-practice-\(UUID())"
            defer { TestScratch.removeDefaults(suite) }
            let settings = AppSettings(defaults: TestScratch.defaults(suite))
            var profile = RefinementProfile(name: "AI", instructions: "")
            profile.output = .copy
            profile.sendsAutomatically = true
            settings.beginOnboardingPractice()
            let practice = settings.effectiveProfile(profile)
            settings.outputDestination = .script
            XCTAssertTrue(practice.deliversToCursor(appDefault: settings.outputDestination))
            XCTAssertFalse(practice.sendsAutomatically)
            settings.endOnboardingPractice()
        }

        let suite = "speed-settings-\(UUID())"
        defer { TestScratch.removeDefaults(suite) }
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        XCTAssertFalse(settings.sendWithShift)
        XCTAssertEqual(settings.flagHandling, .showAndWait)
        XCTAssertTrue(settings.identifiersHoldSend)
        XCTAssertNil(settings.editHotkey)
        XCTAssertFalse(settings.hadExistingSetup)
        settings.sendWithShift = true
        settings.flagHandling = .pasteOnly
        settings.editHotkey = Hotkey(keyCode: 14, modifiers: Hotkey.maskControl | Hotkey.maskAlternate)
        settings.profileHotkeys = (0..<4).map { _ in ProfileHotkey(profileID: RefinementProfile.cleanID) }
        XCTAssertEqual(settings.profileHotkeys.count, ProfileHotkey.maximumCount)
        let reloaded = AppSettings(defaults: TestScratch.defaults(suite))
        XCTAssertTrue(reloaded.sendWithShift)
        XCTAssertEqual(reloaded.flagHandling, .pasteOnly)
        XCTAssertEqual(reloaded.editHotkey, settings.editHotkey)
        XCTAssertEqual(reloaded.profileHotkeys.count, ProfileHotkey.maximumCount)
        reloaded.editHotkey = nil
        XCTAssertNil(AppSettings(defaults: TestScratch.defaults(suite)).editHotkey)
    }
}

final class FileAppendDeliveryTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = TestScratch.directory.appendingPathComponent("speed-append-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Template fields fill without letting app names escape the folder, unusable
    /// templates report a reason, and each dictation becomes its own line.
    func testTemplatesUnavailableReasonsAndOneLinePerDictation() async throws {
        let date = Date(timeIntervalSince1970: 1_793_000_000)
        let path = FileAppendDelivery.resolvedPath("/tmp/{date} {time} {app}.md", app: "Evil/../App", date: date)
        XCTAssertFalse(path.contains("{"))
        XCTAssertTrue(path.hasPrefix("/tmp/"))
        XCTAssertFalse(path.dropFirst(5).contains("/"), "An app name cannot add a folder")
        XCTAssertTrue(FileAppendDelivery.resolvedPath("~/x.md", app: nil).hasPrefix("/"))

        XCTAssertNotNil(FileAppendDelivery.unavailableReason(template: ""))
        XCTAssertNotNil(FileAppendDelivery.unavailableReason(template: "relative/path.md"))
        XCTAssertNotNil(FileAppendDelivery.unavailableReason(template: directory.path), "A folder is not a file")
        XCTAssertNotNil(FileAppendDelivery.unavailableReason(template: directory.appendingPathComponent("missing/x.md").path))
        XCTAssertNil(FileAppendDelivery.unavailableReason(template: directory.appendingPathComponent("new.md").path))

        let file = directory.appendingPathComponent("notes.md")
        try Data("Existing line without newline".utf8).write(to: file)
        try await FileAppendDelivery.append("First", template: file.path, app: nil)
        try await FileAppendDelivery.append("Second", template: file.path, app: nil)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Existing line without newline\nFirst\nSecond\n")
        let fresh = directory.appendingPathComponent("{app}.md")
        try await FileAppendDelivery.append("Only", template: fresh.path, app: "Journal")
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("Journal.md"), encoding: .utf8), "Only\n")
    }

    /// AD-360: a folder named after the app is unknown until recording starts, so Settings and
    /// Home check only the folders before it.
    func testSettingsDoNotRefuseAFolderNamedAfterTheApp() throws {
        let directory = TestScratch.directory.appendingPathComponent("append-template-\(UUID())")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Journal"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let template = directory.path + "/{app}/{date}.md"
        XCTAssertNil(FileAppendDelivery.templateIssue(template))
        XCTAssertNil(FileAppendDelivery.unavailableReason(template: template, app: "Journal"))
        XCTAssertNotNil(FileAppendDelivery.unavailableReason(template: template, app: "Mail"), "Recording knows the app")
        XCTAssertNil(FileAppendDelivery.templateIssue(directory.path + "/{app}.md"))
        for wrong in ["", "{app}/x.md", "notes/{app}/x.md", directory.path + "/missing/{app}/x.md", directory.path + "/missing/x.md", directory.path] {
            XCTAssertNotNil(FileAppendDelivery.templateIssue(wrong), wrong)
        }
    }

    /// AD-360: another program can hold a file for as long as it likes. At the deadline, or when
    /// Glyvox quits, the wait ends, and the text is not added behind the person's back later.
    func testABusyFileEndsTheWaitAndIsNeverWrittenLater() async throws {
        let directory = TestScratch.directory.appendingPathComponent("append-busy-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("log.md"), path = file.path
        try Data("Before\n".utf8).write(to: file)
        let isHeld = Locked(false), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        DispatchQueue(label: "test.file-holder").async {
            NSFileCoordinator().coordinate(writingItemAt: file, options: [], error: nil) { _ in
                isHeld.value = true
                _ = release.wait(timeout: .now() + 60)
            }
        }
        try await waitUntil("the file is held") { isHeld.value }

        let writes = FileWrites()
        do {
            try await FileAppendDelivery.append("Late", template: path, app: nil, timeout: 0.2, writes: writes)
            XCTFail("The file is still held")
        } catch FileAppendDelivery.Failure.busy {}
        XCTAssertEqual(writes.count, 0)

        let quitting = Task { try await FileAppendDelivery.append("Quit", template: path, app: nil, timeout: 300, writes: writes) }
        try await waitUntil("the write waits") { writes.count == 1 }
        writes.giveUpAll()
        do {
            try await quitting.value
            XCTFail("The file is still held")
        } catch FileAppendDelivery.Failure.busy {}
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Before\n")

        release.signal()
        try await FileAppendDelivery.append("After", template: path, app: nil, timeout: 300, writes: writes)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Before\nAfter\n")
    }

    /// AD-360: once writing began, nobody can say that nothing was added.
    func testAWriteThatBeganAndDoesNotEndIsUncertain() async throws {
        let directory = TestScratch.directory.appendingPathComponent("append-uncertain-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("log.md").path
        let hasBegun = Locked(false), release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        let writes = FileWrites()
        let task = Task {
            try await FileAppendDelivery.append("Text", template: path, app: nil, timeout: 300, writes: writes) { _, _ in
                hasBegun.value = true
                _ = release.wait(timeout: .now() + 60)
            }
        }
        try await waitUntil("writing begins") { hasBegun.value }
        writes.giveUpAll()
        do {
            try await task.value
            XCTFail("The write has not ended")
        } catch FileAppendDelivery.Failure.uncertain {}
    }

    /// AD-360: a disk that fills up halfway leaves no half line and no empty file, and what
    /// another program added meanwhile stays.
    func testAFailedWriteLeavesTheFileAsItWas() throws {
        let directory = TestScratch.directory.appendingPathComponent("append-failed-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let half: (FileHandle, Data) throws -> Void = { handle, line in
            try handle.write(contentsOf: line.prefix(line.count / 2))
            throw CocoaError(.fileWriteOutOfSpace)
        }
        func isDiskFull(_ error: any Error) -> Bool { (error as? CocoaError)?.code == .fileWriteOutOfSpace }
        let file = directory.appendingPathComponent("log.md")
        try Data("Existing".utf8).write(to: file)
        XCTAssertThrowsError(try FileAppendDelivery.appendLine("A longer line", to: file, write: half)) { XCTAssertTrue(isDiskFull($0), "\($0)") }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Existing")

        let fresh = directory.appendingPathComponent("fresh.md")
        XCTAssertThrowsError(try FileAppendDelivery.appendLine("A longer line", to: fresh, write: half)) { XCTAssertTrue(isDiskFull($0), "\($0)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fresh.path))

        XCTAssertThrowsError(try FileAppendDelivery.appendLine("Mine", to: file, write: { handle, line in
            try handle.write(contentsOf: line.prefix(3) + Data("Theirs".utf8))
            throw CocoaError(.fileWriteOutOfSpace)
        })) { error in
            guard case FileAppendDelivery.Failure.uncertain = error else { return XCTFail("\(error)") }
        }
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).hasSuffix("Theirs"))
    }
}

final class SpeedMetricsStoreTests: XCTestCase {
    /// Speed counts persist and stay bounded; History stores flags and the send outcome.
    func testSpeedCountsPersistAndHistoryStoresFlagsAndSendOutcome() async throws {
        let directory = TestScratch.directory.appendingPathComponent("speed-metrics-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SpeedMetricsStore(directory: directory)
        await store.noteAcceptedPress()
        await store.noteAcceptedPress()
        await store.noteIgnoredPress()
        for ms in [100, 300, 200] { await store.noteCapture(ms: ms, transport: "builtIn") }
        await store.noteDelivery(bundleID: "com.openai.chat", status: .delivered)
        await store.noteDelivery(bundleID: "com.openai.chat", status: .notDelivered, failure: .pasteIgnored)
        await store.noteDelivery(bundleID: "dev.warp.Warp-Stable", status: .sentUnverified)
        await store.noteDelivery(bundleID: nil, status: .delivered)

        let reloaded = await SpeedMetricsStore(directory: directory).snapshot()
        XCTAssertEqual(reloaded.acceptedPresses, 2)
        XCTAssertEqual(reloaded.ignoredPerHundred, 50)
        XCTAssertEqual(reloaded.medianCaptureMs(transport: "builtIn"), 200)
        XCTAssertEqual(reloaded.deliveries["com.openai.chat"],
                       .init(delivered: 1, sentUnverified: 0, notDelivered: 1, reasons: ["pasteIgnored": 1]))
        let ai = reloaded.deliveries(matching: SpeedMetricsSnapshot.aiDestinationPrefixes)
        XCTAssertEqual(ai.total, 3)
        let json = try String(contentsOf: directory.appendingPathComponent(SpeedMetricsStore.filename), encoding: .utf8)
        XCTAssertFalse(json.contains("text"), "Counts only")

        for _ in 0..<(SpeedMetricsSnapshot.maximumSamples + 5) { await store.noteCapture(ms: 1, transport: "usb") }
        let bounded = await store.snapshot()
        XCTAssertEqual(bounded.captureSamples.count, SpeedMetricsSnapshot.maximumSamples)
        XCTAssertEqual(SpeedMetricsStore.transportName(nil), "unknown")

        let history = try HistoryStore(inMemory: true)
        let flag = DictationFlag(kind: .number, text: "50", snippet: "to 50 s")
        try history.save(DictationRecord(mode: "Clean", family: "general", rawTranscript: "a", refinedText: "a", finalText: "a",
                                         asrEngine: "t", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true,
                                         outputDestination: "cursor", outputSucceeded: true,
                                         flags: DictationRecord.encodeFlags([flag]), sendRequest: SendRequest.auto.rawValue, submitted: false))
        try history.save(DictationRecord(mode: "Clean", family: "general", rawTranscript: "b", refinedText: "b", finalText: "b",
                                         asrEngine: "t", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: false,
                                         outputDestination: DictationRecord.copyDestination, outputSucceeded: true,
                                         flags: "[]", sendRequest: SendRequest.shift.rawValue, submitted: true))
        try history.save(DictationRecord(mode: "Clean", family: "general", rawTranscript: "c", refinedText: "c", finalText: "c",
                                         asrEngine: "t", audioSeconds: 1, asrMs: 1, llmMs: 0, inserted: true))
        let records = try history.recent()
        let flagged = try XCTUnwrap(records.first { $0.rawTranscript == "a" })
        XCTAssertEqual(flagged.decodedFlags, [flag])
        XCTAssertEqual(flagged.submitted, false)
        XCTAssertEqual(try XCTUnwrap(records.first { $0.rawTranscript == "b" }).deliveryStatus, .delivered,
                       "A copy-only profile's intended outcome is delivered")
        let stats = try history.speedStatistics()
        XCTAssertEqual(stats.checked, 2)
        XCTAssertEqual(stats.flagged, 1)
        XCTAssertEqual(stats.holding, 1)
        XCTAssertEqual(stats.sendRequested, 2)
        XCTAssertEqual(stats.sent, 1)
    }
}

/// Each phase builds its own `SpeedFixture`, so phases share no pipeline, history or settings.
@MainActor
final class SpeedPipelineTests: XCTestCase {
    func testReviewBelongsToTheResolvedProfileAndIsCapturedForThisRecording() throws {
        let f = try SpeedFixture(speech: "test")
        defer { f.cleanUp() }
        let defaults = TestScratch.defaults(f.suite)
        defaults.set(Data("true".utf8), forKey: "settings.reviewBeforePasting")
        let clean = f.profiles.activeProfileID
        XCTAssertFalse(f.pipeline.recordingSnapshot().speed.reviewBeforePasting)
        XCTAssertTrue(f.profiles.profiles.allSatisfy { !$0.reviewBeforePasting })
        f.setReview(true)
        let app = "example.editor"
        f.profiles.setChoosesProfileByApp(true)
        _ = f.profiles.addAppRule(.app(bundleID: app), profileID: RefinementProfile.conciseID)
        XCTAssertFalse(f.pipeline.recordingSnapshot(app: app).speed.reviewBeforePasting)
        let forced = f.pipeline.recordingSnapshot(app: app, request: .init(profileID: clean))
        XCTAssertTrue(forced.speed.reviewBeforePasting)
        XCTAssertFalse(f.pipeline.recordingSnapshot(request: .init(intent: .editSelection)).speed.reviewBeforePasting)
        f.settings.beginOnboardingPractice()
        XCTAssertFalse(f.pipeline.recordingSnapshot().speed.reviewBeforePasting)
        f.settings.endOnboardingPractice()
        let copy = try XCTUnwrap(f.profiles.duplicate(id: clean))
        XCTAssertFalse(copy.reviewBeforePasting)
        XCTAssertFalse(f.profiles.addNew().reviewBeforePasting)
        XCTAssertTrue(ProfileStore(directory: f.directory).activeProfile.reviewBeforePasting)
        f.profiles.resetProfile(id: clean)
        XCTAssertFalse(f.pipeline.recordingSnapshot().speed.reviewBeforePasting)
        XCTAssertTrue(forced.speed.reviewBeforePasting)
    }

    func testUncertainRepeatedWordUsesItsOwnAudioOrMarksAmbiguity() throws {
        let f = try SpeedFixture(speech: "🎙 Friday then Friday")
        defer { f.cleanUp() }
        f.setReview(true)
        var transcript = Transcript(text: "🎙 Friday then Friday", engine: "test", latencyMs: 1)
        transcript.cues = [.init(text: "Friday", start: 1, end: 1.4),
                           .init(text: "Friday", start: 12, end: 12.6, uncertain: true)]
        func review() -> DictationReview {
            let plan = f.pipeline.speedPlan(transcript: transcript, final: transcript.text,
                snapshot: f.pipeline.recordingSnapshot(), delivery: .normal, token: UUID())
            return DictationReview(transcript: transcript, final: transcript.text, flags: plan.flags ?? [],
                                   sampleCount: 240_000, cueIndices: plan.cueIndices)
        }
        let second = try XCTUnwrap(review().items.first)
        XCTAssertEqual(review().items.count, 1)
        XCTAssertFalse(second.isApproximate)
        XCTAssertTrue(second.samples.contains(12 * 16_000))
        XCTAssertFalse(second.samples.contains(16_000))
        XCTAssertEqual((transcript.text as NSString).replacingCharacters(in: second.range, with: "Monday"),
                       "🎙 Friday then Monday")
        transcript.cues[1].end = 45
        XCTAssertTrue(try XCTUnwrap(review().items.first).isApproximate)
        transcript.cues[1].end = 12.6
        transcript.cues.removeFirst()
        // Either Friday could be the unsure one: both are marked.
        XCTAssertEqual(review().items.count, 2)
        XCTAssertTrue(review().items.allSatisfy { $0.reasons.contains(.uncertain) })
    }


    /// Engines report confidence word by word: adjacent unsure words are one
    /// place with one clip across them, and a sure word between keeps two.
    func testAdjacentUncertainWordsFormOnePlaceWithOneClip() throws {
        let text = "Send it to Mara Lindqvist on Friday."
        var transcript = Transcript(text: text, engine: "test", latencyMs: 1)
        let words = ["Send", "it", "to", "Mara", "Lindqvist", "on", "Friday."]
        transcript.cues = words.enumerated().map { index, word in
            .init(text: word, start: Double(index) * 0.5, end: Double(index) * 0.5 + 0.4,
                  uncertain: ["Mara", "Lindqvist", "Friday."].contains(word))
        }
        let review = DictationReview(transcript: transcript, final: text, sampleCount: 160_000)
        XCTAssertEqual(review.items.map(\.original), ["Mara Lindqvist", "Friday"])
        let name = try XCTUnwrap(review.items.first)
        XCTAssertFalse(name.isApproximate)
        XCTAssertTrue(name.samples.contains(Int(1.5 * 16_000)) && name.samples.contains(Int(2.4 * 16_000)))
        XCTAssertEqual(DictationReview.joined([NSRange(location: 0, length: 2), NSRange(location: 3, length: 2)],
                                              in: "ab, cd" as NSString).count, 2, "Punctuation keeps places apart")
    }

    func testPaddedWhisperEndingOffersReviewOfActualAudioWithoutDeletingSpeech() throws {
        let f = try SpeedFixture(speech: "終了します。 Thank you.")
        defer { f.cleanUp() }
        let count = 169_231 * 16
        var transcript = Transcript(text: "終了します。 Thank you.", engine: "whisperkit:turbo", latencyMs: 1)
        transcript.cues = [.init(text: "終了します。", start: 166, end: 169.23),
                           .init(text: " Thank you.", start: 169.23, end: 199.21)]
        func plan() -> DictationPipeline.SpeedPlan {
            f.pipeline.speedPlan(transcript: transcript, final: transcript.text,
                snapshot: f.pipeline.recordingSnapshot(), delivery: .normal, token: UUID(), sampleCount: count)
        }
        XCTAssertTrue(try XCTUnwrap(plan().flags).isEmpty)
        f.setReview(true)
        let checked = plan()
        let flags = try XCTUnwrap(checked.flags)
        XCTAssertEqual(flags.map(\.text), ["Thank you."])
        let review = DictationReview(transcript: transcript, final: transcript.text, flags: flags,
                                      sampleCount: count, cueIndices: checked.cueIndices)
        XCTAssertEqual(review.proposed, transcript.text)
        XCTAssertEqual(review.items.first?.samples, (count - 96_000)..<count)
        XCTAssertEqual(review.items.first?.isApproximate, true)
        transcript.cues[1].uncertain = true
        XCTAssertEqual(plan().flags?.count, 1)
        transcript.cues[1].uncertain = false
        transcript.cues[1].start = 168.1
        XCTAssertEqual(plan().flags, [], "Spoken English may end a Japanese sentence")
        transcript.cues[1].start = 169.23
        transcript.cues[1].end = 169.24
        XCTAssertEqual(plan().flags, [], "Timestamp rounding alone is not evidence")
        transcript.cues[1].end = 199.21
        transcript.engine = "deepgram"
        XCTAssertEqual(plan().flags, [])
        transcript.engine = "whisperkit:turbo"
        transcript.text = "終了します。 Thank you for helping."
        transcript.cues[1].text = " Thank you for helping."
        XCTAssertEqual(plan().flags, [])
    }

    /// What was compared in the background decides exactly what comparing on the spot decides (AD-403).
    func testAPreparedComparisonGivesTheSamePlan() async throws {
        let f = try SpeedFixture(speech: "send 35 dollars to Mara")
        defer { f.cleanUp() }
        var transcript = Transcript(text: "send 35 dollars to Mara", engine: "test", latencyMs: 1)
        transcript.cues = [.init(text: "Mara", start: 2, end: 2.6, uncertain: true)]
        let final = "Send 53 dollars to Mara."
        for enabled in [false, true] {
            f.setReview(enabled)
            let snapshot = f.pipeline.recordingSnapshot()
            let check = await f.pipeline.compared { [transcript] in
                DictationPipeline.checkText(transcript: transcript, final: final, snapshot: snapshot, sampleCount: 64_000,
                                            reviewingWith: enabled ? [] : nil)
            }
            let prepared = f.pipeline.speedPlan(transcript: transcript, final: final, snapshot: snapshot, delivery: .normal,
                                                token: UUID(), sampleCount: 64_000, check: check)
            let direct = f.pipeline.speedPlan(transcript: transcript, final: final, snapshot: snapshot, delivery: .normal,
                                              token: UUID(), sampleCount: 64_000)
            XCTAssertEqual(prepared.flags, direct.flags)
            XCTAssertEqual(prepared.cueIndices, direct.cueIndices)
            XCTAssertEqual(prepared.flags?.contains { $0.kind == .number }, true)
            XCTAssertEqual(check.review?.items, enabled ? DictationReview(transcript: transcript, final: final, flags: direct.flags ?? [],
                sampleCount: 64_000, cueIndices: direct.cueIndices, dictionary: snapshot.dictionary).items : nil)
        }
    }

    /// AD-428: the recording's speech language reaches both comparisons.
    func testNumbersWithoutKanaAreComparedInTheSpeechLanguage() async throws {
        let f = try SpeedFixture(speech: "二百五")
        defer { f.cleanUp() }
        f.setReview(true)
        for (language, right, wrong) in [("ja", "205", "250"), ("zh", "250", "205"), ("yue", "250", "205")] {
            f.settings.asr.language = language
            let snapshot = f.pipeline.recordingSnapshot()
            for (final, isMarked) in [(right, false), (wrong, true)] {
                let check = DictationPipeline.checkText(transcript: Transcript(text: "二百五", engine: "test", latencyMs: 1), final: final,
                                                        snapshot: snapshot, sampleCount: 64_000, reviewingWith: [])
                XCTAssertEqual(check.flags.contains { $0.kind == .number }, isMarked, "\(language) \(final)")
                XCTAssertEqual(check.review?.items.isEmpty, !isMarked, "\(language) \(final)")
            }
        }
    }

    func testLowConfidenceCanTriggerReviewEvenWhenRefinementChangedNothing() throws {
        let f = try SpeedFixture(speech: "meet Friday")
        defer { f.cleanUp() }
        var transcript = Transcript(text: "meet Friday", engine: "test", latencyMs: 1)
        transcript.cues = [.init(text: "Friday", start: 2, end: 2.6, uncertain: true)]
        for enabled in [false, true] {
            f.setReview(enabled)
            let plan = f.pipeline.speedPlan(transcript: transcript, final: transcript.text,
                snapshot: f.pipeline.recordingSnapshot(), delivery: .normal, token: UUID())
            XCTAssertEqual(plan.flags?.map(\.text), enabled ? ["Friday"] : [])
        }
    }

    func testCancellingOrQuittingAnInteractiveReviewSavesLatestDraftOnce() async throws {
        for quit in [false, true] {
            let f = try SpeedFixture(speech: "Use user_service")
            defer { f.cleanUp() }
            f.setReview(true)
            f.setActiveProfile(output: nil, sendsAutomatically: true)
            XCTAssertNil(f.pipeline.keepPendingReview())
            f.pipeline.reviewBeforePaste = { [weak pipeline = f.pipeline] _, _ in
                defer { pipeline?.onKeepReviewDraft = nil }
                return await withCheckedContinuation { continuation in
                    var finished = false
                    pipeline?.onKeepReviewDraft = {
                        guard !finished else { return }
                        finished = true
                        continuation.resume(returning: .draft("My last edit"))
                    }
                }
            }
            f.pipeline.startRecording()
            try await waitUntil("recording") { f.pipeline.isRecording }
            f.pipeline.stopAndProcess()
            try await waitUntil("review open") { f.pipeline.onKeepReviewDraft != nil }
            if quit {
                let task = try XCTUnwrap(f.pipeline.keepPendingReview())
                await task.value
            } else {
                f.pipeline.cancel()
                f.pipeline.cancel()
                try await waitUntil("draft kept") { !f.pipeline.isBusy }
            }
            await f.pipeline.finishPendingDelivery(flushClipboard: quit)
            XCTAssertNil(f.pipeline.keepPendingReview())
            XCTAssertEqual(f.probe.insertedTexts, [])
            XCTAssertEqual(f.probe.returns, 0)
            let entries = try f.history.recent()
            XCTAssertEqual(entries.map(\.finalText), ["My last edit"])
            XCTAssertEqual(entries.first?.rawTranscript, "Use user_service")
            XCTAssertEqual(entries.first?.deliveryStatus, .notDelivered)
        }
    }

    /// The review was open, saving its draft took longer than the wait, and quitting was then
    /// approved; or quitting was approved while it was still open (AD-329).
    func testAnApprovedQuitSavesTheReviewDraftThatTookTooLong() async throws {
        for timesOut in [true, false] {
            let f = try SpeedFixture(speech: "Use user_service")
            defer { f.cleanUp() }
            f.setReview(true)
            f.setActiveProfile(output: nil, sendsAutomatically: true)
            f.pipeline.reviewBeforePaste = { [weak pipeline = f.pipeline] _, _ in
                defer { pipeline?.onKeepReviewDraft = nil }
                return await withCheckedContinuation { continuation in
                    var finished = false
                    pipeline?.onKeepReviewDraft = {
                        guard !finished else { return }
                        finished = true
                        continuation.resume(returning: .draft("My last edit"))
                    }
                }
            }
            let (gate, open) = AsyncStream.makeStream(of: Void.self)
            f.pipeline.saveToHistory = { store, record, samples in
                for await _ in gate { break }
                return try store.save(record, samples: samples)
            }
            f.pipeline.startRecording()
            try await waitUntil("recording") { f.pipeline.isRecording }
            f.pipeline.stopAndProcess()
            try await waitUntil("review open") { f.pipeline.onKeepReviewDraft != nil }
            XCTAssertEqual(f.pipeline.dictationAtQuit, .text)
            if timesOut {
                let draft = f.pipeline.keepPendingReview()
                await draft?.value
                do {
                    try await OperationDeadline.run(seconds: 0) { @MainActor [pipeline = f.pipeline] in await pipeline.finishDeliveryForQuit() }
                    XCTFail("Saving was held back")
                } catch {}
                XCTAssertTrue(f.pipeline.hasPendingDelivery)
            }
            f.pipeline.beginQuitting()
            XCTAssertTrue(f.pipeline.hasWordsToSave)
            open.yield()
            open.finish()
            await f.pipeline.finishDeliveryForQuit()
            XCTAssertFalse(f.pipeline.hasWordsToSave)
            XCTAssertEqual(try f.history.recent().map(\.finalText), ["My last edit"])
            XCTAssertEqual(f.probe.insertedTexts, [])
            XCTAssertEqual(f.probe.returns, 0)
        }
    }

    func testRetryCancelledDuringEarlierClipboardWaitSkipsReviewAndKeepsItsRecording() async throws {
        let f = try SpeedFixture(speech: "Use user_service")
        defer { f.cleanUp() }
        f.setReview(true)
        // AD-190: retries never open review, even with something to check.
        f.pipeline.reviewBeforePaste = { _, _ in XCTFail("A retry opened review"); return .paste("Use my_last_edit") }
        f.pipeline.inserter.unverifiedRestoreDelay = 8  // seconds of margin on a busy Mac
        f.clipboard.clearContents()
        f.clipboard.setString("Before", forType: .string)
        _ = await f.pipeline.inserter.insertViaPaste("Earlier paste", pasteboard: f.clipboard,
                                                      postPaste: { true }, unverifiable: true)
        f.pipeline.retain(Array(repeating: 0.1, count: 16_000), context: .empty, target: nil, issue: "Retry")
        f.pipeline.retryRecording()
        try await waitUntil("prior receiver owns clipboard") { f.pipeline.deliveryAwaitingClipboard }
        try f.pipeline.cancelFromAutomation()
        try await waitUntil("retry saved") { !f.pipeline.isBusy }
        XCTAssertEqual(f.clipboard.string(forType: .string), "Earlier paste")
        await f.pipeline.finishPendingDelivery()
        XCTAssertEqual(f.clipboard.string(forType: .string), "Before")
        XCTAssertTrue(f.probe.insertedTexts.isEmpty)
        // A cancelled retry keeps its recording and saves nothing.
        XCTAssertTrue(f.pipeline.hasRecoverableRecording)
        XCTAssertEqual(f.probe.returns, 0)
        XCTAssertTrue(try f.history.recent().isEmpty)
    }

    func testCancelledReviewCannotWriteAfterAnAnswerArrives() async throws {
        let f = try SpeedFixture(speech: "Use user_service")
        defer { f.cleanUp() }
        f.setReview(true)
        var answered = false
        f.pipeline.reviewBeforePaste = { [weak pipeline = f.pipeline] _, _ in
            pipeline?.cancel()
            answered = true
            return .paste("Stale answer")
        }
        f.pipeline.startRecording()
        try await waitUntil("recording") { f.pipeline.isRecording }
        f.pipeline.stopAndProcess()
        try await waitUntil("cancelled after review") { answered && !f.pipeline.isBusy }
        XCTAssertNil(f.pipeline.lastOutcome)
        XCTAssertEqual(f.probe.insertedTexts, [])
        XCTAssertEqual(f.probe.returns, 0)
        XCTAssertTrue(try f.history.recent().isEmpty)
    }

    /// The comparison finds what review would ask about. Cancelled before it ends, review never opens (AD-403).
    func testCancellingDuringTheComparisonNeverOpensReview() async throws {
        let f = try SpeedFixture(speech: "Use user_service")
        defer { f.cleanUp() }
        f.setReview(true)
        f.pipeline.reviewBeforePaste = { review, _ in XCTFail("Review opened"); return .paste(review.proposed) }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        var isComparing = false, hasCompared = false
        f.pipeline.comparisonStarts = {
            isComparing = true
            // Not cancelled with the dictation, so its result arrives late.
            await Task { for await _ in gate { break } }.value
            hasCompared = true
        }
        f.pipeline.startRecording()
        try await waitUntil("recording") { f.pipeline.isRecording }
        f.pipeline.stopAndProcess()
        try await waitUntil("comparing") { isComparing }
        let processing = try XCTUnwrap(f.pipeline.processingTask)
        f.pipeline.cancel()
        open.yield()
        open.finish()
        await processing.value
        await f.pipeline.finishPendingDelivery()
        XCTAssertTrue(hasCompared)
        XCTAssertFalse(f.pipeline.isReviewOpen)
        XCTAssertEqual(f.probe.insertedTexts, [])
        let rows = try f.history.recent()
        XCTAssertEqual(rows.map(\.finalText), ["Use user_service"])
        XCTAssertEqual(rows.map(\.outputSucceeded), [false])
    }

    /// AD-473: what is pasted, flagged, reviewed, sent and saved holds the number that was said.
    func testAChangedNumberIsPutBackBeforeAnythingElseSeesTheText() async throws {
        let spoken = "meet at six with the whole team"
        for reviews in [false, true] {
            let f = try SpeedFixture(speech: spoken, refinement: ScriptedEditRefiner(answer: "Meet at seven with the whole team."))
            defer { f.cleanUp() }
            f.setReview(reviews)
            f.pipeline.reviewBeforePaste = { review, _ in XCTFail("Nothing is left to check"); return .paste(review.proposed) }
            f.setActiveProfile(output: nil, sendsAutomatically: !reviews)
            try await f.dictate()
            XCTAssertEqual(f.probe.insertedTexts, ["Meet at six with the whole team."])
            XCTAssertEqual(f.probe.returns, reviews ? 0 : 1)
            let saved = try XCTUnwrap(f.history.recent().first)
            XCTAssertEqual(saved.rawTranscript, spoken)
            XCTAssertEqual(saved.finalText, "Meet at six with the whole team.")
            XCTAssertEqual(saved.flags, "[]")
            XCTAssertNil(f.pipeline.lastOutcome?.llmSkippedReason)
        }
        // A number without a place of its own stays, and holds the send as before.
        let unsure = try SpeedFixture(speech: "bring apples and pears for the whole team",
                                      refinement: ScriptedEditRefiner(answer: "Bring 3 apples and pears for the whole team."))
        defer { unsure.cleanUp() }
        unsure.setActiveProfile(output: nil, sendsAutomatically: true)
        try await unsure.dictate()
        XCTAssertEqual(unsure.probe.insertedTexts, ["Bring 3 apples and pears for the whole team."])
        XCTAssertEqual(unsure.probe.returns, 0)
        // Still another number after that: the words as recognized are pasted, as for every rejected answer.
        let spokenTwice = "這個藥每天吃兩次，一次一顆，吃完飯再吃。"
        let swapped = try SpeedFixture(speech: spokenTwice, refinement: ScriptedEditRefiner(answer: "這個藥每天吃一次，一次兩顆，飯後服用。"))
        defer { swapped.cleanUp() }
        try await swapped.dictate()
        XCTAssertEqual(swapped.probe.insertedTexts, [spokenTwice])
        XCTAssertNotNil(swapped.pipeline.lastOutcome?.llmSkippedReason)
    }

    /// The words come from speech recognition, so they still get the Chinese script and Vocabulary; a retry and
    /// History's transcription take the same path.
    func testAPutBackNumberGetsTheScriptInEveryRun() async throws {
        let f = try SpeedFixture(speech: "会议改到星期三下午三点半", refinement: ScriptedEditRefiner(answer: "會議改到星期三下午四點半。"))
        defer { f.cleanUp() }
        f.settings.asr.chineseScript = .traditional
        let expected = "會議改到星期三下午三點半。"
        try await f.dictate()
        XCTAssertEqual(f.probe.insertedTexts, [expected])
        f.pipeline.retain(Array(repeating: 0.1, count: 16_000), context: .empty, target: nil, issue: "Retry")
        f.pipeline.retryRecording()
        try await waitUntil("retry finished") { !f.pipeline.isBusy && !f.pipeline.hasRecoverableRecording }
        XCTAssertEqual(f.pipeline.lastOutcome?.final, expected)
        f.pipeline.retranscribe { Array(repeating: 0.1, count: 16_000) }
        try await waitUntil("transcribed again") { !f.pipeline.isBusy && f.pipeline.reviewOutcome != nil }
        XCTAssertEqual(f.pipeline.reviewOutcome?.final, expected)
    }

    /// Cancelled while the answer is checked, a dictation never uses what the check finds later.
    func testCancellingWhileNumbersAreCheckedNeverUsesTheAnswer() async throws {
        let f = try SpeedFixture(speech: "meet at six with the whole team", refinement: ScriptedEditRefiner(answer: "Meet at seven with the whole team."))
        defer { f.cleanUp() }
        let (gate, open) = AsyncStream.makeStream(of: Void.self)
        var isComparing = false
        f.pipeline.comparisonStarts = {
            isComparing = true
            await Task { for await _ in gate { break } }.value
        }
        f.pipeline.startRecording()
        try await waitUntil("recording") { f.pipeline.isRecording }
        f.pipeline.stopAndProcess()
        try await waitUntil("comparing") { isComparing }
        let processing = try XCTUnwrap(f.pipeline.processingTask)
        f.pipeline.cancel()
        open.yield()
        open.finish()
        await processing.value
        await f.pipeline.finishPendingDelivery()
        XCTAssertEqual(f.probe.insertedTexts, [])
        XCTAssertEqual(try f.history.recent().map(\.finalText), ["meet at six with the whole team"])
    }

    func testReviewPrecedesAnyWriteThenPastesOnlyEditedTextWithoutReturn() async throws {
        let f = try SpeedFixture(speech: "Use user_service")
        defer { f.cleanUp() }
        f.setReview(true)
        XCTAssertTrue(ProfileStore(directory: f.directory).activeProfile.reviewBeforePasting)
        f.setActiveProfile(output: nil, sendsAutomatically: true)
        f.pipeline.reviewBeforePaste = { [probe = f.probe] review, samples in
            XCTAssertEqual(probe.insertedTexts, [])
            XCTAssertEqual(probe.returns, 0)
            XCTAssertEqual(review.items.first?.proposed, "user_service")
            XCTAssertEqual(samples.count, 16_000)
            return .paste("Use customer_service")
        }
        try await f.dictate()
        XCTAssertEqual(f.probe.insertedTexts, ["Use customer_service"])
        XCTAssertEqual(f.probe.returns, 0)
        let saved = try XCTUnwrap(f.history.recent().first)
        XCTAssertEqual(saved.finalText, "Use customer_service")
        XCTAssertEqual(saved.rawTranscript, "Use user_service")
        XCTAssertEqual(saved.submitted, false)
        XCTAssertTrue(saved.inserted)
    }

    func testOnlyARunThatCanOpenReviewAsksSpeechToScoreWords() async throws {
        let f = try SpeedFixture(speech: "Send it on Friday")
        defer { f.cleanUp() }
        // Review off: no extra scoring pass (Qwen3-ASR's costs about 160 ms).
        try await f.dictate()
        // Review on: a fresh cursor dictation asks for word confidence.
        f.setReview(true)
        try await f.dictate()
        // A retry never opens review, so it never pays for scoring.
        f.pipeline.retain(Array(repeating: 0.1, count: 16_000), context: .empty, target: nil, issue: "Retry")
        f.pipeline.retryRecording()
        try await waitUntil("retry finished") { !f.pipeline.isBusy && !f.pipeline.hasRecoverableRecording }
        let scored = await f.speech.scoredWords
        XCTAssertEqual(scored, [false, true, false])
    }

    func testFailedDraftSaveDoesNotClaimSuccessAndQuitRetriesExactlyOnce() async throws {
        let f = try SpeedFixture(speech: "Use user_service")
        defer { f.cleanUp() }
        f.setReview(true)
        f.settings.audioRetention = .week
        f.pipeline.reviewBeforePaste = { _, _ in .draft("My edited draft") }
        let blocker = f.directory.appendingPathComponent("Recordings")
        try Data("unwritable audio directory".utf8).write(to: blocker)
        var notices: [String] = []
        f.pipeline.onStateChange = { if case .notice(let text, _) = $0 { notices.append(text) } }
        try await f.dictate()
        XCTAssertTrue(f.pipeline.hasUnsavedDictations)
        XCTAssertNotNil(f.pipeline.historyStorageError)
        XCTAssertEqual(notices, ["History could not be saved. Unsaved dictations are kept only until you quit Glyvox."])
        XCTAssertEqual(f.pipeline.lastOutcome?.final, "My edited draft")
        await f.pipeline.finishDeliveryForQuit()
        XCTAssertTrue(f.pipeline.hasUnsavedDictations)
        XCTAssertEqual(try f.history.count(), 0)

        try FileManager.default.removeItem(at: blocker)
        await f.pipeline.finishDeliveryForQuit()
        await f.pipeline.finishDeliveryForQuit()
        XCTAssertFalse(f.pipeline.hasUnsavedDictations)
        XCTAssertNil(f.pipeline.historyStorageError)
        XCTAssertEqual(try f.history.recent().map(\.finalText), ["My edited draft"])
        XCTAssertEqual(f.probe.insertedTexts, [])
        XCTAssertEqual(f.probe.returns, 0)
    }

    /// AD-299: History that cannot be saved is said once, until it can be saved again. A text
    /// that is nowhere else is mentioned every time, and never as kept in History.
    func testHistoryThatCannotBeSavedIsSaidOnceAndNeverClaimsToHoldTheText() async throws {
        let f = try SpeedFixture(speech: "Message for the team")
        defer { f.cleanUp() }
        let file = f.directory.appendingPathComponent("notes.md")
        var breaksFile = false
        var notices: [String] = []
        f.pipeline.onStateChange = { [weak pipeline = f.pipeline] state in
            if state == .transcribing, breaksFile { try? FileManager.default.createDirectory(at: file, withIntermediateDirectories: true) }
            guard case .notice(let text, _) = state else { return }
            notices.append(text)
            XCTAssertEqual(pipeline?.reopensRecordingWindow, true, "The window already closed after the paste")
        }
        let unsaved = "History could not be saved. Unsaved dictations are kept only until you quit Glyvox."
        try f.history.refuseDictations(true)
        for _ in 0..<3 { try await f.dictate() }
        XCTAssertEqual(notices, [unsaved])
        XCTAssertEqual(f.probe.insertedTexts.count, 3)
        XCTAssertNil(f.pipeline.lastIssue, "Home shows the storage error in its own card")
        XCTAssertNotNil(f.pipeline.historyStorageError)

        breaksFile = true
        f.setActiveProfile(output: ProfileOutput(kind: .file, filePath: file.path), sendsAutomatically: false)
        for _ in 0..<2 {
            try? FileManager.default.removeItem(at: file)
            try await f.dictate()
            XCTAssertTrue(notices.last?.hasPrefix("The text could not be added to the file. This text could not be saved in History. Copy it from Home in Glyvox before you quit. ") == true, notices.last ?? "")
        }
        XCTAssertEqual(notices.count, 3)

        try f.history.refuseDictations(false)
        try FileManager.default.removeItem(at: file)
        try await f.dictate()
        XCTAssertTrue(notices.last?.hasPrefix("The text could not be added to the file. Your text is kept in History. ") == true, notices.last ?? "")
        let saved = try f.history.recent()
        XCTAssertEqual(saved.count, 6)
        XCTAssertFalse(saved.compactMap(\.error).contains { $0.contains("History") })

        breaksFile = false
        f.setActiveProfile(output: nil, sendsAutomatically: false)
        try f.history.refuseDictations(true)
        try await f.dictate()
        XCTAssertEqual(notices.last, unsaved, "Saving worked in between, so this is new")
        XCTAssertEqual(notices.count, 5)

        var report = DictationPipeline.DeliveryReport()
        report.notice = TextInserter.copiedNotice
        XCTAssertFalse(report.leftTextBehind, "The text is on the clipboard")
        report.notice = TextInserter.refusedPasteNotice
        XCTAssertTrue(report.leftTextBehind)
    }

    func testDraftAndUnavailableReviewerNeverWriteToClipboardOrTarget() async throws {
        for available in [false, true] {
            let f = try SpeedFixture(speech: "Use user_service")
            defer { f.cleanUp() }
            f.setReview(true)
            f.settings.audioRetention = .off
            f.setActiveProfile(output: nil, sendsAutomatically: true)
            let before = f.clipboard.changeCount
            if available { f.pipeline.reviewBeforePaste = { _, _ in .draft("My edits") } }
            var receipts: [Bool] = []
            f.pipeline.onStateChange = { [weak pipeline = f.pipeline] state in
                if case .notice(let message, _) = state, message.contains("Draft kept in History") {
                    receipts.append(pipeline?.hasUnsavedDictations == false)
                    XCTAssertEqual(pipeline?.reopensRecordingWindow, false, "Keeping the draft was the user's own choice")
                }
            }
            try await f.dictate()
            XCTAssertEqual(f.clipboard.changeCount, before)
            XCTAssertEqual(f.probe.insertedTexts, [])
            XCTAssertEqual(f.probe.returns, 0)
            let saved = try XCTUnwrap(f.history.recent().first)
            XCTAssertEqual(receipts, [true])
            XCTAssertEqual(saved.finalText, available ? "My edits" : "Use user_service")
            XCTAssertEqual(saved.outputSucceeded, false)
            XCTAssertFalse(saved.inserted)
        }
    }

    /// AD-190: review opens only for something to check. A dictation with
    /// nothing to check pastes at once; Copy Only output never opens it.
    func testReviewOpensOnlyForChecksAndLeavesCopyOnlyAlone() async throws {
        for (speech, copy, opens) in [("Ordinary text", false, false), ("Use user_service", true, false),
                                      ("Use user_service", false, true)] {
            let f = try SpeedFixture(speech: speech)
            defer { f.cleanUp() }
            XCTAssertFalse(f.profiles.activeProfile.reviewBeforePasting)
            f.setReview(true)
            if copy { f.setActiveProfile(output: .copy, sendsAutomatically: true) }
            var shown: [DictationReview] = []
            f.pipeline.reviewBeforePaste = { review, _ in
                if !opens { XCTFail("Unexpected review: \(speech)") }
                shown.append(review)
                return .paste(review.proposed)
            }
            try await f.dictate()
            XCTAssertEqual(f.probe.insertedTexts, copy ? [] : [speech])
            XCTAssertEqual(f.probe.returns, 0)
            XCTAssertEqual(shown.count, opens ? 1 : 0, speech)
            if copy { XCTAssertEqual(f.clipboard.string(forType: .string), speech) }
            if opens { XCTAssertFalse(try XCTUnwrap(shown.first).items.isEmpty) }
        }
    }


    func testCopyRecoveryNeverRepeatsDeliveryOrCopiesDeletedOrStaleText() async throws {
        let fixture = try SpeedFixture(speech: "Keep this draft")
        defer { fixture.cleanUp() }
        let pipeline = fixture.pipeline
        XCTAssertNil(pipeline.copyableDictationID)
        try await fixture.dictate()
        let first = try XCTUnwrap(pipeline.copyableDictationID)
        await pipeline.copyLastDictation(first)
        XCTAssertEqual(fixture.clipboard.string(forType: .string), "Keep this draft")
        XCTAssertEqual(fixture.probe.insertedTexts.count, 1)
        XCTAssertEqual(fixture.probe.returns, 0)
        XCTAssertEqual(try fixture.history.count(), 1)
        let oldID = try XCTUnwrap(fixture.history.recent().first?.id)
        fixture.clipboard.clearContents()
        try await fixture.dictate()
        let second = try XCTUnwrap(pipeline.copyableDictationID)
        await pipeline.copyLastDictation(first)
        XCTAssertNil(fixture.clipboard.string(forType: .string))
        pipeline.didDeleteDictation(oldID)
        XCTAssertEqual(pipeline.copyableDictationID, second)
        let currentID = try XCTUnwrap(fixture.history.recent().first?.id)
        try fixture.history.delete(id: currentID)
        pipeline.didDeleteDictation(currentID)
        XCTAssertNil(pipeline.copyableDictationID)
        await pipeline.copyLastDictation(second)
        XCTAssertNil(fixture.clipboard.string(forType: .string))
        try await fixture.dictate()
        let third = try XCTUnwrap(pipeline.copyableDictationID)
        pipeline.startRecording()
        XCTAssertNil(pipeline.copyableDictationID)
        pipeline.cancel()
        await pipeline.copyLastDictation(third)
        XCTAssertNil(fixture.clipboard.string(forType: .string))
    }

    /// Automatic send presses Return once after a confirmed paste; flagged words hold it
    /// and say why; Esc during the window keeps the paste and sends nothing.
    func testAutomaticSendPressesReturnOnceUnlessFlagsOrEscHoldIt() async throws {
        do {
            let fixture = try SpeedFixture(speech: "Summarize the meeting notes")
            defer { fixture.cleanUp() }
            fixture.setActiveProfile(output: nil, sendsAutomatically: true)
            try await fixture.dictate()
            XCTAssertEqual(fixture.probe.insertedTexts, ["Summarize the meeting notes"])
            XCTAssertEqual(fixture.probe.returns, 1)
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.sendRequest, SendRequest.auto.rawValue)
            XCTAssertEqual(record.submitted, true)
            XCTAssertEqual(record.flags, "[]")
            XCTAssertNotNil(fixture.pipeline.lastOutcome?.timings.stopToSubmitMs)
        }

        do {
            let fixture = try SpeedFixture(speech: "Restart user_service on port 8080")
            defer { fixture.cleanUp() }
            fixture.setActiveProfile(output: nil, sendsAutomatically: true)
            var states: [PipelineState] = []
            fixture.pipeline.onStateChange = { states.append($0) }
            try await fixture.dictate()
            XCTAssertEqual(fixture.probe.insertedTexts.count, 1, "The text is still pasted")
            XCTAssertEqual(fixture.probe.returns, 0)
            XCTAssertTrue(states.contains { if case .notice(let text, _) = $0 { return text.contains("user_service") }; return false })
            XCTAssertEqual(try fixture.history.recent().first?.submitted, false)
            XCTAssertFalse(fixture.pipeline.holdsRecordingWindow)
        }

        // Esc held since the recording, whose time is over while the text is being pasted (AD-384).
        for isHeld in [true, false] {
            let fixture = try SpeedFixture(speech: "Message for the team")
            defer { fixture.cleanUp() }
            let hold = SequenceGate<Void>(), paste = SequenceGate<Void>()
            defer { hold.answersAlways(()); paste.answersAlways(()) }
            fixture.setActiveProfile(output: nil, sendsAutomatically: true)
            fixture.pasting.value = { try? await paste.wait() }
            fixture.pipeline.cancelKeyIsDown = { isHeld }
            let sleep = fixture.pipeline.clock.sleep
            fixture.pipeline.clock.sleep = { seconds in
                if seconds == DictationPipeline.cancelHoldSeconds { try? await hold.wait() } else { await sleep(seconds) }
            }
            fixture.pipeline.startRecording()
            try await waitUntil("recording") { fixture.pipeline.isRecording }
            fixture.pipeline.pressCancelKey()
            fixture.pipeline.stopAndProcess()
            try await waitUntil("the text is being pasted") { paste.count == 1 }
            XCTAssertFalse(fixture.pipeline.isSendPending)
            hold.answer(.success(()))
            try await waitUntil("the hold is over") { fixture.pipeline.cancelHold == nil }
            paste.answer(.success(()))
            try await fixture.finished()
            XCTAssertEqual(fixture.probe.insertedTexts.count, 1, "The text stays pasted")
            XCTAssertEqual(fixture.probe.returns, isHeld ? 0 : 1)
            XCTAssertEqual(try fixture.history.recent().first?.submitted, !isHeld)
        }

        // Esc, a shortcut and a command do the same (AD-360).
        let cancels: [@MainActor (DictationPipeline) throws -> Void] = [
            { $0.cancelPendingSend() },
            { XCTAssertEqual(try $0.cancelFromAutomation(), .sendCancelled) },
            {
                let cancelled = try $0.cancelFromCommand()
                XCTAssertEqual(cancelled.result, .sendCancelled)
                XCTAssertTrue(cancelled.keepsText)
            },
        ]
        for cancel in cancels {
            let fixture = try SpeedFixture(speech: "Message for the team")
            defer { fixture.cleanUp() }
            fixture.setActiveProfile(output: nil, sendsAutomatically: true)
            fixture.pipeline.startRecording()
            try await waitUntil("recording") { fixture.pipeline.isRecording }
            fixture.pipeline.stopAndProcess()
            try await waitUntil("send pending") { fixture.pipeline.isSendPending }
            try cancel(fixture.pipeline)
            try await fixture.finished()
            XCTAssertEqual(fixture.probe.insertedTexts.count, 1, "The paste stays")
            XCTAssertEqual(fixture.probe.returns, 0, "Nothing is sent")
            XCTAssertEqual(try fixture.history.recent().first?.submitted, false)
        }
    }

    /// AD-360: an app the profile does not send in says so once until Glyvox quits, beside any
    /// other notice; known browsers, email and chat apps never do.
    func testAnAppWithoutAutomaticSendIsExplainedOnce() async throws {
        let fixture = try SpeedFixture(speech: "Message for the team")
        defer { fixture.cleanUp() }
        fixture.setActiveProfile(output: nil, sendsAutomatically: true)
        var notices: [String] = []
        fixture.pipeline.onStateChange = { if case .notice(let text, let attention) = $0 { notices.append(text); XCTAssertTrue(attention) } }
        func dictate(into app: String, confirmed: Bool = true) async throws -> [String] {
            notices = []
            fixture.app.value = app
            fixture.confirmsPaste.value = confirmed
            try await fixture.dictate()
            let saved = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(saved.sendRequest, SendRequest.auto.rawValue, app)
            XCTAssertEqual(saved.submitted, false, app)
            return notices
        }
        let unlisted = "Pasted, not sent.", unconfirmed = "Pasted, not sent: this app can't confirm the paste."
        for (app, confirmed, expected) in [("example.chat", true, [unlisted]), ("example.chat", true, []), ("example.other", true, [unlisted]),
                                           ("dev.warp.Warp-Stable", false, [unconfirmed]), ("dev.warp.Warp-Stable", false, []),
                                           ("com.apple.Safari", true, []), ("com.apple.mail", true, []), ("com.tdesktop.Telegram", true, []),
                                           ("example.chat", true, [])] as [(String, Bool, [String])] {
            let shown = try await dictate(into: app, confirmed: confirmed)
            XCTAssertEqual(shown, expected, app)
        }
        XCTAssertEqual(fixture.probe.insertedTexts.count, 9, "Every text is still pasted once")
        XCTAssertEqual(fixture.probe.returns, 0)
        fixture.app.value = "com.openai.codex"
        fixture.confirmsPaste.value = true
        try await fixture.dictate()
        XCTAssertEqual(fixture.probe.returns, 1)

        // Beside the reason the text is raw, never instead of it.
        let speech = "Please tell the team that the meeting moved"
        let offline = try SpeedFixture(speech: speech, refinement: ScriptedEditRefiner(failure: RefinerError.offline))
        defer { offline.cleanUp() }
        offline.setActiveProfile(output: nil, sendsAutomatically: true)
        offline.app.value = "example.chat"
        try await offline.dictate()
        guard case .notice(let text, _) = offline.pipeline.state else { return XCTFail("Both reasons must be shown") }
        XCTAssertEqual(text, "You’re offline; raw text inserted.\nPasted, not sent.")
    }

    /// AD-360: only the app's own rule for this profile allows Return there, captured when the
    /// recording starts. A family's rule, another profile's or switched-off rules do not.
    func testAnAppsOwnRuleAllowsAutomaticSend() async throws {
        let fixture = try SpeedFixture(speech: "Message for the team")
        defer { fixture.cleanUp() }
        fixture.setActiveProfile(output: nil, sendsAutomatically: true)
        let profiles = fixture.profiles, profile = profiles.activeProfileID
        let app = "com.google.Chrome.app.abcdef"
        fixture.app.value = app
        profiles.setChoosesProfileByApp(true)
        let rule = try XCTUnwrap(profiles.addAppRule(.app(bundleID: app), profileID: profile))
        try await fixture.dictate()
        XCTAssertEqual(fixture.probe.returns, 1)

        profiles.setChoosesProfileByApp(false)
        try await fixture.dictate()
        XCTAssertEqual(fixture.probe.returns, 1, "Rules are off")

        profiles.setChoosesProfileByApp(true)
        profiles.setProfile(RefinementProfile.verbatimID, forRule: rule.id)
        XCTAssertEqual(fixture.pipeline.recordingSnapshot(app: app, request: .init(profileID: profile)).speed.ownRuleApps, [],
                       "A shortcut's profile is not the one the app's rule chose")

        fixture.app.value = "com.apple.Notes"
        _ = profiles.addAppRule(.family(.document), profileID: profile)
        try await fixture.dictate()
        XCTAssertEqual(fixture.probe.returns, 1, "A family's rule names no app")

        fixture.app.value = "com.apple.mail"
        _ = profiles.addAppRule(.app(bundleID: "com.apple.mail"), profileID: profile)
        try await fixture.dictate()
        XCTAssertEqual(fixture.probe.returns, 1, "Never in email, whatever the rule")
        XCTAssertEqual(fixture.probe.insertedTexts.count, 4)
    }

    /// AD-298: speech lost while the microphone was silent is mentioned after the paste, in one
    /// notice with a stop at the limit, and such a text is never sent. A short hiccup is not.
    func testAGapInTheRecordingIsExplainedAndNeverSent() async throws {
        let gap = "The microphone cut out for about 2 seconds. Anything you said then wasn’t recorded."
        let unsent = "\nPasted, not sent."
        for (missed, limit, reviewed, expected) in [(2.0, false, false, gap + unsent), (0.3, false, false, nil), (2.0, true, false, gap + unsent),
                                                    (2.0, false, true, gap), (1.0, false, false, "The microphone cut out for about 1 second. Anything you said then wasn’t recorded." + unsent)] as [(Double, Bool, Bool, String?)] {
            let label = "missed \(missed), limit \(limit), reviewed \(reviewed)"
            let fixture = try SpeedFixture(speech: reviewed ? "Use user_service" : "Message with a hole")
            defer { fixture.cleanUp() }
            fixture.setActiveProfile(output: nil, sendsAutomatically: true)
            fixture.setReview(reviewed)
            fixture.pipeline.reviewBeforePaste = { review, _ in .paste(review.proposed) }
            fixture.recorder.missedSeconds = missed
            var notices: [String] = [], held: [Bool] = []
            fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] state in
                guard case .notice(let text, _) = state else { return }
                notices.append(text)
                XCTAssertEqual(pipeline?.reopensRecordingWindow, true, label)
            }
            fixture.pipeline.onOutputDelivered = { [weak pipeline = fixture.pipeline] in held.append(pipeline?.holdsRecordingWindow ?? false) }
            if limit {
                fixture.pipeline.recordingLimitSeconds = { _, _ in 1 }
                fixture.pipeline.startRecording()
                try await fixture.finished()
            } else { try await fixture.dictate() }
            let stop = limit ? RecordingLimitStop.service(name: fixture.settings.asr.displayName, seconds: 1).notice + "\n" : ""
            XCTAssertEqual(notices, expected.map { [stop + $0] } ?? [], label)
            XCTAssertEqual(fixture.probe.insertedTexts.count, 1, label)
            XCTAssertEqual(fixture.probe.returns, expected == nil ? 1 : 0, label)
            XCTAssertEqual(held.first, true, "The window stays for the reason or the send, \(label)")
            XCTAssertNil(fixture.pipeline.captureGap, "The reason is shown once, \(label)")
        }
    }

    /// AD-265: a recording that stops by itself is pasted, never sent, and says why once the
    /// text has arrived. Stopping it yourself changes nothing, even just before the limit.
    func testStopAtTheLimitPastesAndExplainsButNeverSends() async throws {
        for reviewed in [false, true] {
            let fixture = try SpeedFixture(speech: reviewed ? "Use user_service" : "Message that breaks off")
            defer { fixture.cleanUp() }
            fixture.setActiveProfile(output: nil, sendsAutomatically: true)
            fixture.setReview(reviewed)
            fixture.pipeline.reviewBeforePaste = { review, _ in .paste(review.proposed) }
            fixture.pipeline.recordingLimitSeconds = { _, _ in 1 }
            var limits: [TimeInterval?] = [], reasons: [String?] = [], held: [Bool] = []
            fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] state in
                guard let pipeline, state == .recording || state == .transcribing else { return }
                limits.append(pipeline.recordingLimit)
                reasons.append(pipeline.limitStopNotice)
            }
            fixture.pipeline.onOutputDelivered = { [weak pipeline = fixture.pipeline] in
                held.append(pipeline?.holdsRecordingWindow ?? false)
            }
            fixture.pipeline.startRecording()
            try await fixture.finished()
            let reason = RecordingLimitStop.service(name: fixture.settings.asr.displayName, seconds: 1).notice
            XCTAssertEqual(limits, [1, nil], "reviewed \(reviewed)")
            XCTAssertEqual(reasons, [nil, reason], "reviewed \(reviewed)")
            XCTAssertEqual(held, [true], "The window stays for the reason, reviewed \(reviewed)")
            XCTAssertEqual(fixture.probe.insertedTexts.count, 1)
            XCTAssertEqual(fixture.probe.returns, 0, "The speech may break off mid-sentence")
            XCTAssertEqual(try fixture.history.recent().first?.submitted, false)
            guard case .notice(let text, let attention) = fixture.pipeline.state else { return XCTFail("The stop must be explained") }
            XCTAssertEqual(text, reviewed ? reason : reason + "\nPasted, not sent.")
            XCTAssertTrue(attention)
            XCTAssertNil(fixture.pipeline.limitStopNotice, "The reason is shown once")
            XCTAssertFalse(fixture.pipeline.holdsRecordingWindow)
        }

        // Released first: the limit then falls inside the release grace.
        let fixture = try SpeedFixture(speech: "Message for the team")
        defer { fixture.cleanUp() }
        fixture.setActiveProfile(output: nil, sendsAutomatically: true)
        fixture.pipeline.keptAudioBudgetSeconds = 0.1
        fixture.pipeline.minimumRecordingWithinBudget = 0.05
        var reasons: [String?] = []
        fixture.pipeline.onStateChange = { [weak pipeline = fixture.pipeline] state in
            if state == .recording { pipeline?.stopAndProcess() }
            if state == .transcribing { reasons.append(pipeline?.limitStopNotice) }
        }
        fixture.pipeline.startRecording()
        try await fixture.finished()
        XCTAssertEqual(reasons, [nil])
        XCTAssertEqual(fixture.probe.returns, 1)
        XCTAssertEqual(fixture.pipeline.state, .idle)
    }

    /// AD-264, AD-265: offline at the limit, the notice says why it stopped, that the text is
    /// raw and that it was not sent. None of these hides another.
    func testStopAtTheLimitWhileOfflineKeepsEveryReason() async throws {
        let speech = "Please tell the team that the meeting moved"
        let fixture = try SpeedFixture(speech: speech, refinement: ScriptedEditRefiner(failure: RefinerError.offline))
        defer { fixture.cleanUp() }
        fixture.setActiveProfile(output: nil, sendsAutomatically: true)
        fixture.pipeline.recordingLimitSeconds = { _, _ in 1 }
        fixture.pipeline.startRecording()
        try await fixture.finished()
        XCTAssertEqual(fixture.probe.insertedTexts, [speech])
        XCTAssertEqual(fixture.probe.returns, 0)
        guard case .notice(let text, _) = fixture.pipeline.state else { return XCTFail("The stop must be explained") }
        let reason = RecordingLimitStop.service(name: fixture.settings.asr.displayName, seconds: 1).notice
        XCTAssertEqual(text, reason + "\nYou’re offline; raw text inserted.\nPasted, not sent.")
    }

    /// Kept recordings, the speech service and Settings each give their own reason.
    func testLimitStopNamesWhatSetTheLimit() throws {
        let fixture = try SpeedFixture(speech: "Unused")
        defer { fixture.cleanUp() }
        fixture.settings.maxRecordingSeconds = 300
        let groq = ASRConfig(kind: .groq)
        XCTAssertEqual(fixture.pipeline.limitStopReason(allowed: 300, limit: 300, asr: groq), RecordingLimitStop.setting(seconds: 300).notice)
        XCTAssertEqual(fixture.pipeline.limitStopReason(allowed: 120, limit: 120, asr: groq), RecordingLimitStop.service(name: "Groq", seconds: 120).notice)
        XCTAssertEqual(fixture.pipeline.limitStopReason(allowed: 90, limit: 300, asr: groq), fixture.pipeline.keptBudgetStopNotice(seconds: 90))
    }

    /// Shift during recording locks a send, but not while the feature is off or Shift
    /// is part of the shortcut.
    func testShiftLocksASendOnlyWhenEnabledAndNotPartOfTheShortcut() async throws {
        do {
            let fixture = try SpeedFixture(speech: "Thanks, see you tomorrow")
            defer { fixture.cleanUp() }
            fixture.settings.sendWithShift = true
            fixture.pipeline.startRecording()
            try await waitUntil("recording") { fixture.pipeline.isRecording }
            fixture.keyboard.value = Hotkey.maskShift
            try await waitUntil("Shift locks the send") { fixture.pipeline.sendLocked }
            fixture.keyboard.value = 0
            try await Task.sleep(for: .milliseconds(80))
            fixture.pipeline.stopAndProcess()
            try await fixture.finished()
            XCTAssertEqual(fixture.probe.returns, 1)
            XCTAssertEqual(try fixture.history.recent().first?.sendRequest, SendRequest.shift.rawValue)
        }

        let fixture = try SpeedFixture(speech: "Plain words")
        defer { fixture.cleanUp() }
        fixture.keyboard.value = 0
        fixture.pipeline.startRecording()
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        fixture.keyboard.value = Hotkey.maskShift
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(fixture.pipeline.sendLocked, "Feature off")
        fixture.pipeline.stopAndProcess()
        try await fixture.finished()

        fixture.settings.sendWithShift = true
        fixture.keyboard.value = 0
        fixture.pipeline.startRecording(RecordingRequest(triggerUsesShift: true))
        try await waitUntil("second recording") { fixture.pipeline.isRecording }
        fixture.keyboard.value = Hotkey.maskShift
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(fixture.pipeline.sendLocked, "Shift is part of the shortcut")
        fixture.pipeline.cancel()
        XCTAssertEqual(fixture.probe.returns, 0)
    }

    /// AD-360: `{app}` is the app in front when recording started, both before the microphone
    /// opens and when the text is added.
    func testAFileNamedAfterTheAppGetsItsName() async throws {
        let fixture = try SpeedFixture(speech: "Buy milk")
        defer { fixture.cleanUp() }
        fixture.pipeline.applicationName = { $0 == "com.openai.chat" ? "ChatGPT" : nil }
        fixture.setActiveProfile(output: ProfileOutput(kind: .file, filePath: fixture.directory.path + "/{app}/{app}.md"), sendsAutomatically: false)
        fixture.pipeline.startRecording()
        try await waitUntil("blocked") { fixture.probe.blocked == 1 }
        XCTAssertEqual(fixture.recorder.startCount, 0, "The app's folder does not exist")

        let folder = fixture.directory.appendingPathComponent("ChatGPT")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await fixture.dictate()
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("ChatGPT.md"), encoding: .utf8), "Buy milk\n")
    }

    /// AD-360: text that was not added and text that may have been are told apart, in the notice and in History.
    func testAFileThatStaysBusySaysWhetherTheTextMayBeThere() async throws {
        let fixture = try SpeedFixture(speech: "Buy milk")
        defer { fixture.cleanUp() }
        let file = fixture.directory.appendingPathComponent("today.md")
        fixture.setActiveProfile(output: ProfileOutput(kind: .file, filePath: file.path), sendsAutomatically: false)
        let kept = "Your text is kept in History."
        for (failure, mayHaveText, summary, reason) in [
            (.busy, false, "The text could not be added to the file.", "The file was busy, for example syncing or in use by another app."),
            (.uncertain, true, "The text may already be in the file, in full or in part.", "Check the file before you add the text again."),
        ] as [(FileAppendDelivery.Failure, Bool, String, String)] {
            fixture.fileFailure.value = failure
            try await fixture.dictate()
            guard case .notice(let text, _) = fixture.pipeline.state else { return XCTFail("The failure must be explained") }
            XCTAssertEqual(text, "\(summary) \(kept) \(reason)")
            let saved = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(saved.error, "\(summary) \(reason)")
            XCTAssertEqual(saved.deliveryStatus, .notDelivered)
            // A command tells its caller too, so nobody adds the text a second time (AD-359).
            XCTAssertEqual(fixture.pipeline.lastOutcome?.fileMayHaveText, mayHaveText)
            XCTAssertEqual(fixture.pipeline.lastOutcome?.deliveryIssue, saved.error)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    /// A copy-only profile copies without pasting, a file profile appends and a missing
    /// folder blocks recording, and a profile shortcut uses its own profile.
    func testProfileOutputsCopyOrAppendAndProfileShortcutsUseTheirProfile() async throws {
        do {
            let fixture = try SpeedFixture(speech: "Remember to call Alex")
            defer { fixture.cleanUp() }
            fixture.setActiveProfile(output: .copy, sendsAutomatically: true)
            try await fixture.dictate()
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
            XCTAssertEqual(fixture.clipboard.string(forType: .string), "Remember to call Alex")
            XCTAssertEqual(fixture.probe.returns, 0, "Copy never sends")
            let record = try XCTUnwrap(fixture.history.recent().first)
            XCTAssertEqual(record.outputDestination, DictationRecord.copyDestination)
            XCTAssertEqual(record.deliveryStatus, .delivered)
        }

        do {
            let fixture = try SpeedFixture(speech: "Buy milk")
            defer { fixture.cleanUp() }
            let file = fixture.directory.appendingPathComponent("today.md")
            fixture.setActiveProfile(output: ProfileOutput(kind: .file, filePath: file.path), sendsAutomatically: false)
            try await fixture.dictate()
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "Buy milk\n")
            XCTAssertEqual(try fixture.history.recent().first?.outputDestination, DictationRecord.fileDestination)

            fixture.setActiveProfile(output: ProfileOutput(kind: .file, filePath: fixture.directory.appendingPathComponent("no/x.md").path),
                                     sendsAutomatically: false)
            let starts = fixture.recorder.startCount
            fixture.pipeline.startRecording()
            try await waitUntil("blocked") { fixture.probe.blocked > 0 }
            XCTAssertEqual(fixture.recorder.startCount, starts, "The microphone never opens")
        }

        let fixture = try SpeedFixture(speech: "Note for later")
        defer { fixture.cleanUp() }
        var notes = fixture.profiles.addNew()
        notes.output = .copy
        fixture.profiles.update(notes)
        fixture.pipeline.startRecording(RecordingRequest(profileID: notes.id))
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        fixture.pipeline.stopAndProcess()
        try await fixture.finished()
        XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
        XCTAssertEqual(fixture.clipboard.string(forType: .string), "Note for later")
        XCTAssertEqual(try fixture.history.recent().first?.mode, notes.name)

        fixture.profiles.remove(id: notes.id)
        fixture.pipeline.startRecording(RecordingRequest(profileID: notes.id))
        try await waitUntil("deleted profile blocks") { fixture.probe.blocked > 0 }
    }

    /// Edit without a selection never opens the microphone; with one it rewrites the
    /// selection at the cursor without sending or flagging.
    func testEditRefusesWithoutSelectionAndRewritesItWithoutSendingOrFlagging() async throws {
        do {
            let fixture = try SpeedFixture(speech: "Make it formal", refiner: true)
            defer { fixture.cleanUp() }
            fixture.context.value = AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: nil, processID: 101)
            var failures: [String] = []
            fixture.pipeline.onStateChange = { if case .failed(let message) = $0 { failures.append(message) } }
            fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
            try await waitUntil("refused") { !failures.isEmpty }
            XCTAssertEqual(fixture.recorder.startCount, 0)
        }

        let fixture = try SpeedFixture(speech: "Make it formal", refiner: true)
        defer { fixture.cleanUp() }
        fixture.setActiveProfile(output: .copy, sendsAutomatically: true)
        fixture.setReview(true)
        fixture.pipeline.reviewBeforePaste = { _, _ in XCTFail("Edits never open review"); return .draft("") }
        fixture.context.value = AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: "hey whats up", processID: 101)
        fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        XCTAssertEqual(fixture.pipeline.recordingBadge, DictationPipeline.editBadge(characters: 12))
        fixture.pipeline.stopAndProcess()
        try await fixture.finished()
        XCTAssertEqual(fixture.probe.insertedTexts, ["EDITED: hey whats up"], "Edits always replace the selection at the cursor")
        XCTAssertEqual(fixture.probe.returns, 0)
        XCTAssertNil(try fixture.history.recent().first?.flags)
    }

    /// AD-470: one sentence about a long selection may be all that was asked for, so an edit is always sent.
    func testAnEditOfALongSelectionIsSentHoweverSlowCleanupIs() async throws {
        let fixture = try SpeedFixture(speech: "Make it one sentence", refiner: true)
        defer { fixture.cleanUp() }
        fixture.settings.llm = LLMConfig(kind: .appleIntelligence)
        for ms in [1_000, 20_000, 20_000, 20_000] {
            let text = String(repeating: "字", count: ms == 1_000 ? 30 : 400)
            try fixture.history.save(DictationRecord(createdAt: Date(timeIntervalSinceNow: -60), mode: "Clean", family: "general", rawTranscript: text, refinedText: text,
                                                     finalText: text, asrEngine: "fixture", llmEngine: AppleIntelligenceRefiner.engineID,
                                                     audioSeconds: 1, asrMs: 1, llmMs: ms, inserted: true))
        }
        fixture.context.value = AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: String(repeating: "會", count: 3_000), processID: 101)
        fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        fixture.pipeline.stopAndProcess()
        try await fixture.finished()
        XCTAssertNil(fixture.pipeline.lastIssue)
        XCTAssertEqual(fixture.probe.insertedTexts.count, 1)
        XCTAssertNil(try fixture.history.recent().first?.error)
    }

    /// AD-361: an edit sent refinement the name and kind of the app with Read app context off. Only the
    /// selection goes out then, also when a kept recording is retried; History still names the app.
    func testAnEditSendsRefinementOnlyTheSelectionUnlessContextIsOn() async throws {
        let selected = AppContext(bundleId: "com.apple.mail", appName: "Mail", windowTitle: "Offer for Alex",
                                  selectedText: "hey whats up", processID: 101)
        for (readsContext, retried) in [(false, false), (false, true), (true, false)] {
            let label = "context=\(readsContext) retried=\(retried)"
            let requests = Locked<[RefineRequest]>([])
            let fixture = try SpeedFixture(speech: "Make it formal", refinement: ScriptedEditRefiner(answer: "Dear Alex, hello.", requests: requests))
            defer { fixture.cleanUp() }
            fixture.settings.useAppContext = readsContext
            // Names in earlier dictations are context too.
            try fixture.history.save(DictationRecord(createdAt: Date(timeIntervalSinceNow: -60), appBundleId: "com.apple.mail", appName: "Mail",
                                                     mode: "Clean", family: "email", rawTranscript: "Ask GlyphBase", refinedText: "Ask GlyphBase",
                                                     finalText: "Ask GlyphBase", asrEngine: "fixture", audioSeconds: 1, asrMs: 1, llmMs: 0,
                                                     inserted: true, outputDestination: "cursor", outputSucceeded: true))
            fixture.context.value = selected
            if retried { fixture.speech.failure.value = TranscriberError.http(status: 500, body: "") }
            fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
            try await waitUntil("recording") { fixture.pipeline.isRecording }
            fixture.pipeline.stopAndProcess()
            if retried {
                try await waitUntil("the recording is kept") { !fixture.pipeline.isBusy && fixture.pipeline.recoveries.count == 1 }
                fixture.speech.failure.value = nil
                fixture.pipeline.retryRecording()
            }
            try await waitUntil("refinement is asked") { !requests.value.isEmpty }
            try await fixture.finished()
            let request = try XCTUnwrap(requests.value.last, label)
            let message = PromptBuilder.userMessage(for: request)
            XCTAssertTrue(message.contains("<selected_text>\nhey whats up\n</selected_text>"), label)
            for detail in ["app: Mail", "destination: email", "window: Offer for Alex", "GlyphBase"] {
                XCTAssertEqual(message.contains(detail), readsContext, "\(label): \(detail)")
            }
            XCTAssertEqual(request.family, readsContext ? .email : .general, label)
            if !readsContext {
                XCTAssertTrue(message.hasPrefix("<context>\ndestination: general\n</context>\n\n<selected_text>"), message)
                XCTAssertFalse(PromptBuilder.systemPrompt(for: request).contains("Mail"), label)
            }
            let record = try XCTUnwrap(fixture.history.recent().first, label)
            // The fixture's paste destination is ChatGPT, which names the app without the opt-in.
            XCTAssertEqual(record.appBundleId, readsContext ? "com.apple.mail" : "com.openai.chat", label)
        }
    }

    /// Ways refinement ends without a usable answer (AD-261).
    private static let unusableRefinements: [(name: String, refiner: ScriptedEditRefiner, failure: RefinementFailure)] = [
        ("timeout", ScriptedEditRefiner(answer: nil), .timeout),
        ("limit", ScriptedEditRefiner(failure: RefinerError.http(status: 429, body: "")), .limit),
        ("server error", ScriptedEditRefiner(failure: RefinerError.http(status: 500, body: "internal-detail")), .other),
        ("offline", ScriptedEditRefiner(failure: URLError(.notConnectedToInternet)), .offline),
        ("missing model", ScriptedEditRefiner(failure: RefinerError.modelUnavailable("retired")), .model),
        ("retired model", ScriptedEditRefiner(failure: RefinerError.modelRetired("GPT-4o")), .retired),
        ("no Codex default", ScriptedEditRefiner(failure: RefinerError.codexDefaultUnknown), .codexDefault),
        ("rejected", ScriptedEditRefiner(answer: "<think>The user wants a formal tone."), .unusable),
    ]

    func testEachRefinementFailureHasItsOwnSentence() {
        let expected: [(any Error, RefinementFailure)] = [
            (RefinerError.timeout, .timeout), (URLError(.timedOut), .timeout),
            (RefinerError.http(status: 429, body: ""), .limit), (RefinerError.http(status: 402, body: ""), .limit),
            (RefinerError.http(status: 401, body: ""), .key), (RefinerError.http(status: 403, body: ""), .key),
            (EngineSetupIssue.refinementKeyMissing.error, .key), (RefinerError.http(status: 0, body: ""), .other),
            (RefinerError.invalidResponse, .unusable), (RefinerError.incompleteOutput, .unusable), (RefinerError.emptyOutput, .unusable),
            (RefinerError.offline, .offline), (URLError(.notConnectedToInternet), .offline),
            (URLError(.cannotFindHost), .unreachable), (URLError(.cannotConnectToHost), .unreachable),
            (URLError(.networkConnectionLost), .unreachable), (URLError(.secureConnectionFailed), .unreachable),
            (URLError(.badURL), .other), (CocoaError(.fileNoSuchFile), .other),
        ]
        for (error, failure) in expected { XCTAssertEqual(RefinementFailure(error), failure, "\(error)") }
        for error in [RefinerError.modelNotChosen, .modelUnavailable("old")] { XCTAssertEqual(RefinementFailure(error), .model, "\(error)") }
        XCTAssertEqual(RefinementFailure(RefinerError.codexDefaultUnknown), .codexDefault)
        XCTAssertEqual(RefinementFailure(RefinerError.tooLong), .tooLong)
        XCTAssertEqual(DictationPipeline.unchangedSelectionNotice(.timeout),
                       "Selected text unchanged. Refinement took too long. Select less text, or raise Timeout in Models.")
        // Words about a selection are always sent (AD-470).
        let notices = RefinementFailure.allCases.filter { $0 != .tooLong }.map(DictationPipeline.unchangedSelectionNotice) + [DictationPipeline.unchangedSelectionNotice(nil)]
        XCTAssertEqual(Set(notices).count, notices.count)
        XCTAssertTrue(notices.allSatisfy { !$0.contains("⌘V") })
    }

    /// AD-261: a failed edit pasted the spoken instruction over the selected text.
    func testAFailedEditLeavesTheSelectionAndTheClipboardAlone() async throws {
        for (name, refiner, failure) in Self.unusableRefinements {
            for retried in [false, true] {
                let label = "\(name) retried=\(retried)"
                let fixture = try SpeedFixture(speech: "Make it formal", refinement: refiner)
                defer { fixture.cleanUp() }
                if name == "timeout" { fixture.settings.llm.timeoutSeconds = 0.2 }
                fixture.clipboard.clearContents()
                fixture.clipboard.setString("Before", forType: .string)
                let selection = AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: "hey whats up", processID: 101)
                if retried {
                    fixture.pipeline.retain(Array(repeating: 0.125, count: 16_000), context: selection, target: nil,
                                            request: RecordingRequest(intent: .editSelection), issue: "Speech failed")
                    fixture.pipeline.retryRecording()
                } else {
                    fixture.context.value = selection
                    fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
                    try await waitUntil("recording") { fixture.pipeline.isRecording }
                    fixture.pipeline.stopAndProcess()
                }
                try await fixture.finished()
                XCTAssertTrue(fixture.probe.insertedTexts.isEmpty, "\(label): the instruction must never replace the selection")
                XCTAssertEqual(fixture.clipboard.string(forType: .string), "Before", label)
                XCTAssertEqual(fixture.probe.returns, 0, label)
                XCTAssertEqual(fixture.pipeline.lastIssue, DictationPipeline.unchangedSelectionNotice(failure), label)
                let record = try XCTUnwrap(fixture.history.recent().first, label)
                XCTAssertEqual(record.finalText, "Make it formal", "\(label): the instruction stays in History")
                XCTAssertEqual(record.deliveryStatus, .notDelivered, label)
                XCTAssertNotNil(record.error, "\(label): History keeps the provider's own message")
                if failure == .other { XCTAssertEqual(record.error?.contains("internal-detail"), true, label) }
                XCTAssertFalse(fixture.pipeline.hasRecoverableRecording, label)
            }
        }
    }

    /// The paths that never ask a provider count as well: here refinement was turned off before a retry.
    func testAnEditWithoutRefinementLeavesTheSelectionAlone() async throws {
        let fixture = try SpeedFixture(speech: "Make it formal", refiner: true)
        defer { fixture.cleanUp() }
        fixture.clipboard.clearContents()
        fixture.clipboard.setString("Before", forType: .string)
        fixture.pipeline.retain(Array(repeating: 0.125, count: 16_000), context: AppContext(selectedText: "hey whats up"), target: nil,
                                request: RecordingRequest(intent: .editSelection), issue: "Speech failed")
        fixture.settings.llm = LLMConfig(kind: .none)
        fixture.pipeline.retryRecording()
        try await fixture.finished()
        XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
        XCTAssertEqual(fixture.clipboard.string(forType: .string), "Before")
        XCTAssertEqual(fixture.pipeline.lastIssue, DictationPipeline.unchangedSelectionNotice(nil))
        XCTAssertEqual(try fixture.history.recent().first?.deliveryStatus, .notDelivered)
        XCTAssertEqual(try fixture.history.recent().first?.error, DictationPipeline.unchangedSelectionNotice(nil))
    }

    /// With Read app context on, a dictation over selected text may be an instruction or a
    /// replacement. When refinement fails nobody can tell, so the text is copied.
    func testAFailedDictationOverASelectionIsCopiedInsteadOfPasted() async throws {
        for (name, refiner, _) in Self.unusableRefinements {
            let fixture = try SpeedFixture(speech: "Please make this more formal", refinement: refiner)
            defer { fixture.cleanUp() }
            if name == "timeout" { fixture.settings.llm.timeoutSeconds = 0.2 }
            fixture.settings.useAppContext = true
            // Review must not offer to paste over the selection either.
            fixture.setReview(true)
            fixture.pipeline.reviewBeforePaste = { _, _ in XCTFail("\(name): review opened"); return .draft("") }
            fixture.context.value = AppContext(bundleId: "com.openai.chat", appName: "ChatGPT", selectedText: "hey whats up", processID: 101)
            try await fixture.dictate()
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty, name)
            XCTAssertEqual(fixture.clipboard.string(forType: .string), "Please make this more formal", name)
            XCTAssertEqual(fixture.pipeline.lastIssue, "Selected text unchanged. Refinement failed, so your words were copied.", name)
            let record = try XCTUnwrap(fixture.history.recent().first, name)
            XCTAssertEqual(record.deliveryStatus, .notDelivered, name)
            XCTAssertNotNil(record.error, "\(name): History keeps the reason")
        }
    }

    /// AD-297: with the recording window set to None, a text that was to be pasted and was not is
    /// still explained. Copying what the user asked to have copied stays quiet.
    func testOnlyAMissedPasteIsShownWhenTheRecordingWindowIsNone() async throws {
        let failing = ScriptedEditRefiner(failure: RefinerError.http(status: 500, body: "")), working = ScriptedEditRefiner(answer: "Hello.")
        let selection = "hey whats up", long = String(repeating: "a", count: AppContext.maximumSelectionCharacters + 1)
        let cases: [(name: String, refiner: ScriptedEditRefiner, selected: String?, edits: Bool, cutShort: Bool, output: ProfileOutput?, shown: Bool)] = [
            ("refinement failed", failing, selection, false, false, nil, true), ("too long", working, long, false, false, nil, true),
            ("cut short", working, selection, true, true, nil, true), ("edit failed", failing, selection, true, false, nil, true),
            ("copy only", working, nil, false, false, ProfileOutput(kind: .copy), false),
        ]
        for item in cases {
            let fixture = try SpeedFixture(speech: "Please make this more formal", refinement: item.refiner)
            defer { fixture.cleanUp() }
            fixture.settings.useAppContext = true
            fixture.context.value = AppContext(bundleId: "com.openai.chat", appName: "ChatGPT", selectedText: item.selected, processID: 101)
            if let output = item.output { fixture.setActiveProfile(output: output, sendsAutomatically: false) }
            var shown: [Bool] = []
            fixture.pipeline.onStateChange = { if case .notice(_, let shows) = $0 { shown.append(shows) } }
            if item.cutShort {
                fixture.pipeline.retain(Array(repeating: 0.125, count: 16_000), context: fixture.context.value, target: nil,
                                        request: RecordingRequest(intent: .editSelection), issue: "Speech failed", isCutShort: true)
                fixture.pipeline.retryRecording()
                try await fixture.finished()
            } else if item.edits {
                fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
                try await waitUntil("recording") { fixture.pipeline.isRecording }
                fixture.pipeline.stopAndProcess()
                try await fixture.finished()
            } else { try await fixture.dictate() }
            XCTAssertEqual(shown, [item.shown], item.name)
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty, item.name)
            if !item.shown {
                XCTAssertNil(try fixture.history.recent().first?.error, item.name)
                await fixture.pipeline.copyLastDictation(try XCTUnwrap(fixture.pipeline.copyableDictationID))
                XCTAssertEqual(shown, [false, false], "Copy Last Dictation")
            }
        }
    }

    /// The text is still selected when words are copied instead of pasted, so following a "press
    /// ⌘V" would replace it after all. No language may ask for it.
    func testCopyingOverASelectionNeverAsksToPasteInAnyLanguage() throws {
        let languages = Bundle.module.localizations.filter { $0 != "Base" }
        XCTAssertGreaterThanOrEqual(languages.count, 5)
        for language in languages {
            let path = try XCTUnwrap(Bundle.module.path(forResource: language, ofType: "lproj"), language)
            let strings = try XCTUnwrap(Bundle(path: path), language)
            func text(_ key: String) -> String { strings.localizedString(forKey: key, value: key, table: nil) }
            for key in ["Selected text unchanged. Refinement failed, so your words were copied.", "Dictation copied"] {
                XCTAssertFalse(text(key).contains("⌘"), "\(language): \(text(key))")
            }
            // The ordinary notice does ask, so this check can tell the two apart.
            XCTAssertTrue(text("Dictation copied. Press ⌘V to paste.").contains("⌘V"), language)
        }
        XCTAssertEqual(TextInserter.unconfirmedNotice, "Dictation copied")
    }

    /// Ordinary dictation keeps its promise: a refinement failure still inserts the raw text. So
    /// does a selection with refinement off, where the words only ever replace it.
    func testAFailedDictationWithoutASelectionStillInsertsTheRawText() async throws {
        let speech = "Please send the report on Friday"
        for (name, refiner, _) in Self.unusableRefinements {
            for readsContext in [false, true] {
                let fixture = try SpeedFixture(speech: speech, refinement: refiner)
                defer { fixture.cleanUp() }
                if name == "timeout" { fixture.settings.llm.timeoutSeconds = 0.2 }
                fixture.settings.useAppContext = readsContext
                fixture.context.value = AppContext(bundleId: "com.openai.chat", appName: "ChatGPT", selectedText: readsContext ? nil : "never read",
                                                   processID: 101)
                try await fixture.dictate()
                XCTAssertEqual(fixture.probe.insertedTexts, [speech], "\(name) context=\(readsContext)")
                XCTAssertEqual(try fixture.history.recent().first?.deliveryStatus, .delivered, name)
            }
        }
        let fixture = try SpeedFixture(speech: speech)
        defer { fixture.cleanUp() }
        fixture.settings.useAppContext = true
        fixture.context.value = AppContext(bundleId: "com.openai.chat", appName: "ChatGPT", selectedText: "hey whats up", processID: 101)
        try await fixture.dictate()
        XCTAssertEqual(fixture.probe.insertedTexts, [speech])
    }

    /// AD-277: an instruction that broke off at the limit replaced the selected text with an
    /// answer to half of it. The answer is copied, also when a kept recording is retried later.
    func testAnInstructionThatWasCutShortNeverReplacesTheSelection() async throws {
        for (isEdit, retried) in [(true, false), (false, false), (true, true)] {
            let label = "edit=\(isEdit) retried=\(retried)"
            let fixture = try SpeedFixture(speech: "Translate this to Spanish but keep the", refinement: ScriptedEditRefiner(answer: "Hola, equipo."))
            defer { fixture.cleanUp() }
            fixture.settings.useAppContext = !isEdit
            fixture.context.value = AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: "Hello, team.", processID: 101)
            let request = RecordingRequest(intent: isEdit ? .editSelection : .dictate)
            if retried {
                fixture.pipeline.retain(Array(repeating: 0.125, count: 16_000), context: fixture.context.value, target: nil,
                                        request: request, issue: "Speech failed", isCutShort: true)
                fixture.pipeline.retryRecording()
            } else {
                fixture.pipeline.recordingLimitSeconds = { _, _ in 1 }
                fixture.pipeline.startRecording(request)
            }
            try await fixture.finished()
            XCTAssertTrue(fixture.probe.insertedTexts.isEmpty, label)
            XCTAssertEqual(fixture.clipboard.string(forType: .string), "Hola, equipo.", label)
            let notice = DictationPipeline.cutShortCopiedNotice
            let reason = RecordingLimitStop.service(name: fixture.settings.asr.displayName, seconds: 1).notice
            XCTAssertEqual(fixture.pipeline.lastIssue, retried ? notice : reason + "\nSelected text unchanged. The result was copied.", label)
            let record = try XCTUnwrap(fixture.history.recent().first, label)
            XCTAssertEqual(record.finalText, "Hola, equipo.", label)
            XCTAssertEqual(record.deliveryStatus, .notDelivered, label)
            XCTAssertEqual(record.error, notice, "\(label): History says why")
        }
    }

    /// Even a cut-short recording is discarded when a retry returns no words.
    func testWordlessRetryReleasesACutShortRecording() async throws {
        let fixture = try SpeedFixture(speech: "")
        defer { fixture.cleanUp() }
        fixture.pipeline.retain(Array(repeating: 0.125, count: 16_000), context: .empty, target: nil, issue: "Stopped", isCutShort: true)
        fixture.pipeline.retryRecording()
        try await waitUntil("The retry finds no words") { !fixture.pipeline.isBusy && fixture.pipeline.recoveries.last?.info.issue != "Stopped" }
        XCTAssertTrue(fixture.pipeline.recoveries.isEmpty)
        XCTAssertEqual(fixture.pipeline.lastIssue, "No speech was recognized.")
    }

    /// AD-261: a request carries the first 4,000 characters, but the answer replaced the whole selection.
    func testAnEditPastTheLimitNeverReplacesTheSelection() async throws {
        let limit = AppContext.maximumSelectionCharacters
        for character in ["a", "字", "🙂"] {
            func context(_ count: Int) -> AppContext {
                AppContext(bundleId: "com.apple.TextEdit", appName: "TextEdit", selectedText: String(repeating: character, count: count), processID: 101)
            }
            do {
                let fixture = try SpeedFixture(speech: "Make it formal", refinement: ScriptedEditRefiner(answer: "Dear team, hello."))
                defer { fixture.cleanUp() }
                fixture.context.value = context(limit)
                fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
                try await waitUntil("recording") { fixture.pipeline.isRecording }
                fixture.pipeline.stopAndProcess()
                try await fixture.finished()
                XCTAssertEqual(fixture.probe.insertedTexts, ["Dear team, hello."], "\(character): the limit itself is allowed")
            }
            do {
                let fixture = try SpeedFixture(speech: "Make it formal", refinement: ScriptedEditRefiner(answer: "Dear team, hello."))
                defer { fixture.cleanUp() }
                fixture.context.value = context(limit + 1)
                var failures: [String] = []
                fixture.pipeline.onStateChange = { if case .failed(let message) = $0 { failures.append(message) } }
                fixture.pipeline.startRecording(RecordingRequest(intent: .editSelection))
                try await waitUntil("refused") { !failures.isEmpty }
                XCTAssertEqual(failures, [DictationPipeline.selectionLimitNotice], character)
                XCTAssertEqual(fixture.recorder.startCount, 0, "\(character): the microphone never opens")
            }
        }
        // A retry has no such check before it, and here the edit itself succeeds.
        let fixture = try SpeedFixture(speech: "Make it formal", refinement: ScriptedEditRefiner(answer: "Dear team, hello."))
        defer { fixture.cleanUp() }
        fixture.clipboard.clearContents()
        fixture.clipboard.setString("Before", forType: .string)
        var selection = AppContext()
        selection.setSelection(String(repeating: "a", count: limit + 1))
        fixture.pipeline.retain(Array(repeating: 0.125, count: 16_000), context: selection, target: nil,
                                request: RecordingRequest(intent: .editSelection), issue: "Speech failed")
        fixture.pipeline.retryRecording()
        try await fixture.finished()
        XCTAssertTrue(fixture.probe.insertedTexts.isEmpty)
        XCTAssertEqual(fixture.clipboard.string(forType: .string), "Before")
        XCTAssertEqual(fixture.pipeline.lastIssue, DictationPipeline.selectionLimitNotice)
        XCTAssertEqual(try fixture.history.recent().first?.deliveryStatus, .notDelivered)
    }

    /// The same with Read app context on: only the spoken words are refined, the result is
    /// copied, and the notice does not ask for ⌘V, which would replace the selection after all.
    func testADictationOverASelectionPastTheLimitIsCopiedWhetherOrNotRefinementWorks() async throws {
        let limit = AppContext.maximumSelectionCharacters, speech = "Please make this more formal"
        func run(_ count: Int, _ refiner: ScriptedEditRefiner?, speech: String = "Please make this more formal") async throws
            -> (inserted: [String], copied: String?, issue: String?, record: DictationRecord?) {
            let fixture = try SpeedFixture(speech: speech, refinement: refiner)
            defer { fixture.cleanUp() }
            fixture.settings.useAppContext = true
            fixture.clipboard.clearContents()
            fixture.context.value = AppContext(bundleId: "com.openai.chat", appName: "ChatGPT",
                                               selectedText: String(repeating: "字", count: count), processID: 101)
            try await fixture.dictate()
            return (fixture.probe.insertedTexts, fixture.clipboard.string(forType: .string), fixture.pipeline.lastIssue, try fixture.history.recent().first)
        }
        let cleaned = ScriptedEditRefiner(answer: speech + "."), failure = ScriptedEditRefiner(failure: RefinerError.emptyOutput)
        for (refiner, text) in [(cleaned, speech + "."), (failure, speech)] {
            let outcome = try await run(limit + 1, refiner)
            XCTAssertTrue(outcome.inserted.isEmpty, text)
            XCTAssertEqual(outcome.copied, text)
            XCTAssertEqual(outcome.issue, DictationPipeline.longSelectionCopiedNotice, text)
            XCTAssertEqual(outcome.issue?.contains("⌘V"), false, text)
            XCTAssertEqual(outcome.record?.deliveryStatus, .notDelivered, text)
            XCTAssertEqual(outcome.record?.error?.contains(DictationPipeline.longSelectionCopiedNotice), true, text)
            XCTAssertEqual(outcome.record?.error?.contains(DictationPipeline.selectionLimitNotice), false, "\(text): that one asks for a shorter selection")
        }
        // None of a longer selection is sent. One word is refined and copied too: skipping
        // refinement for a short utterance would paste it over the selection.
        for spoken in [speech, "Formal"] {
            let requests = Locked<[RefineRequest]>([])
            let outcome = try await run(limit + 1, ScriptedEditRefiner(answer: spoken + ".", requests: requests), speech: spoken)
            XCTAssertTrue(outcome.inserted.isEmpty, spoken)
            XCTAssertEqual(outcome.copied, spoken + ".")
            XCTAssertEqual(requests.value.count, 1, spoken)
            let request = try XCTUnwrap(requests.value.first, spoken)
            XCTAssertFalse(request.context.hasSelection, spoken)
            XCTAssertEqual(request.context.appName, "ChatGPT", "The rest of the context stays")
            XCTAssertFalse(PromptBuilder.userMessage(for: request).contains("字"), spoken)
        }
        // The words are then an ordinary dictation, so an answer in another language is refused.
        let translated = try await run(limit + 1, ScriptedEditRefiner(answer: "請把這封信改得正式一點，謝謝你"))
        XCTAssertTrue(translated.inserted.isEmpty)
        XCTAssertEqual(translated.copied, speech)
        let whole = Locked<[RefineRequest]>([])
        let atLimit = try await run(limit, ScriptedEditRefiner(answer: "Dear team, hello.", requests: whole))
        XCTAssertEqual(atLimit.inserted, ["Dear team, hello."])
        XCTAssertEqual(whole.value.first?.context.selectedText?.count, limit)
        // Without refinement nothing was cut: the words replace the selection as typing would.
        let typed = try await run(limit + 1, nil)
        XCTAssertEqual(typed.inserted, [speech])
    }

    func testDeliveryCountsWithoutReasonsStillDecode() throws {
        let json = #"{"delivered":4,"sentUnverified":1,"notDelivered":2}"#
        let counts = try JSONDecoder().decode(SpeedMetricsSnapshot.DeliveryCounts.self, from: Data(json.utf8))
        XCTAssertEqual(counts, .init(delivered: 4, sentUnverified: 1, notDelivered: 2))
        XCTAssertTrue(counts.reasons.isEmpty)
    }

    func testIgnoredPressesAreCountedWhileProcessing() async throws {
        let fixture = try SpeedFixture(speech: "Counting words", speechDelay: 0.4)
        defer { fixture.cleanUp() }
        fixture.pipeline.startRecording()
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        fixture.pipeline.stopAndProcess()
        try await waitUntil("processing") { fixture.pipeline.state == .transcribing || fixture.pipeline.state == .inserting }
        fixture.pipeline.startRecording()
        try await fixture.finished()
        let snapshot = await fixture.metrics.snapshot()
        XCTAssertEqual(snapshot.acceptedPresses, 1)
        XCTAssertEqual(snapshot.ignoredPresses, 1)
        XCTAssertEqual(snapshot.deliveries["com.openai.chat"]?.delivered, 1)
    }

    /// Held again within the release grace, the shortcut is ignored as well, and was not counted (AD-378).
    func testIgnoredPressesAreCountedDuringTheReleaseGrace() async throws {
        let fixture = try SpeedFixture(speech: "Counting words")
        defer { fixture.cleanUp() }
        fixture.pipeline.startRecording()
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        // Toggle's second press while it records only stops it.
        fixture.pipeline.toggle()
        fixture.pipeline.toggle()
        fixture.pipeline.startRecording()
        fixture.pipeline.stopAndProcess()
        try await fixture.finished()
        let snapshot = await fixture.metrics.snapshot()
        XCTAssertEqual(snapshot.acceptedPresses, 1)
        XCTAssertEqual(snapshot.ignoredPresses, 1)
    }

    /// A review waits for an answer, so the press says that at once and leaves nothing for later (AD-378).
    func testAPressDuringReviewSaysThatItWaits() async throws {
        let fixture = try SpeedFixture(speech: "Use my_last_edit")
        defer { fixture.cleanUp() }
        fixture.setReview(true)
        fixture.setActiveProfile(output: nil, sendsAutomatically: false)
        var events: [DictationPipeline.IgnoredPressEvent] = []
        var states: [PipelineState] = []
        fixture.pipeline.onIgnoredPress = { events.append($0) }
        fixture.pipeline.onStateChange = { states.append($0) }
        fixture.pipeline.reviewBeforePaste = { [weak pipeline = fixture.pipeline] review, _ in
            // Twice, since each press says it again.
            pipeline?.toggle()
            pipeline?.toggle()
            return .paste(review.proposed)
        }
        fixture.pipeline.startRecording()
        try await waitUntil("recording") { fixture.pipeline.isRecording }
        fixture.pipeline.stopAndProcess()
        try await fixture.finished()
        XCTAssertEqual(events, Array(repeating: .reviewWaits(DictationPipeline.reviewWaitsNotice), count: 2))
        XCTAssertFalse(states.contains { if case .notice(let text, _) = $0 { text.contains(DictationPipeline.ignoredPressNotice) } else { false } })
    }
}


@MainActor
private struct SpeedFixture {
    let suite: String
    let directory: URL
    let settings: AppSettings
    let history: HistoryStore
    let profiles: ProfileStore
    let recorder: SpeedTestRecorder
    let pipeline: DictationPipeline
    let probe: SpeedProbe
    let metrics: SpeedMetricsStore
    let speech: SpeedSpeech
    /// Adding to a file fails with this instead of writing.
    let fileFailure = Locked<FileAppendDelivery.Failure?>(nil)
    let keyboard = Locked<UInt64>(0)
    let context = Locked(AppContext.empty)
    /// The app in front: ChatGPT's desktop app unless a test changes it.
    let app = Locked("com.openai.chat")
    let confirmsPaste = Locked(true)
    /// Runs after the text was pasted and before the paste is confirmed.
    let pasting = Locked<(@Sendable () async -> Void)?>(nil)
    /// Disposable: copy-only delivery never touches the user's clipboard.
    let clipboard = TestScratch.clipboard()

    /// `refinement` replaces the refiner that echoes the selection.
    init(speech: String, refiner: Bool = false, refinement: (any Refiner)? = nil, speechDelay: Double = 0) throws {
        suite = "glyvox.speed.\(UUID().uuidString)"
        directory = TestScratch.directory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm = LLMConfig(kind: refiner || refinement != nil ? .openAICompatible : .none, model: "fixture-model")
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        settings.outputDestination = .cursor
        history = try HistoryStore(directory: directory)
        let dictionary = DictionaryStore(directory: directory)
        recorder = SpeedTestRecorder()
        let probe = SpeedProbe()
        self.probe = probe
        let fileFailure = self.fileFailure
        let transcriber = SpeedSpeech(text: speech, delay: speechDelay)
        self.speech = transcriber
        var refinerBuilder: (@Sendable (LLMConfig) -> (any Refiner)?)?
        if refiner || refinement != nil { refinerBuilder = { _ in refinement ?? EchoEditRefiner() } }
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { _ in transcriber }, refinerBuilder: refinerBuilder)
        profiles = ProfileStore(directory: directory)
        let context = self.context
        let app = self.app, confirmsPaste = self.confirmsPaste, pasting = self.pasting
        // An untrusted fake OS whose app in front has no field to read.
        let environment = TextInserter.Environment(
            frontmostApplication: { .init(processID: 101, bundleID: app.value) },
            application: { _ in .init(processID: 101, bundleID: app.value) },
            activate: { _ in true }, isTrusted: { false }, applicationFocus: { _ in nil }, systemFocus: { nil },
            focusedWindow: { _ in nil }, processID: { _ in nil }, readAttribute: { _, _ in (.failure, nil) },
            enableWebAccessibility: { _ in false }, postPaste: { false }, pasteboard: clipboard)
        pipeline = DictationPipeline(settings: settings, dictionary: dictionary, profiles: profiles, history: history,
            factory: factory, recorder: recorder,
            contextReader: AppContextReader(reading: { context.value }),
            inserter: TextInserter(environment: environment),
            insertText: { text, _, _ in
                probe.insert(text)
                await pasting.value?()
                var result = InsertionResult(method: .accessibility, notice: nil)
                result.isVerified = confirmsPaste.value
                return result
            },
            // The coordinated write has its own test above. Here it would make the
            // pipeline's deadline wait on filecoordinationd, which a loaded CI runner
            // served more than 8 s late (AD-221); the routing under test is the same.
            appendToFile: { text, template, app in
                if let failure = fileFailure.value { throw failure }
                if let reason = FileAppendDelivery.unavailableReason(template: template, app: app) {
                    throw FileAppendDelivery.Failure.unavailable(reason)
                }
                let path = FileAppendDelivery.resolvedPath(template.trimmingCharacters(in: .whitespacesAndNewlines), app: app)
                try FileAppendDelivery.appendLine(text, to: URL(fileURLWithPath: path))
            },
            recordingPreflight: { _, _, _, _, _ in },
            requestMicrophoneAccess: { true })
        let keyboard = self.keyboard
        pipeline.modifierFlags = { keyboard.value }
        pipeline.pressReturn = { _ in probe.pressReturn(); return true }
        metrics = SpeedMetricsStore(directory: directory)
        pipeline.metrics = metrics
        pipeline.frontmostBundleID = { app.value }
        pipeline.onRecordingBlocked = { probe.block() }
    }

    func setReview(_ enabled: Bool) {
        var profile = profiles.activeProfile
        profile.reviewBeforePasting = enabled
        profiles.update(profile)
    }

    func setActiveProfile(output: ProfileOutput?, sendsAutomatically: Bool) {
        var profile = profiles.activeProfile
        profile.output = output
        profile.sendsAutomatically = sendsAutomatically
        profiles.update(profile)
    }

    func dictate() async throws {
        pipeline.startRecording()
        try await waitUntil("recording starts") { pipeline.isRecording }
        pipeline.stopAndProcess()
        try await finished()
    }

    func finished() async throws {
        try await waitUntil("the dictation ends") { pipeline.lastOutcome != nil && !pipeline.isBusy && !pipeline.isFinishingDelivery }
    }

    func cleanUp() {
        pipeline.cancel()
        clipboard.releaseGlobally()
        try? history.close()
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }
}

private final class SpeedProbe: Sendable {
    private let insertions = Locked<[String]>([])
    private let returnCount = Locked(0)
    private let blockedCount = Locked(0)
    var insertedTexts: [String] { insertions.value }
    var returns: Int { returnCount.value }
    var blocked: Int { blockedCount.value }
    func insert(_ text: String) { insertions.withLock { $0.append(text) } }
    func pressReturn() { returnCount.withLock { $0 += 1 } }
    func block() { blockedCount.withLock { $0 += 1 } }
}

/// Unchecked: driven only by the MainActor pipeline under test.
private final class SpeedTestRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var startCount = 0
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws {
        startCount += 1
        isRecording = true
    }
    var missedSeconds: TimeInterval = 0
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.125, count: 16_000) }
    func cancel() { isRecording = false }
}

private actor SpeedSpeech: Transcriber {
    nonisolated let id = "speed-test-speech"
    let text: String
    let delay: Double
    /// `TranscriptionHints.scoresWords` of every request, in order.
    private(set) var scoredWords: [Bool] = []
    /// Set to make recognition fail.
    let failure = Locked<(any Error)?>(nil)
    init(text: String, delay: Double) { self.text = text; self.delay = delay }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        scoredWords.append(hints.scoresWords)
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
        if let failure = failure.value { throw failure }
        return Transcript(text: text, engine: id, latencyMs: 1)
    }
}

/// Returns the selection prefixed with EDITED, proving the Edit request carried it.
private final class EchoEditRefiner: Refiner, Sendable {
    let id = "speed-edit-refiner"
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        RefineResult(text: "EDITED: " + (request.context.selectedText ?? "none"), engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}

/// Answers with fixed text, fails, or (without either) never answers.
private struct ScriptedEditRefiner: Refiner {
    let id = "speed-scripted-refiner"
    var answer: String?
    var failure: (any Error)?
    var requests: Locked<[RefineRequest]>?
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        requests?.withLock { $0.append(request) }
        if let failure { throw failure }
        guard let answer else {
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        return RefineResult(text: answer, engine: id, latencyMs: 0, promptVersion: "fixture")
    }
}
