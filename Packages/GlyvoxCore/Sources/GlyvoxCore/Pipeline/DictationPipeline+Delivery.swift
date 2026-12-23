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
        var noticeRequiresAttention = true
        /// Show the draft receipt only after the ordered history write succeeds.
        var reviewDraft = false
        /// That draft was meant to be pasted (AD-278).
        var refusedPaste = false
        var deliveryError: String?
        /// The destination confirmed the text.
        var inserted = false
        /// Output reached its destination, confirmed or sent unverified.
        var outputSucceeded = false
        var sentUnverified = false
        /// Cancelled during refinement, or while an earlier unverified paste still
        /// owned the clipboard: nothing was written, the session no longer owns the
        /// pipeline, and the text goes to History as not delivered.
        var cancelledBeforeWriting = false
        /// AD-104: why Return was to follow, whether it did, and the flags checked.
        var sendRequest: SendRequest?
        var submitted: Bool?
        var flags: [DictationFlag]?
        /// The text went only to History (AD-296): why, shown once it is saved there.
        var savedOnly: String?
        /// The recording stopped at its limit, so Return did not follow the paste (AD-265).
        var unsentAtLimit = false
    }

    /// A script can have external side effects, so it is never retried and never
    /// falls back to pasting when its completion is uncertain.
    ///
    /// Cancel is accepted while an earlier unverified paste still owns the
    /// clipboard, and then nothing of this dictation is written. A fresh
    /// dictation's text and audio still reach History, marked not delivered
    /// (`cancelledBeforeWriting`). An unreviewed retry keeps its audio for
    /// another attempt. An edited retry must preserve the user's text as well.
    /// `isEdit` pastes only where the edit's selection was read.
    /// `keptSelection` copies instead of pasting over the text the user selected.
    func deliver(_ final: String, output: OutputSnapshot, target: InsertionTarget?, token: UUID,
                 delivery: DeliveryPolicy, stopRequested: TimeInterval?, speed: SpeedPlan = .none,
                 isEdit: Bool = false, keptSelection: KeptSelection? = nil, timings: inout DictationTimings) async -> DeliveryReport? {
        set(.inserting)
        let deliveryStarted = ProcessInfo.processInfo.systemUptime
        if insertionEnabled, delivery == .copyOnly || output.target == .cursor || output.target == .copy {
            // An earlier unverified paste's receiver may still read the clipboard,
            // so nothing is written until its window ends (at most
            // `unverifiedRestoreDelay`). Cancel stays available during this wait.
            deliveryAwaitingClipboard = true
            // The panel has closed, but the edited proposal still exists only
            // in this task. Keep generation ownership until History accepts it.
            if speed.reviewed, let task = processingTask { onKeepReviewDraft = { task.cancel() } }
            await inserter.waitForPendingReceiver()
            if speed.reviewed { onKeepReviewDraft = nil }
            deliveryAwaitingClipboard = false
            if speed.reviewed, Task.isCancelled, generation == token {
                timings.deliveryMs = Self.elapsed(since: deliveryStarted)
                return DeliveryReport(
                    notice: String(localized: "Draft kept in History. Nothing was pasted or sent.", bundle: .module),
                    noticeRequiresAttention: false, reviewDraft: true, sendRequest: speed.request,
                    submitted: speed.request == nil ? nil : false, flags: speed.flags)
            }
            guard isCurrent(token), !Task.isCancelled else {
                guard delivery == .normal || delivery == .practice else { return nil }
                timings.deliveryMs = Self.elapsed(since: deliveryStarted)
                return Self.cancelledReport
            }
        }
        var report = DeliveryReport()
        report.flags = speed.flags
        report.sendRequest = speed.request
        var reportedDelivery = false
        var stopToDeliveryMs: Int?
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
            // The line above it already says that the recording stopped.
            case .cutShort where limitStop?.token == token: String(localized: "Selected text unchanged. The result was copied.", bundle: .module)
            case .cutShort: Self.cutShortCopiedNotice
            case nil: TextInserter.copiedNotice
            }
            let result = inserter.copyOnly(final, notice: notice, requiresAttention: false)
            report.notice = result.notice
            report.noticeRequiresAttention = result.noticeRequiresAttention
            if result.noticeRequiresAttention { report.deliveryError = result.notice }
            // A failed refinement already gives History its own reason.
            else if keptSelection == .tooLong { report.deliveryError = notice }
            else if keptSelection == .cutShort { report.deliveryError = Self.cutShortCopiedNotice }
        } else if insertionEnabled {
            var target = target
            target?.isEdit = isEdit
            if output.target == .cursor, delivery == .normal, !isEdit, !speed.reviewed, insertText == nil, isCurrent(token), !Task.isCancelled {
                target = await inserter.refreshedTarget(target)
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
                    result = await inserter.insertReviewed(final, target: target, onDelivered: reportDelivery)
                } else {
                    result = await inserter.insert(final, method: output.insertionMethod, target: target,
                                                   allowsUnconfirmedPaste: delivery != .retry,
                                                   onDelivered: reportDelivery)
                }
                report.sentUnverified = result.delivery == .sentUnverified
                report.reviewDraft = speed.reviewed && !result.wasSent
                report.refusedPaste = report.reviewDraft
                // `inserted` records only confirmed text. A paste sent to a
                // validated caretless editor succeeded without confirmation.
                report.inserted = result.didInsert
                report.outputSucceeded = result.wasSent
                report.notice = result.notice
                report.noticeRequiresAttention = result.noticeRequiresAttention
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
                        await applySend(speed, delivered: result.delivery, target: target, stopRequested: stopRequested,
                                        token: token, report: &report, timings: &timings)
                    }
                }
            case .copy:
                let result = inserter.copyOnly(final, notice: TextInserter.unconfirmedNotice, requiresAttention: false)
                report.outputSucceeded = result.noticeRequiresAttention == false
                report.notice = result.notice
                report.noticeRequiresAttention = result.noticeRequiresAttention
                if result.noticeRequiresAttention { report.deliveryError = result.notice }
            case .file(let path):
                do {
                    try await appendToFile(final, path, target?.bundleID.flatMap(Self.appName(bundleID:)))
                    report.outputSucceeded = true
                } catch {
                    report.deliveryError = String(localized: "The text could not be added to the file. Your text is kept in History.", bundle: .module) + " " + error.localizedDescription
                    report.notice = report.deliveryError
                }
            case .script:
                do {
                    try await sendScript(final, output.scriptPath)
                    report.outputSucceeded = true
                } catch {
                    report.deliveryError = String(localized: "Script delivery failed or was interrupted. It may already have acted; it was not retried. Your text is kept in History.", bundle: .module) + " " + error.localizedDescription
                    report.notice = report.deliveryError
                }
            }
        }
        if report.outputSucceeded { reportDelivery() }
        if let stopToDeliveryMs { timings.stopToDeliveryMs = stopToDeliveryMs }
        timings.deliveryMs = Self.elapsed(since: deliveryStarted)
        return report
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
        return DeliveryReport(notice: notice, noticeRequiresAttention: false, deliveryError: refinement.llmError == nil ? notice : nil)
    }

    /// Nil when no provider was asked.
    static func unchangedSelectionNotice(_ failure: RefinementFailure?) -> String {
        switch failure {
        case .offline: String(localized: "Selected text unchanged. You’re offline.", bundle: .module)
        case .unreachable: String(localized: "Selected text unchanged. Can’t reach the refinement service.", bundle: .module)
        case .timeout: String(localized: "Selected text unchanged. Refinement took too long.", bundle: .module)
        case .limit: String(localized: "Selected text unchanged. The refinement service reached its usage limit.", bundle: .module)
        case .model: String(localized: "Selected text unchanged. Choose another refinement model in Models.", bundle: .module)
        case .codexDefault: String(localized: "Selected text unchanged. Can’t read Codex’s default model. Choose a model in Models.", bundle: .module)
        case .unusable: String(localized: "Selected text unchanged. The refined text wasn’t usable.", bundle: .module)
        case .other: String(localized: "Selected text unchanged. Refinement failed. See History for the reason.", bundle: .module)
        case nil: String(localized: "Selected text unchanged. Choose a refinement provider in Models first.", bundle: .module)
        }
    }

    /// AD-104: after a delivered paste, press Return when the request allows it,
    /// or say why not. Nothing here repeats the paste.
    func applySend(_ speed: SpeedPlan, delivered: TextDeliveryStatus, target: InsertionTarget?,
                   stopRequested: TimeInterval?, token: UUID, report: inout DeliveryReport,
                   timings: inout DictationTimings) async {
        let flags = speed.flags ?? []
        let decision = Self.sendDecision(request: speed.request, delivered: delivered, bundleID: target?.bundleID,
                                         flags: flags, options: speed.options)
        switch decision {
        case .none:
            if speed.request != nil { report.submitted = false }
            if report.notice == nil, delivered != .notDelivered, speed.options.showsFlagsAfterDictation, !flags.isEmpty {
                report.notice = Self.flagNotice(flags)
                report.noticeRequiresAttention = false
            }
        case .send where speed.stoppedAtLimit:
            report.submitted = false
            report.unsentAtLimit = true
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

    /// The destination app's name for a file path's `{app}` field.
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
        var noticeRequiresAttention = report.noticeRequiresAttention
        holdsRecordingWindow = false
        defer { if limitStop?.token == token { limitStop = nil } }
        if refinement.llmError != nil, notice == nil, report.savedOnly == nil {
            let reason = refinement.llmRejected ? String(localized: "Refinement didn't match your speech", bundle: .module)
                : refinement.failure == .offline ? String(localized: "You’re offline", bundle: .module)
                : refinement.failure == .model ? String(localized: "Refinement model unavailable", bundle: .module)
                : refinement.failure == .codexDefault ? String(localized: "Can’t read Codex’s default model. Choose a model in Models", bundle: .module)
                : String(localized: "Refinement unavailable", bundle: .module)
            notice = report.outputSucceeded
                ? (output.target == .script ? String(localized: "\(reason); raw text sent to script.", bundle: .module)
                    : report.sentUnverified ? String(localized: "\(reason); raw text pasted.", bundle: .module)
                    : String(localized: "\(reason); raw text inserted.", bundle: .module))
                : String(localized: "\(reason); copy the raw text from History.", bundle: .module)
        }
        if report.unsentAtLimit {
            // Added to why the text is raw, never instead of it.
            notice = [notice, String(localized: "Pasted, not sent.", bundle: .module)].compactMap { $0 }.joined(separator: "\n")
        }

        // The removed History must not name this recording's app again.
        let app = report.savedOnly != nil ? .empty : historyApp(context: context, target: target, snapshot: snapshot)
        let record = DictationRecord(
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
            error: (refinement.llmError != nil || report.deliveryError != nil)
                ? [refinement.llmError, report.deliveryError].compactMap { $0 }.joined(separator: "\n") : nil,
            outputDestination: insertionEnabled ? output.target.historyValue : nil,
            outputSucceeded: insertionEnabled ? report.outputSucceeded : nil,
            flags: report.flags.map(DictationRecord.encodeFlags),
            sendRequest: report.sendRequest?.rawValue,
            submitted: report.submitted,
            speechModel: snapshot.asr.displayName,
            speechOnDevice: snapshot.asr.runsOnThisMac,
            refinementModel: refinement.llmEngine == nil ? nil : snapshot.llm.displayName,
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
        if let stop = limitStop, stop.token == token {
            // The recording ended by itself: say so before any delivery notice.
            notice = [stop.notice, notice].compactMap { $0 }.joined(separator: "\n")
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
        deliveryTail = Task { @MainActor [timings, notice, noticeRequiresAttention] in
            var timings = timings
            await previousTail?.value
            if savesHistory { await self.retryHistorySave() }
            let isSaved = pending.recordID != nil
            if report.reviewDraft || report.savedOnly != nil, ownsState, self.generation == token, self.state == .idle {
                // The next recording can start while this tail runs. Never
                // overwrite its HUD or announce a memory-only draft as saved.
                self.explainsAfterSaving = report.refusedPaste || report.savedOnly != nil
                defer { self.explainsAfterSaving = false }
                let warning = String(localized: "History could not be saved. Your unsaved dictations remain in memory.", bundle: .module)
                if let reason = report.savedOnly {
                    let kept = String(localized: "Your text is kept in History.", bundle: .module)
                    self.publishDeliveryNotice(reason + " " + (isSaved ? kept : warning), requiresAttention: true)
                } else {
                    self.publishDeliveryNotice(isSaved ? notice : warning, requiresAttention: !isSaved || noticeRequiresAttention)
                }
            }
            timings.historyMs = Self.elapsed(since: historyStarted)
            timings.processingMs = Self.elapsed(since: processingStarted)
            let outcome = DictationOutcome(
                raw: transcript.text, refined: refined, final: final,
                asrMs: transcript.latencyMs, llmMs: llmMs, llmSkippedReason: skipReason, timings: timings
            )
            Self.log.notice("delivery tail historyMs=\(timings.historyMs) processingMs=\(timings.processingMs)")
            // Never an earlier dictation's row when this one could not be saved.
            self.lastOutcomeRecordID = pending.recordID
            // Never the result of a command waiting for this session.
            if ownsState { self.lastOutcomeGeneration = token }
            self.lastOutcome = outcome
            self.onOutcome?(outcome)
            if self.deliveryTailID == tailID {
                self.deliveryTail = nil
                self.isFinishingDelivery = false
            }
        }
        guard ownsState else { return }
        publishDeliveryNotice(report.reviewDraft || report.savedOnly != nil ? nil : notice, requiresAttention: noticeRequiresAttention)
    }

    private func publishDeliveryNotice(_ notice: String?, requiresAttention: Bool) {
        if let notice {
            lastIssue = notice
            set(.notice(notice, requiresAttention: requiresAttention))
            resetLater(after: 3)
        } else {
            lastIssue = nil
            set(.idle)
        }
    }
}

#endif
