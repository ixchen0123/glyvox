#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import AppKit
import Foundation

/// Delivers final text exactly once, then releases the pipeline while the
/// delivery tail saves history and publishes the outcome in order.
extension DictationPipeline {
    /// What one delivery attempt achieved.
    struct DeliveryReport {
        var notice: String?
        /// Shown even when the recording window is set to None: something went wrong, or text that
        /// was to be pasted was not (AD-297). `deliveryError` decides what History records.
        var noticeRequiresAttention = true
        /// Show the draft receipt only after the ordered history write succeeds.
        var reviewDraft = false
        /// That draft was meant to be pasted (AD-278).
        var refusedPaste = false
        var deliveryError: String?
        /// `notice` sends people to History, which holds only once the text is saved there (AD-358).
        var pointsToHistory = false
        /// What is still true of that notice when saving failed.
        var unsavedNotice: String?
        /// The destination confirmed the text.
        var inserted = false
        /// Output reached its destination, confirmed or sent unverified.
        var outputSucceeded = false
        var sentUnverified = false
        /// See `DictationOutcome.scriptMayHaveRun`.
        var scriptMayHaveRun = false
        /// See `DictationOutcome.fileMayHaveText`.
        var fileMayHaveText = false
        /// Cancelled during refinement, or while the clipboard was still an earlier unverified
        /// paste's or being read: nothing was written, the session no longer owns the
        /// pipeline, and the text goes to History as not delivered.
        var cancelledBeforeWriting = false
        /// AD-104: why Return was to follow, whether it did, and the flags checked.
        var sendRequest: SendRequest?
        var submitted: Bool?
        var flags: [DictationFlag]?
        /// The text went only to History (AD-296): why, shown once it is saved there.
        var savedOnly: String?
        /// Adding to a file or running a script failed. Whether History has the text is
        /// known only after saving, so the notice waits for it (AD-299).
        var failure: (summary: String, reason: String)?
        /// Why Return did not follow the paste, said beside any other notice: the recording may
        /// miss words (AD-265, AD-298), or the profile does not send in this app (AD-360).
        var unsentNotice: String?
        /// The paste replaced something that cannot return (AD-447), said beside any other notice.
        var lostClipboardNotice: String?

        mutating func fail(_ summary: String, _ error: any Error) {
            failure = (summary, error.localizedDescription)
            deliveryError = FailureText.sentences(summary, error.localizedDescription)
        }

        /// Says where the text is, so it is shown only once saving has finished.
        var waitsForSave: Bool { reviewDraft || savedOnly != nil || failure != nil }
        /// The text reached neither its destination nor the clipboard.
        @MainActor var leftTextBehind: Bool {
            !outputSucceeded && ![TextInserter.copiedNotice, TextInserter.unconfirmedNotice].contains(notice)
        }

        /// The notice of a delivery that waited for its save.
        /// `isEarlier` when a newer dictation has begun.
        @MainActor func notice(isSaved: Bool, isEarlier: Bool) -> String? {
            let kept = String(localized: "Your text is kept in History.", bundle: .module)
            if let savedOnly { return FailureText.sentences(savedOnly, isSaved ? kept : DictationPipeline.unsavedHistoryNotice) }
            if let failure { return FailureText.sentences(failure.summary, isSaved ? kept : DictationPipeline.unsavedTextNotice(isEarlier: isEarlier), failure.reason) }
            return isSaved ? notice : DictationPipeline.unsavedHistoryNotice
        }
    }

    static var unsavedHistoryNotice: String {
        String(localized: "History could not be saved. Unsaved dictations are kept only until you quit Glyvox.", bundle: .module)
    }
    /// Shown for as long as History is not open.
    static var unopenedHistoryNotice: String {
        String(localized: "History is unavailable. Dictations are kept only until you quit Glyvox. Check available disk space, then retry saving.", bundle: .module)
    }
    /// For text that is nowhere else: neither delivered nor on the clipboard.
    static func unsavedTextNotice(isEarlier: Bool) -> String {
        // Copy Last Dictation on Home holds the newest text, not an earlier one.
        isEarlier ? String(localized: "This text could not be saved in History. Choose Retry Saving on Home in Glyvox before you quit.", bundle: .module)
            : String(localized: "This text could not be saved in History. Copy it from Home in Glyvox before you quit.", bundle: .module)
    }

    /// A script can have external side effects, so it is never retried and never
    /// falls back to pasting when its completion is uncertain.
    ///
    /// Cancel is accepted while an earlier unverified paste still owns the
    /// clipboard or the app that filled it has not handed over its contents
    /// (AD-447), and then nothing of this dictation is written. A fresh
    /// dictation's text and audio still reach History, marked not delivered
    /// (`cancelledBeforeWriting`). An unreviewed retry keeps its audio for
    /// another attempt. An edited retry must preserve the user's text as well.
    /// `isEdit` pastes only where the edit's selection was read.
    /// `keptSelection` copies instead of pasting over the text the user selected.
    /// `app` was in front when recording started. It names a file's `{app}`, since only a paste has a target.
    func deliver(_ final: String, output: OutputSnapshot, target: InsertionTarget?, token: UUID,
                 delivery: DeliveryPolicy, stopRequested: TimeInterval?, speed: SpeedPlan = .none,
                 isEdit: Bool = false, keptSelection: KeptSelection? = nil, app: String? = nil, timings: inout DictationTimings) async -> DeliveryReport? {
        set(.inserting)
        let deliveryStarted = ProcessInfo.processInfo.systemUptime
        if insertionEnabled, delivery == .copyOnly || output.target == .cursor || output.target == .copy {
            // An earlier unverified paste's receiver may still read the clipboard,
            // so nothing is written until its window ends (at most
            // `unverifiedRestoreDelay`). Cancel stays available during this wait.
            awaitClipboard(true, speed: speed, token: token)
            await inserter.waitForPendingReceiver()
            awaitClipboard(false, speed: speed, token: token)
            guard isCurrent(token) else {
                timings.deliveryMs = Self.elapsed(since: deliveryStarted)
                return withdrawnReport(speed, delivery: delivery, token: token)
            }
        }
        var report = DeliveryReport()
        report.flags = speed.flags
        report.sendRequest = speed.request
        var reportedDelivery = false
        var stopToDeliveryMs: Int?
        var stopToPasteMs: Int?
        let notePaste: () -> Void = { if let stopRequested { stopToPasteMs = Self.elapsed(since: stopRequested) } }
        let reportDelivery: () -> Void = { [weak self] in
            guard let self, self.isCurrent(token), !reportedDelivery else { return }
            reportedDelivery = true
            if let stopRequested { stopToDeliveryMs = Self.elapsed(since: stopRequested) }
            self.onOutputDelivered?()
        }
        if insertionEnabled, delivery == .copyOnly || keptSelection != nil {
            // Neither a paste nor the recording's saved script: copy for the user.
            if speed.request != nil { report.submitted = false }
            // The text is still selected: ⌘V would replace it, so these notices do not ask for it.
            let notice = switch keptSelection {
            case .refinementFailed: String(localized: "Selected text unchanged. Refinement failed, so your words were copied.", bundle: .module)
            case .tooLong: Self.longSelectionCopiedNotice
            // The line above it already says what the recording lost.
            case .cutShort where isIncomplete(token): String(localized: "Selected text unchanged. The result was copied.", bundle: .module)
            case .cutShort: Self.cutShortCopiedNotice
            case nil: TextInserter.copiedNotice
            }
            let result = inserter.copyOnly(final, notice: notice, requiresAttention: false)
            report.notice = result.notice
            report.pointsToHistory = result.pointsToHistory
            // A retry during practice only ever copies.
            report.noticeRequiresAttention = result.noticeRequiresAttention || (keptSelection != nil && delivery != .copyOnly)
            if result.noticeRequiresAttention { report.deliveryError = result.notice }
            // A failed refinement already gives History its own reason.
            else if keptSelection == .tooLong { report.deliveryError = notice }
            else if keptSelection == .cutShort { report.deliveryError = Self.cutShortCopiedNotice }
        } else if insertionEnabled {
            var target = target
            target?.isEdit = isEdit
            if output.target == .cursor, delivery == .normal, !isEdit, !speed.reviewed, insertText == nil, isCurrent(token), !Task.isCancelled {
                let refreshStarted = ProcessInfo.processInfo.systemUptime
                target = await inserter.refreshedTarget(target)
                timings.targetRefreshMs = Self.elapsed(since: refreshStarted)
            }
            let followClipboard: (TextInserter.OldClipboard) -> Void = { [weak self] clipboard in
                guard let self, self.generation == token else { return }
                self.awaitClipboard(clipboard == .reading, speed: speed, token: token)
                if clipboard == .lost { self.holdsRecordingWindow = true }
            }
            switch output.target {
            case .cursor:
                let result: InsertionResult
                if delivery == .practice {
                    result = practiceTarget?.insertDictation(final) == true
                        ? InsertionResult(method: .practiceEditor, notice: nil)
                        : inserter.copyOnly(final, notice: TextInserter.copiedNotice, requiresAttention: false)
                } else if let insertText {
                    result = await insertText(final, output.insertionMethod, target)
                } else if speed.reviewed {
                    result = await inserter.insertReviewed(final, target: target, onDelivered: reportDelivery,
                                                           onPosted: notePaste, onOldClipboard: followClipboard)
                } else {
                    result = await inserter.insert(final, method: output.insertionMethod, target: target,
                                                   allowsUnconfirmedPaste: delivery != .retry, onDelivered: reportDelivery,
                                                   onPosted: notePaste, onOldClipboard: followClipboard)
                }
                if result.isCancelled {
                    timings.deliveryMs = Self.elapsed(since: deliveryStarted)
                    return withdrawnReport(speed, delivery: delivery, token: token)
                }
                if result.losesClipboard { report.lostClipboardNotice = TextInserter.lostClipboardNotice }
                report.sentUnverified = result.delivery == .sentUnverified
                report.reviewDraft = speed.reviewed && !result.wasSent
                report.refusedPaste = report.reviewDraft
                // `inserted` records only confirmed text. A paste sent to a
                // validated caretless editor succeeded without confirmation.
                report.inserted = result.didInsert
                report.outputSucceeded = result.wasSent
                report.notice = result.notice
                report.pointsToHistory = result.pointsToHistory
                // Copied for a reason, such as Glyvox itself being in front. Practice happens in Glyvox.
                report.noticeRequiresAttention = result.noticeRequiresAttention
                    || (!result.wasSent && result.failure != nil && !settings.isOnboardingPractice)
                if !result.wasSent, result.noticeRequiresAttention { report.deliveryError = result.detail ?? result.notice }
                if delivery == .normal, let metrics {
                    let bundleID = target?.bundleID
                    let status = result.delivery
                    let failure = result.failure
                    Task { await metrics.noteDelivery(bundleID: bundleID, status: status, failure: failure) }
                }
                if delivery == .normal || delivery == .retry {
                    if result.wasSent { reportDelivery() }
                    if speed.reviewed {
                        // "Paste" can never be interpreted as "Send", even by an auto-send profile.
                        if speed.request != nil { report.submitted = false }
                    } else {
                        await applySend(speed, delivered: result.delivery, allowsReturn: result.allowsReturn, target: target,
                                        stopRequested: stopRequested, token: token, report: &report, timings: &timings)
                    }
                }
            case .copy:
                let result = inserter.copyOnly(final, notice: TextInserter.unconfirmedNotice, requiresAttention: false)
                report.outputSucceeded = result.noticeRequiresAttention == false
                report.notice = result.notice
                report.pointsToHistory = result.pointsToHistory
                report.noticeRequiresAttention = result.noticeRequiresAttention
                if result.noticeRequiresAttention { report.deliveryError = result.notice }
            case .file(let path):
                do {
                    try await appendToFile(final, path, (target?.bundleID ?? app).flatMap { applicationName($0) })
                    report.outputSucceeded = true
                } catch FileAppendDelivery.Failure.uncertain {
                    report.fileMayHaveText = true
                    report.fail(String(localized: "The text may already be in the file, in full or in part.", bundle: .module),
                                FileAppendDelivery.Failure.uncertain)
                } catch {
                    report.fail(String(localized: "The text could not be added to the file.", bundle: .module), error)
                }
            case .script:
                do {
                    try await sendScript(final, output.scriptPath)
                    report.outputSucceeded = true
                } catch {
                    if case ScriptDelivery.Failure.unavailable = error {} else { report.scriptMayHaveRun = true }
                    report.fail(String(localized: "Script delivery failed or was interrupted. It may already have acted; it was not retried.", bundle: .module), error)
                }
            }
        }
        if report.outputSucceeded { reportDelivery() }
        if let stopToDeliveryMs { timings.stopToDeliveryMs = stopToDeliveryMs }
        timings.stopToPasteMs = stopToPasteMs
        timings.deliveryMs = Self.elapsed(since: deliveryStarted)
        return report
    }

    /// Nothing is written while the delivery waits for the clipboard, so it can still be cancelled.
    /// The panel of a checked text has closed by then, and the text exists only in this task: its
    /// session stays current until History has it.
    private func awaitClipboard(_ isWaiting: Bool, speed: SpeedPlan, token: UUID) {
        guard generation == token else { return }
        deliveryAwaitingClipboard = isWaiting
        guard speed.reviewed else { return }
        onKeepReviewDraft = isWaiting ? processingTask.map { task in { task.cancel() } } : nil
    }

    /// What is left of a delivery that was cancelled before it wrote anything: a checked text stays a
    /// draft. Nil for a retry, whose recording is kept.
    private func withdrawnReport(_ speed: SpeedPlan, delivery: DeliveryPolicy, token: UUID) -> DeliveryReport? {
        if speed.reviewed, generation == token {
            return DeliveryReport(
                notice: String(localized: "Draft kept in History. Nothing was pasted or sent.", bundle: .module),
                noticeRequiresAttention: false, reviewDraft: true, sendRequest: speed.request,
                submitted: speed.request == nil ? nil : false, flags: speed.flags)
        }
        return delivery == .normal || delivery == .practice ? Self.cancelledReport : nil
    }

    static var cancelledReport: DeliveryReport {
        let cancelled = String(localized: "Cancelled before delivery. The text was not pasted.", bundle: .module)
        return DeliveryReport(notice: cancelled, deliveryError: cancelled, cancelledBeforeWriting: true)
    }

    /// Why a dictation over selected text is copied instead of pasted (AD-261).
    enum KeptSelection {
        case refinementFailed
        /// Past `AppContext.maximumSelectionCharacters`.
        case tooLong
        /// The recording ended before the person did, so the instruction may be half of one (AD-277).
        case cutShort
    }

    /// Words spoken over a selection may be an instruction or its replacement, and only a failed
    /// refinement could tell. A selection past the limit never reaches refinement, so nothing can
    /// tell there. Without refinement the words simply replace the selection, as typing would.
    static func keptSelection(_ refinement: RefinementStage, context: AppContext, output: OutputSnapshot,
                              isCutShort: Bool = false) -> KeptSelection? {
        guard output.target == .cursor, context.hasSelection, refinement.isRefined || refinement.llmError != nil else { return nil }
        if context.exceedsSelectionLimit { return .tooLong }
        guard refinement.isRefined else { return .refinementFailed }
        return isCutShort ? .cutShort : nil
    }

    /// For the Edit shortcut only: it asks for a shorter selection.
    static var selectionLimitNotice: String {
        String(localized: "Selection too long to edit. Select up to \(AppContext.maximumSelectionCharacters) characters at a time.", bundle: .module)
    }

    /// For a dictation over a long selection, in the recording window and in History.
    static var longSelectionCopiedNotice: String {
        String(localized: "Selected text unchanged because it’s over \(AppContext.maximumSelectionCharacters) characters. The result was copied.", bundle: .module)
    }

    /// After an instruction that broke off, in History and when a kept recording is retried.
    static var cutShortCopiedNotice: String {
        String(localized: "Selected text unchanged because the recording was cut short. The result was copied.", bundle: .module)
    }

    /// An edit without a usable answer (AD-261). One sentence says why the selection stayed as
    /// it was; the provider's own message can be long and goes to History only.
    static func unchangedSelection(_ refinement: RefinementStage, tooLong: Bool = false) -> DeliveryReport {
        let notice = tooLong ? selectionLimitNotice : unchangedSelectionNotice(refinement.failure)
        var report = DeliveryReport(notice: notice, deliveryError: refinement.llmError == nil ? notice : nil)
        if !tooLong, refinement.failure == .other {
            report.pointsToHistory = true
            report.unsavedNotice = RefinementFailure.other.reason
        }
        return report
    }

    /// Nil when no provider was asked.
    static func unchangedSelectionNotice(_ failure: RefinementFailure?) -> String {
        switch failure {
        case .offline: String(localized: "Selected text unchanged. You’re offline.", bundle: .module)
        case .unreachable: String(localized: "Selected text unchanged. Can’t reach the refinement service.", bundle: .module)
        // Words about a selection are always sent: one sentence about it may be all that was asked for (AD-470).
        case .timeout, .tooLong: String(localized: "Selected text unchanged. Refinement took too long. Select less text, or raise Timeout in Models.", bundle: .module)
        case .limit: String(localized: "Selected text unchanged. The refinement service reached its usage limit.", bundle: .module)
        case .key: String(localized: "Selected text unchanged. Check your refinement key or sign-in in Models.", bundle: .module)
        case .model: String(localized: "Selected text unchanged. Choose another refinement model in Models.", bundle: .module)
        case .retired: String(localized: "Selected text unchanged. The refinement model may have been retired. Choose another in Models.", bundle: .module)
        case .codexDefault: String(localized: "Selected text unchanged. Can’t read Codex’s default model. Choose a model in Models.", bundle: .module)
        case .unusable: String(localized: "Selected text unchanged. The refined text wasn’t usable.", bundle: .module)
        case .other: String(localized: "Selected text unchanged. Refinement failed. See History for the reason.", bundle: .module)
        case nil: String(localized: "Selected text unchanged. Choose a refinement provider in Models first.", bundle: .module)
        }
    }

    /// AD-104: after a delivered paste, press Return when the request allows it,
    /// or say why not. Nothing here repeats the paste.
    func applySend(_ speed: SpeedPlan, delivered: TextDeliveryStatus, allowsReturn: Bool, target: InsertionTarget?,
                   stopRequested: TimeInterval?, token: UUID, report: inout DeliveryReport,
                   timings: inout DictationTimings) async {
        let flags = speed.flags ?? []
        var decision = Self.sendDecision(request: speed.request, delivered: delivered, bundleID: target?.bundleID,
                                         flags: flags, options: speed.options, allowsReturn: allowsReturn)
        if speed.request == .auto, case .blocked(let reason) = decision {
            decision = .none
            // The profile asks every time, so an app is mentioned once until Glyvox quits, and
            // not while nobody is there to read it (AD-360).
            if sessionLeft != token, explainedUnsentApps.insert(target?.bundleID ?? "").inserted {
                report.unsentNotice = reason
            }
        }
        switch decision {
        case .none:
            if speed.request != nil { report.submitted = false }
            if report.notice == nil, delivered != .notDelivered, speed.options.showsFlagsAfterDictation, !flags.isEmpty {
                report.notice = Self.flagNotice(flags)
                report.noticeRequiresAttention = false
            }
        case .send where speed.isIncomplete || sessionLeft == token:
            report.submitted = false
            report.unsentNotice = String(localized: "Pasted, not sent.", bundle: .module)
        case .send(let window):
            switch await performSend(window: window, target: target, stopRequested: stopRequested, token: token) {
            case true?:
                report.submitted = true
                if let stopRequested { timings.stopToSubmitMs = Self.elapsed(since: stopRequested) }
                if report.notice == nil, speed.options.showsFlagsAfterDictation, !flags.isEmpty {
                    report.notice = Self.flagNotice(flags)
                    report.noticeRequiresAttention = false
                }
            case false?:
                report.submitted = false
                report.notice = String(localized: "Pasted, not sent: the field changed before Return.", bundle: .module)
            case nil:
                report.submitted = false
                report.notice = String(localized: "Pasted, not sent.", bundle: .module)
                report.noticeRequiresAttention = false
            }
        case .hold(let held):
            report.submitted = false
            report.notice = Self.heldNotice(held, handling: speed.options.flagHandling)
        case .blocked(let reason):
            report.submitted = false
            report.notice = reason
        }
        if report.unsentNotice != nil { report.noticeRequiresAttention = true }
    }

    /// Where History says a dictation went (AD-159). Read app context only
    /// decides what reaches refinement: without it the context is empty, yet the
    /// destination is known locally, so name the captured insertion target, else
    /// the app that was frontmost when recording started. Its window title, URL and
    /// text stay unread.
    func historyApp(context: AppContext, target: InsertionTarget?, snapshot: RecordingSnapshot) -> AppContext {
        guard context.bundleId == nil else { return context }
        guard let bundleID = target?.bundleID ?? snapshot.profileApp else { return .empty }
        return AppContext(bundleId: bundleID, appName: applicationName(bundleID))
    }

    /// An app's name from its bundle, when it is not running.
    static func appName(bundleID: String) -> String? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
            FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "")
        }
    }

    /// Delivery has finished, so this session releases the pipeline before
    /// persistence: the next shortcut press can record at once. Saving and the
    /// outcome continue in a tail that keeps their order and that quit and data
    /// maintenance wait for.
    func finishDelivery(_ report: DeliveryReport, transcript: Transcript, refinement: RefinementStage, final: String,
                        samples: [Float], seconds: Double, context: AppContext, target: InsertionTarget?,
                        snapshot: RecordingSnapshot, token: UUID, processingStarted: TimeInterval,
                        timings: DictationTimings) {
        let output = snapshot.output
        var notice = report.notice
        // Shown with why History could not be saved, so it never sends anyone there (AD-358).
        var unsavedNotice = report.pointsToHistory ? report.unsavedNotice : notice
        var noticeRequiresAttention = report.noticeRequiresAttention
        holdsRecordingWindow = false
        defer { clearRecordingNotice(for: token) }
        if refinement.llmError != nil, notice == nil, !report.waitsForSave {
            let reason = refinement.llmRejected ? String(localized: "Refinement didn't match your speech", bundle: .module)
                : (refinement.failure ?? .other).reason
            notice = report.outputSucceeded
                ? (output.target == .script ? String(localized: "\(reason); raw text sent to script.", bundle: .module)
                    : report.sentUnverified ? String(localized: "\(reason); raw text pasted.", bundle: .module)
                    : String(localized: "\(reason); raw text inserted.", bundle: .module))
                : String(localized: "\(reason); copy the raw text from History.", bundle: .module)
            if let advice = refinement.failure?.advice { notice = notice.map { FailureText.sentences($0, advice) } }
            unsavedNotice = report.outputSucceeded ? notice : reason
        }
        func joined(_ first: String?, _ second: String?) -> String { [first, second].compactMap { $0 }.joined(separator: "\n") }
        if let unsent = report.unsentNotice {
            // Added to why the text is raw, never instead of it.
            notice = joined(notice, unsent)
            unsavedNotice = joined(unsavedNotice, unsent)
        }
        if let lost = report.lostClipboardNotice {
            notice = joined(notice, lost)
            unsavedNotice = joined(unsavedNotice, lost)
            noticeRequiresAttention = true
        }

        // The removed History must not name this recording's app again.
        let app = report.savedOnly != nil ? .empty : historyApp(context: context, target: target, snapshot: snapshot)
        // Refined in parts, some of it can be refined although another part failed.
        let refinementError = refinement.isRefined ? refinement.outcome.notice : refinement.llmError
        let record = DictationRecord(
            createdAt: clock.date(),
            appBundleId: app.bundleId,
            appName: app.appName,
            windowTitle: context.windowTitle,
            url: context.url,
            mode: snapshot.profile.name,
            family: AppFamily.classify(app).rawValue,
            rawTranscript: transcript.text,
            refinedText: refinement.refined,
            finalText: final,
            language: transcript.language,
            asrEngine: transcript.engine,
            llmEngine: refinement.llmEngine,
            promptVersion: refinement.promptVersion,
            audioSeconds: seconds,
            asrMs: transcript.latencyMs,
            llmMs: refinement.llmMs,
            inserted: report.inserted,
            error: (refinementError != nil || report.deliveryError != nil)
                ? [refinementError, report.deliveryError].compactMap { $0 }.joined(separator: "\n") : nil,
            outputDestination: insertionEnabled ? output.target.historyValue : nil,
            outputSucceeded: insertionEnabled ? report.outputSucceeded : nil,
            flags: report.flags.map(DictationRecord.encodeFlags),
            sendRequest: report.sendRequest?.rawValue,
            submitted: report.submitted,
            speechModel: snapshot.asr.displayName,
            speechOnDevice: snapshot.asr.runsOnThisMac,
            refinementModel: refinement.llmEngine == nil ? nil : snapshot.llm.fixedName,
            refinementOnDevice: refinement.llmEngine == nil ? nil : snapshot.llm.runsOnThisMac
        )
        // Delivered text always reaches history, whatever happens next.
        let savesHistory = history != nil || historyDirectory != nil
        let keptUntilSaved = report.savedOnly != nil && retryingRecovery?.token == token ? retryingRecovery?.id : nil
        let pending = UnsavedDictation(record, samples: settings.audioRetention == .off ? nil : samples, recoveryID: keptUntilSaved)
        if savesHistory {
            // Held in memory first: a failed save stays visible and retryable.
            // Retrying the same recording again replaces its earlier unsaved text.
            if let keptUntilSaved { unsavedHistory.removeAll { $0.recoveryID == keptUntilSaved } }
            unsavedHistory.append(pending)
        }
        // The result is delivered and held for History: only now may a retry
        // release the kept audio it was processing. Text that went nowhere else
        // keeps its audio until it is saved.
        if keptUntilSaved == nil { resolveRecovery(for: token) } else { retryingRecovery = nil }
        discardRefinementPreparation(for: token)
        // A cancelled session no longer owns the state, the HUD or the last
        // issue, which a newer session may already use.
        let ownsState = !report.cancelledBeforeWriting
        // Speech is missing: say so before any delivery notice.
        let recordingNotice = recordingNotice(for: token)
        if let recordingNotice {
            notice = joined(recordingNotice, notice)
            unsavedNotice = joined(recordingNotice, unsavedNotice)
            noticeRequiresAttention = true
        }
        let historyStarted = ProcessInfo.processInfo.systemUptime
        let previousTail = deliveryTail
        let tailID = UUID()
        deliveryTailID = tailID
        isFinishingDelivery = true
        let refined = refinement.refined
        let llmMs = refinement.llmMs
        let skipReason = refinement.skipReason
        // Rejected or failed refinement has no engine.
        let refinedBy = refinement.llmEngine != nil && report.outputSucceeded ? snapshot.llm : nil
        let transcribedBy = report.outputSucceeded ? snapshot.asr : nil
        deliveryTail = Task { @MainActor [self, timings, unsavedNotice, noticeRequiresAttention] in
            var timings = timings
            await previousTail?.value
            if savesHistory { await self.retryHistorySave() }
            if ownsState {
                if self.generation == token { self.ignoredPress?.waitsForSave = false }
                // The next recording can start while this tail runs. Never
                // overwrite its HUD or announce a memory-only text as saved.
                self.explainSaving(report, notice: unsavedNotice, recordingNotice: recordingNotice, savesHistory: savesHistory,
                                   dictation: pending, requiresAttention: noticeRequiresAttention,
                                   isLatest: self.generation == token && !self.state.isBusy)
            }
            timings.historyMs = Self.elapsed(since: historyStarted)
            timings.processingMs = Self.elapsed(since: processingStarted)
            let outcome = DictationOutcome(
                raw: transcript.text, refined: refined, final: final,
                asrMs: transcript.latencyMs, llmMs: llmMs, llmSkippedReason: skipReason, timings: timings,
                scriptMayHaveRun: report.scriptMayHaveRun, fileMayHaveText: report.fileMayHaveText,
                deliveryIssue: report.deliveryError
            )
            Self.log.notice("delivery tail historyMs=\(timings.historyMs) processingMs=\(timings.processingMs)")
            // Never an earlier dictation's row when this one could not be saved.
            self.lastOutcomeRecordID = pending.recordID
            // Never the result of a command waiting for this session.
            if ownsState { self.lastOutcomeGeneration = token }
            self.lastOutcome = outcome
            self.onOutcome?(outcome)
            // Asks at most one small question for each OpenRouter model, which nothing here waits for.
            self.settings.openRouterDates.delivered(transcribedBy: transcribedBy, refinedBy: refinedBy) { [weak self] in
                guard let self else { return false }
                return !self.isQuitting && !self.isMaintainingData && !self.settings.isOnboardingPractice
            }
            if self.deliveryTailID == tailID {
                self.deliveryTail = nil
                self.isFinishingDelivery = false
                // Only now has this dictation said everything of its own (AD-316).
                self.sayUnsaidNotices()
            }
        }
        guard ownsState else { return }
        if report.waitsForSave { ignoredPress?.waitsForSave = true }
        publishDeliveryNotice(report.waitsForSave ? nil : notice, requiresAttention: noticeRequiresAttention)
    }

    /// What only the finished save can tell: where a text that waited for it is, and, once
    /// until saving works again, that History cannot be saved (AD-299). A text that is
    /// nowhere else is mentioned every time, after a newer session if one has begun.
    /// `notice` is what else to say, without the part that relies on History.
    private func explainSaving(_ report: DeliveryReport, notice: String?, recordingNotice: String?, savesHistory: Bool,
                               dictation: UnsavedDictation, requiresAttention: Bool, isLatest: Bool) {
        defer { explainsAfterSaving = false }
        let isSaved = dictation.recordID != nil
        if report.waitsForSave {
            let matters = !report.reviewDraft || report.refusedPaste || recordingNotice != nil
            let text = { @MainActor (isSaved: Bool) in
                [recordingNotice, report.notice(isSaved: isSaved, isEarlier: !isLatest), report.lostClipboardNotice]
                    .compactMap { $0 }.joined(separator: "\n")
            }
            guard isLatest else {
                sayLater(dictation, isIssue: true) { matters || dictation.recordID == nil ? text(dictation.recordID != nil) : nil }
                return
            }
            explainsAfterSaving = matters
            publishDeliveryNotice(text(isSaved), requiresAttention: !isSaved || !report.reviewDraft || requiresAttention)
            if !isSaved { saidHistoryIsUnsaved = true }
        } else if savesHistory, !isSaved {
            let leftBehind = insertionEnabled && report.leftTextBehind
            guard leftBehind || (isLatest && !saidHistoryIsUnsaved) else { return }
            let warning = leftBehind ? Self.unsavedTextNotice(isEarlier: !isLatest) : Self.unsavedHistoryNotice
            guard isLatest else {
                sayLater(dictation, isIssue: false) { dictation.recordID == nil ? [notice, warning].compactMap { $0 }.joined(separator: "\n") : nil }
                return
            }
            explainsAfterSaving = true
            // Home already shows the storage error in a card of its own.
            publishDeliveryNotice([notice, warning].compactMap { $0 }.joined(separator: "\n"), requiresAttention: true, issue: notice)
            saidHistoryIsUnsaved = true
        }
    }

    private func sayLater(_ dictation: UnsavedDictation, isIssue: Bool, _ text: @escaping @MainActor () -> String?) {
        unsaidNotices.append(UnsaidNotice(dictation: dictation, isIssue: isIssue, text: text))
        sayUnsaidNotices()
    }

    private func publishDeliveryNotice(_ notice: String?, requiresAttention: Bool, issue: String?? = nil) {
        if let notice {
            lastIssue = issue ?? notice
            set(.notice(notice, requiresAttention: requiresAttention))
            resetLater(after: 3)
        } else {
            lastIssue = nil
            set(.idle)
        }
    }
}

#endif
