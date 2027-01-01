#if os(macOS)
// The macOS dictation pipeline (cursor insertion, shortcuts, HUD); iOS uses MobileDictation.

import AppKit
import CoreGraphics
import Foundation
import Observation
import os

public enum PipelineState: Equatable, Sendable {
    case idle
    case recording
    /// First use of a local model: compiling / loading, can take a minute.
    case preparingModel
    case transcribing
    case refining
    case inserting
    case failed(String)
    /// Finished, but something the user should know (LLM offline, text only copied).
    /// `requiresAttention` decides whether a recording window set to None shows it (AD-297) and
    /// whether VoiceOver reads it (AD-422).
    case notice(String, requiresAttention: Bool = true)

    public var isBusy: Bool {
        switch self {
        case .idle, .failed, .notice: return false
        default: return true
        }
    }
}

public struct DictationOutcome: Sendable, Equatable {
    public var raw: String
    public var refined: String
    public var final: String
    public var asrMs: Int
    public var llmMs: Int
    public var llmSkippedReason: String?
    public var timings: DictationTimings = .init()
    /// Its script failed or was interrupted after it could have started, so running it again may act twice (AD-360).
    public var scriptMayHaveRun = false
    /// Adding to its file broke off after writing had begun, so adding it again may repeat it. False for
    /// every other failure: the file is then as it was (AD-359).
    public var fileMayHaveText = false
    /// Why the text did not reach its destination, as History keeps it.
    public var deliveryIssue: String?
}

/// What stopping from Shortcuts or a command did. None of these is an error, so a shortcut
/// can always stop first (AD-360).
public enum DictationStopResult: Sendable, Equatable {
    case stopped, notRecording
    /// The microphone had captured nothing worth keeping yet.
    case cancelledBeforeRecording
}

/// What cancelling from Shortcuts or a command did (AD-360).
public enum DictationCancelResult: Sendable, Equatable {
    case cancelled, nothingToCancel
    /// The text was already pasted; Return is not pressed.
    case sendCancelled
}

/// What Transcribe is doing while a dictation has to wait for it (AD-365).
public enum TranscribeWork: Sendable, Equatable {
    case transcription, summary, modelDownload, recording, savingRecording
}

/// Wall-clock stages, in milliseconds. Preparation can overlap recording/ASR;
/// only preparationWaitMs belongs to the final refinement wait.
public struct DictationTimings: Sendable, Equatable {
    public var refinerSetupMs = 0
    public var modelPreparationMs = 0
    public var cliWarmupMs = 0
    public var promptPrefixMs = 0
    public var preparationWaitMs = 0
    public var refinementRequestMs = 0
    public var postProcessingMs = 0
    public var deliveryMs = 0
    public var historyMs = 0
    public var processingMs = 0
    public var stopToDeliveryMs: Int?
    /// Release to ⌘V posted, before the destination shows the text; nil when nothing was pasted.
    public var stopToPasteMs: Int?
    /// Looking again for a field just before delivery; near zero with a caret, nil when nothing looked.
    public var targetRefreshMs: Int?
    /// Shortcut acceptance to the first captured audio buffer; nil for
    /// file, review and retry processing.
    public var pressToCaptureMs: Int?
    /// Release to Return pressed after the paste (AD-104); nil without a send.
    public var stopToSubmitMs: Int?
    public init() {}
}

/// A failed recording kept in memory until the user retries or discards it.
public struct PendingRecording: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let createdAt: Date
    public let seconds: Double
    /// The failure shown with this recording's recovery actions.
    public internal(set) var issue: String
    /// Kept by History's retranscription sheet, not by a dictation.
    public let isReview: Bool
}

/// Glyvox never pastes into its own windows. Onboarding practice is the one
/// exception: its editor receives a dictation's final text through this channel,
/// so Try It completes only through the real pipeline.
@MainActor
public protocol PracticeDeliveryTarget: AnyObject {
    /// True when a dictation starting now is meant for the practice editor:
    /// Glyvox is active and that editor has keyboard focus.
    var acceptsDictation: Bool { get }
    /// Inserts the final text into the practice editor; false if it is gone.
    func insertDictation(_ text: String) -> Bool
}

/// Record -> transcribe -> (refine) -> dictionary -> insert -> history.
/// The LLM is best-effort: any failure or timeout falls back to the raw
/// transcript so dictation never blocks on a slow model.
///
/// This file declares the pipeline's state and shared helpers. Each stage lives
/// in an extension: `+Recording` (startup, capture and cancellation),
/// `+Processing` (ASR, refinement and post-processing), `+Delivery` (output and
/// the history tail), `+Recovery` (kept recordings, retries and review) and
/// `+History` (persistence and data maintenance). Members those files share are
/// internal to the module; the public API is unchanged.
@MainActor
@Observable
public final class DictationPipeline {
    public internal(set) var state: PipelineState = .idle
    public internal(set) var lastIssue: String?
    /// Failed recordings waiting for explicit retry or discard, oldest first.
    public var pendingRecordings: [PendingRecording] { recoveries.map(\.info) }
    public var hasRecoverableRecording: Bool { !recoveries.isEmpty }
    /// The newest dictation recovery: Home and the menu act on this one.
    public var latestPendingDictation: PendingRecording? { recoveries.last { !$0.info.isReview }?.info }
    public internal(set) var historyStorageError: String?
    public internal(set) var isSavingHistory = false
    /// A delivered dictation is still saving history and publishing its outcome.
    /// The next recording may already run; quit and data maintenance wait.
    public internal(set) var isFinishingDelivery = false
    var deliveryTail: Task<Void, Never>?
    var deliveryTailID: UUID?
    var historySaveTask: Task<Void, Never>?
    public internal(set) var isMaintainingData = false
    var maintenanceReason: String?
    /// Quitting was approved: the process ends soon, so no recording may begin (AD-327).
    public internal(set) var isQuitting = false
    /// The dictation that was being delivered at that moment.
    var deliveryAtQuit: Task<Void, Never>?
    public var isProcessingMedia = false
    public var isCapturingMeeting = false
    /// Tells the kinds of work behind those two flags apart. The app asks its own controllers.
    @ObservationIgnored public var describeTranscribeWork: (@MainActor () -> TranscribeWork?)?
    public internal(set) var previewText = ""
    /// While `previewEnabledForRecording`, a problem the live-text window shows.
    /// Without it, why this recording has no live text: the HUD shows that
    /// briefly as a notice and keeps the window closed.
    public internal(set) var previewIssue: String?
    public internal(set) var previewEnabledForRecording = false
    /// Said briefly over a recording that inserts text while macOS allows only some apps.
    /// Once per launch: Home keeps showing it.
    public internal(set) var accessReminder: String?
    var remindedAboutAccess = false
    /// Tests replace it; the recording check reads the same answer.
    var accessibilityAccess: () -> AccessibilityAccess = { .current }
    /// Profile and speech model whose missing live text the HUD already
    /// announced; cleared when a recording previews, so a later switch back
    /// announces it again.
    var previewNoticeShownFor: String?
    var previewSession: (any SpeechPreviewSession)?
    /// The session decodes with the recording's speech engine (AD-084).
    var previewUsesSpeechEngine = false
    /// AD-123: set when the session's live text becomes the recording's transcript.
    /// It keeps receiving the release grace and is handed to processing at stop.
    var previewBecomesTranscript = false
    /// Identifies the preview session whose callbacks may still update the HUD.
    var previewGeneration = UUID()
    public typealias PreviewBuilder = @Sendable (String, @escaping @Sendable (String) -> Void, @escaping @Sendable (String) -> Void) -> any SpeechPreviewSession
    let previewBuilder: PreviewBuilder
    /// AD-123: Apple Speech live text whose finalized results become the transcript
    /// when Apple Speech is the recording's own model in the same locale.
    let appleTranscriptPreviewBuilder: PreviewBuilder
    /// Live text from the recording's own loaded local model (AD-084).
    public typealias ModelPreviewBuilder = @Sendable (ModelPreviewRequest, @escaping @Sendable (String) -> Void, @escaping @Sendable (String) -> Void) -> any SpeechPreviewSession
    let modelPreviewBuilder: ModelPreviewBuilder
    /// The recording window's notice for a model that cannot preview; tests inject installation.
    let modelPreviewAvailability: @Sendable (ASRConfig) -> String?
    public internal(set) var reviewOutcome: DictationOutcome?
    public internal(set) var audioStorageError: String?
    public internal(set) var audioRevision = 0
    var reviewGeneration: UUID?
    struct OutputSnapshot: Sendable, Equatable {
        var destination: TextOutputDestination
        var scriptPath: String
        var insertionMethod: InsertionMethod
        /// The recording profile's own destination (AD-104); nil follows `destination`.
        var profileOutput: ProfileOutput? = nil

        /// Where this recording's text actually goes.
        var target: OutputTarget {
            switch profileOutput?.kind {
            case .cursor: .cursor
            case .copy: .copy
            case .file: .file(profileOutput?.filePath ?? "")
            case nil: destination == .cursor ? .cursor : .script
            }
        }
    }
    enum OutputTarget: Sendable, Equatable {
        case cursor, script, copy
        case file(String)

        /// The value History stores in `outputDestination`.
        var historyValue: String {
            switch self {
            case .cursor: TextOutputDestination.cursor.rawValue
            case .script: TextOutputDestination.script.rawValue
            case .copy: DictationRecord.copyDestination
            case .file: DictationRecord.fileDestination
            }
        }
    }
    struct RecordingSnapshot: Sendable, Equatable {
        let asr: ASRConfig
        let profile: RefinementProfile
        let llm: LLMConfig
        let microphone: MicrophonePreference
        let output: OutputSnapshot
        let baseRules: String
        let dictionary: [DictionaryEntry]
        let useAppContext: Bool
        /// The user's edited language notes (AD-164), captured with the base rules.
        var languageNotes: [String: String] = [:]
        /// The destination's bundle ID that chose `profile` (AD-080); nil without one.
        var profileApp: String? = nil
        /// Captured with the dictionary so a toggle mid-recording applies to the next one.
        var vocabularyBiasesOnDeviceSpeech = true
        /// What started the recording: a profile shortcut or the Edit shortcut (AD-104).
        var request = RecordingRequest()
        /// Send and flag choices captured at recording start (AD-104).
        var speed = SpeedOptions()
        /// Transcribe marks what a model could not finish; dictation fails there.
        var marksGaps = false
        /// Nobody waits to paste this text, so its refinement gets time for its length (AD-440).
        var refinesLongText = false
    }
    var recordingAtStart: RecordingSnapshot?
    let sendScript: @Sendable (String, String) async throws -> Void
    /// Adds a profile's text to its file (text, path template, app name). Production
    /// coordinates the write (`FileAppendDelivery.append`); tests inject a direct write
    /// so a pipeline deadline never waits on the system's file coordination daemon.
    let appendToFile: @Sendable (String, String, String?) async throws -> Void
    struct Recovery {
        var info: PendingRecording
        let samples: [Float]
        var context: AppContext
        var target: InsertionTarget?
        /// Belongs to History's review sheet, which shows the text itself.
        var reviewOnly: Bool
        /// Remove History cleared where this recording was going, so a retry only
        /// saves its text (AD-296).
        var savesOnly = false
        let output: OutputSnapshot
        /// The original destination app, so a retry resolves its app rule again.
        var profileApp: String? = nil
        /// A profile or Edit shortcut's request, so a retry uses the same profile.
        var request = RecordingRequest()
        /// The recording ended before the person did, at its limit or with its microphone.
        var isCutShort = false
    }
    var recoveries: [Recovery] = []
    /// The recovery an explicit retry is processing, keyed by its generation.
    var retryingRecovery: (token: UUID, id: UUID)?
    /// The last session that ended without any words, and whether its audio was kept (AD-266).
    var wordlessSession: (token: UUID, kept: Bool)?
    /// Gaps of the last review-only run with `marksGaps`.
    var reviewGaps: [TranscriptGap] = []
    /// A dictation waiting for its History row. The delivery tail keeps a reference
    /// to learn whether its own text was saved.
    @MainActor final class UnsavedDictation {
        let record: DictationRecord
        var samples: [Float]?
        /// The kept recording this text came from, released only once it is saved.
        let recoveryID: UUID?
        /// The saved row; nil until then.
        var recordID: Int64?

        init(_ record: DictationRecord, samples: [Float]?, recoveryID: UUID? = nil) {
            self.record = record
            self.samples = samples
            self.recoveryID = recoveryID
        }
    }
    var unsavedHistory: [UnsavedDictation] = []
    /// The user was told that History cannot be saved; false again once it can (AD-299).
    var saidHistoryIsUnsaved = false
    let historyDirectory: URL?
    public internal(set) var historyStore: HistoryStore?
    /// Grows whenever what History holds may have changed: it opened or closed, a dictation was
    /// saved or deleted, or a cleanup ended. Pages follow this and never `isSavingHistory`: a save
    /// that ends as soon as it began shows them no change at all (AD-354).
    public internal(set) var historyRevision = 0
    /// Told at once when a History that was closed at launch opens after all (AD-345).
    @ObservationIgnored public var onHistoryOpened: ((HistoryStore) -> Void)?
    public internal(set) var lastOutcome: DictationOutcome?
    var lastOutcomeGeneration: UUID?
    /// The saved row of `lastOutcome`; nil when it was not saved.
    var lastOutcomeRecordID: Int64?
    var lastSavedRecordID: Int64?
    /// Most recent input levels (0...1), oldest first. Drives the HUD waveform.
    public internal(set) var levelHistory: [Float] = []
    public static let levelHistoryLength = 22
    public internal(set) var recordingStartedAt: Date?
    /// Seconds from `recordingStartedAt` to the automatic stop, whatever sets it
    /// (AD-265); nil when nothing is recording.
    public internal(set) var recordingLimit: TimeInterval?
    /// Why the dictation being processed stopped by itself. Nil when the user stopped
    /// it, and for a retry of an older recording.
    public var limitStopNotice: String? { limitStop?.token == generation ? limitStop?.notice : nil }
    /// Delivery or a review closes the recording window. It opens again only for what the user
    /// cannot know: why a recording stopped by itself (AD-265) or misses a part (AD-298), that
    /// Paste did not paste (AD-278), where a text went after saving (AD-296, AD-299), or that a
    /// press during processing recorded nothing (AD-378).
    public var reopensRecordingWindow: Bool { isIncomplete(generation) || explainsAfterSaving || isExplainingIgnoredPress }
    /// Set while the delivery tail publishes such a notice.
    var explainsAfterSaving = false
    /// What saving told about a dictation after the next one had begun (AD-316). Shown once,
    /// when no dictation runs, the newer one has said its own and that has been read.
    struct UnsaidNotice {
        let dictation: UnsavedDictation
        /// Home lists it too; a History that cannot be saved has a card of its own there.
        let isIssue: Bool
        /// Nil once it no longer applies, such as after the text was saved.
        let text: @MainActor () -> String?
    }
    var unsaidNotices: [UnsaidNotice] = []
    @ObservationIgnored private var unsaidNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var lastMessageAt: TimeInterval?
    /// Which session failed. `lastIssue` may explain an earlier one, which a command must not report.
    @ObservationIgnored var lastFailure: (token: UUID, message: String)?
    /// Why a session had no transcript, as the engine or service reported it, for Transcribe.
    @ObservationIgnored var speechFailure: (token: UUID, error: any Error)?
    /// The recording window shows a message for five seconds and then fades.
    static let messageSeconds: TimeInterval = 5.5
    public internal(set) var lastRecordingDuration: TimeInterval = 0

    public var onStateChange: ((PipelineState) -> Void)?
    public var onRecordingBlocked: (() -> Void)?
    public var onOutcome: ((DictationOutcome) -> Void)?
    /// Delivery feedback precedes clipboard restoration and history persistence.
    /// Paste delivery requires read-back of the expected text in the original field.
    public var onOutputDelivered: (() -> Void)?
    /// A shortcut pressed while an earlier dictation is processed recorded nothing (AD-378).
    @ObservationIgnored public var onIgnoredPress: ((IgnoredPressEvent) -> Void)?
    /// A review cannot write anything until the user makes a choice.
    public var reviewBeforePaste: (@MainActor (DictationReview, [Float]) async -> DictationReview.Decision)?
    /// Installed only while an interactive reviewer can synchronously end its sheet.
    /// Keep the handler until its continuation resumes so repeated cancels cannot
    /// invalidate a decision already on its way back to the pipeline.
    @ObservationIgnored public var onKeepReviewDraft: (@MainActor () -> Void)?

    @discardableResult
    public func keepPendingReview() -> Task<Void, Never>? {
        guard let onKeepReviewDraft, let processingTask else { return nil }
        onKeepReviewDraft()
        return processingTask
    }

    /// Called with the LLM instance id that served a refinement.
    public var onLLMUsed: ((String, LLMConfig) -> Void)?
    /// Ensures the captured refinement model is ready. Starts during recording;
    /// final refinement joins the same preparation instead of repeating discovery.
    public var prepareRefinement: ((LLMConfig) async throws -> RefinementPreparationBackend)?
    /// When false the final text is not inserted anywhere (self-tests).
    public var insertionEnabled = true
    /// The frontmost app's bundle ID when a recording starts; nil for Glyvox
    /// itself. Only this identifier chooses an app's profile, never window content.
    public var frontmostBundleID: @MainActor () -> String? = {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        return app.bundleIdentifier
    }
    /// The name History and a file path's `{app}` show for a bundle ID (AD-159): the running
    /// app's own name, else its bundle's. Read locally; never part of a prompt.
    public var applicationName: @MainActor (String) -> String? = { bundleID in
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
            ?? DictationPipeline.appName(bundleID: bundleID)
    }
    /// Shift pressed while recording asks to send after delivery (AD-104).
    public internal(set) var sendLocked = false
    /// A short label the recording window shows while recording, such as the
    /// Edit shortcut's target; nil shows none.
    public internal(set) var recordingBadge: String?
    /// A confirmed paste is waiting out its cancel window before Return (AD-104).
    public internal(set) var isSendPending = false
    /// The delivered dictation keeps the recording window for a flag list or a
    /// send instead of fading at delivery (AD-104).
    public internal(set) var holdsRecordingWindow = false
    var sendCancelled = false
    /// The dictation for which Esc was held long enough while its text was being pasted (AD-384).
    @ObservationIgnored var unsentSession: UUID?
    /// Set from the first press that the dictation being processed ignored until that one ends (AD-378).
    var ignoredPress: IgnoredPress?
    /// Such a press while its shortcut is held and nobody knows yet whether it was only a tap.
    @ObservationIgnored var ignoredHold: (since: TimeInterval, isCovered: Bool, task: Task<Void, Never>)?
    @ObservationIgnored var ignoredPressExplainedAt: TimeInterval?
    /// The recording window says that Esc has to be held (AD-384).
    public internal(set) var showsCancelHint = false
    /// The recording window follows `showsCancelHint` by itself; hidden, it has to open first.
    @ObservationIgnored public var onCancelHintChange: (() -> Void)?
    /// The idle state being announced comes from holding Esc and leaves nothing behind.
    @ObservationIgnored public internal(set) var isDiscardingRecording = false
    /// Whether macOS has reported Esc as pressed and not yet as let go, which needs no permission.
    /// The app answers; without an answer nothing is discarded.
    @ObservationIgnored public var cancelKeyIsDown: @MainActor () -> Bool = { false }
    /// Runs while Esc is held.
    @ObservationIgnored var cancelHold: Task<Void, Never>?
    @ObservationIgnored var cancelHintTask: Task<Void, Never>?
    /// The recording during which Esc was only tapped.
    @ObservationIgnored var cancelHintSession: UUID?
    @ObservationIgnored var hasSpokenCancelHint = false
    /// The review panel is open; delivery has not begun.
    @ObservationIgnored var isReviewOpen = false
    /// The session whose limit notice already says that nothing after it was recorded.
    @ObservationIgnored var limitNoticeCoversSpeech: UUID?
    /// The session whose Shift lock was captured when its recording stopped.
    var sessionSendLock: (token: UUID, locked: Bool)?
    var shiftMonitor: Task<Void, Never>?
    /// The request of the recording being started or recorded.
    var activeRequest = RecordingRequest()
    /// Current modifier keys; tests inject a fake keyboard.
    public var modifierFlags: @MainActor () -> UInt64 = { CGEventSource.flagsState(.combinedSessionState).rawValue }
    /// Presses Return in the delivery's original field; tests inject it.
    var pressReturn: (@MainActor (InsertionTarget?) async -> Bool)?
    /// Local AD-104 counters; nil records nothing.
    public var metrics: SpeedMetricsStore?
    /// Onboarding practice's editor. Consulted only while practice runs.
    public weak var practiceTarget: (any PracticeDeliveryTarget)?

    let settings: AppSettings
    let dictionary: DictionaryStore
    let profiles: ProfileStore
    var history: HistoryStore? { historyStore }
    let factory: EngineFactory
    let recorder: any AudioRecording
    let contextReader: AppContextReader
    let insertText: ((String, InsertionMethod, InsertionTarget?) async -> InsertionResult)?
    let inserter: TextInserter

    var generation = UUID() { didSet { messageSubject = generation } }
    /// What the messages from now on are about: a dictation, or one press that was refused. VoiceOver
    /// reads a line once for each (AD-422).
    @ObservationIgnored public internal(set) var messageSubject = UUID()
    /// The ordinary result that `state` repeats before the explanation of an ignored press. It is
    /// shown, and not read.
    @ObservationIgnored public private(set) var quietResult: String?
    var releaseTask: Task<Void, Never>?
    @MainActor final class RefinementPreparation {
        let token: UUID
        var task: Task<any Refiner, Error>?
        /// Read while the person speaks, so nobody waits for it (AD-470).
        var pace: Task<RefinementPace?, Never>?
        var prefixTask: Task<Void, Never>?
        var setupMs = 0
        var modelMs = 0
        var cliMs = 0
        var prefixMs = 0
        var setupStarted: TimeInterval?
        var modelStarted: TimeInterval?
        var cliStarted: TimeInterval?
        var prefixStarted: TimeInterval?
        var setupDuration: Int { setupStarted.map { DictationPipeline.elapsed(since: $0) } ?? setupMs }
        var modelDuration: Int { modelStarted.map { DictationPipeline.elapsed(since: $0) } ?? modelMs }
        var cliDuration: Int { cliStarted.map { DictationPipeline.elapsed(since: $0) } ?? cliMs }
        var prefixDuration: Int { prefixStarted.map { DictationPipeline.elapsed(since: $0) } ?? prefixMs }
        init(token: UUID) { self.token = token }
    }
    @MainActor final class RefinementAttempt {
        var preparationWaitMs = 0
        var requestStarted: TimeInterval?
        var requestMs = 0
        var requestFinished = false
    }
    var refinementPreparation: RefinementPreparation?
    /// Keeps the session's local speech engine out of idle unloading.
    var speechSessionPin: (token: UUID, pin: UUID)?
    var stopRequestedAt: TimeInterval?
    /// One recording request's press-to-capture measurement.
    struct CaptureLatency {
        let token: UUID
        let acceptedAt: TimeInterval
        var pressToCaptureMs: Int?
        var engineID: String?
    }
    var captureLatency: CaptureLatency?
    /// The kept-audio memory bound; tests shorten it.
    var keptAudioBudgetSeconds = DictationPipeline.maximumPendingRecordingSeconds
    /// A provider's effective recording limit for the saved setting; tests shorten it.
    var recordingLimitSeconds: (Int, ASRProviderKind) -> Int = { SpeechInputLimits.recordingSeconds($0, for: $1) }
    var minimumRecordingWithinBudget = DictationPipeline.minimumBudgetedRecordingSeconds
    /// The session that stopped by itself, at its recording limit or because the person left
    /// the Mac (AD-330), with the reason to show.
    var limitStop: (token: UUID, notice: String)?
    /// The Mac is locked, asleep or shows another user, so nothing may open the microphone (AD-335, AD-339).
    @ObservationIgnored public var hasPersonLeft: @MainActor () -> Bool = { false }
    /// The session that was under way when the person last left the Mac. It never sends.
    @ObservationIgnored var sessionLeft: UUID?
    /// Apps where a missing automatic send was already explained since launch (AD-360).
    @ObservationIgnored var explainedUnsentApps: Set<String> = []
    /// The session whose microphone fell silent for a while, with the notice to show (AD-298).
    var captureGap: (token: UUID, notice: String)?

    /// What the recording itself lost, in one notice: it stopped by itself, misses a part, or both.
    func recordingNotice(for token: UUID) -> String? {
        let notices = [limitStop, captureGap].compactMap { $0?.token == token ? $0?.notice : nil }
        return notices.isEmpty ? nil : notices.joined(separator: "\n")
    }
    /// The speech may miss words, so it is never sent and never replaces selected text.
    func isIncomplete(_ token: UUID) -> Bool { limitStop?.token == token || captureGap?.token == token }
    func clearRecordingNotice(for token: UUID) {
        if limitStop?.token == token { limitStop = nil }
        if captureGap?.token == token { captureGap = nil }
    }
    static func captureGapNotice(_ seconds: TimeInterval) -> String {
        String(localized: "The microphone cut out for about \(Int(seconds.rounded())) seconds. Anything you said then wasn’t recorded.", bundle: .module)
    }
    /// The shortest gap worth a notice.
    static let captureGapNoticeSeconds: TimeInterval = 1
    /// The session whose capture started before its recording state, while the
    /// destination and app context are being read.
    var startingCapture: UUID?
    /// When that capture began (system uptime), so a hold released meanwhile
    /// knows how much speech it already holds.
    var startingCaptureStartedAt: TimeInterval?
    /// A hold released after capture began but before the destination was
    /// captured: the session processes its audio up to the release once the
    /// recording state begins, instead of discarding the speech.
    var pendingStartupStop: (token: UUID, releasedAt: TimeInterval)?
    /// Delivery is waiting for an earlier unverified paste's receiver window, or for the app
    /// whose copy it replaces, and has written nothing yet, so it can still be cancelled.
    var deliveryAwaitingClipboard = false
    /// While refinement runs and while its text is compared with the speech, saves the words
    /// already known as not delivered (AD-264).
    /// `cancel` calls it at once, so nothing can quit or clear History in between.
    var keepCancelledText: (token: UUID, save: @MainActor () -> Void)?
    /// Runs before texts are compared; tests hold a dictation there.
    @ObservationIgnored var comparisonStarts: (@MainActor () async -> Void)?
    /// A delivery has begun writing; its outcome must be recorded, so cancel waits.
    var deliveryCommitted: Bool { state == .inserting && !deliveryAwaitingClipboard }
    var insertionTargetAtStart: InsertionTarget?
    /// The recording was started for onboarding practice's own editor.
    var practiceDeliveryAtStart = false
    /// How cursor delivery treats one processing run.
    enum DeliveryPolicy {
        /// Paste into the captured target; a caretless editor may be sent unverified.
        case normal
        /// An explicit retry: verified targets only, otherwise copy.
        case retry
        /// Onboarding practice's own editor.
        case practice
        /// Retries during practice never paste or run a script.
        case copyOnly
        /// Retries after Remove History: the text goes to History and nowhere else (AD-296).
        case historyOnly
    }
    var contextAtStart: AppContext = .empty
    var processingTask: Task<Void, Never>?
    /// Returns a failure or notice to idle; replaced whenever the state changes.
    var resetTask: Task<Void, Never>?
    static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "pipeline")
    var autoStopTask: Task<Void, Never>?
    var stopping = false
    var recordingRequest: Task<Void, Never>?
    /// The start that waits for its speech model. `state` still says so afterwards, until recording begins.
    var loadingModelFor: UUID?
    /// Starts that gave up waiting while their model goes on loading (AD-360).
    var continuedModelLoads: [UUID: Task<Void, Never>] = [:]
    /// Bounds a start from Shortcuts or a command; tests decide when it runs out.
    @ObservationIgnored var automationStartSleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    /// Stays the same from the press until the dictation ends; cancelling or a new one changes it.
    public internal(set) var recordingRequestID = UUID()
    let recordingPreflight: (@MainActor (ASRConfig, LLMConfig, Bool, MicrophonePreference, Bool) async throws -> Void)?
    /// Replaces the engine checks for queued files: fixtures and isolated data
    /// never read real credentials or model folders.
    @ObservationIgnored public var mediaPreflight: (@MainActor (ASRConfig, LLMConfig, Bool) async throws -> Void)?
    /// Injected by tests of the time that a command waits for a dictation.
    @ObservationIgnored var savedTranscriptionSleep: @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep
    public var speechConfig: ASRConfig { settings.speechConfig(for: profiles.activeProfile) }
    let requestMicrophoneAccess: @Sendable () async -> Bool

    public init(
        settings: AppSettings,
        dictionary: DictionaryStore,
        profiles: ProfileStore,
        history: HistoryStore?,
        historyDirectory: URL? = nil,
        factory: EngineFactory,
        recorder: any AudioRecording = AudioRecorder(),
        previewBuilder: PreviewBuilder? = nil,
        appleTranscriptPreviewBuilder: PreviewBuilder? = nil,
        modelPreviewBuilder: ModelPreviewBuilder? = nil,
        modelPreviewAvailability: @escaping @Sendable (ASRConfig) -> String? = { ModelSpeechPreview.recordingNotice(for: $0) },
        contextReader: AppContextReader? = nil,
        inserter: TextInserter? = nil,
        insertText: ((String, InsertionMethod, InsertionTarget?) async -> InsertionResult)? = nil,
        sendScript: @escaping @Sendable (String, String) async throws -> Void = { try await ScriptDelivery.send(text: $0, to: $1) },
        appendToFile: @escaping @Sendable (String, String, String?) async throws -> Void = { try await FileAppendDelivery.append($0, template: $1, app: $2) },
        recordingPreflight: (@MainActor (ASRConfig, LLMConfig, Bool, MicrophonePreference, Bool) async throws -> Void)? = nil,
        requestMicrophoneAccess: @escaping @Sendable () async -> Bool = { await AudioRecorder.requestMicrophoneAccess() }
    ) {
        self.settings = settings
        self.dictionary = dictionary
        self.profiles = profiles
        self.historyStore = history
        self.historyDirectory = historyDirectory
        if history == nil && historyDirectory != nil { historyStorageError = Self.unopenedHistoryNotice }
        self.factory = factory
        self.recorder = recorder
        self.previewBuilder = previewBuilder ?? { SpeechPreview.start(locale: $0, onText: $1, onIssue: $2) }
        // A test that injects only the display builder keeps using it for Apple Speech.
        self.appleTranscriptPreviewBuilder = appleTranscriptPreviewBuilder ?? previewBuilder
            ?? { SpeechPreview.startTranscript(locale: $0, onText: $1, onIssue: $2) }
        self.modelPreviewAvailability = modelPreviewAvailability
        self.modelPreviewBuilder = modelPreviewBuilder ?? { request, onText, onIssue in
            // AD-123: cloud models stream to their provider's real-time API.
            if !request.asr.kind.isLocal {
                return factory.cloudLiveTranscript(request, onText: onText, onIssue: onIssue)
            }
            return ModelSpeechPreview.start(decode: ModelSpeechPreview.decoder(factory: factory, request: request),
                                     finals: ModelSpeechPreview.finals(factory: factory, request: request),
                                     onText: onText, onIssue: onIssue)
        }
        self.contextReader = contextReader ?? AppContextReader()
        self.inserter = inserter ?? TextInserter()
        self.insertText = insertText
        self.sendScript = sendScript
        self.appendToFile = appendToFile
        self.requestMicrophoneAccess = requestMicrophoneAccess
        self.recordingPreflight = recordingPreflight
    }

    public var isRecording: Bool { state == .recording }
    /// Also while a start still looks for its destination, before `state` says that it records.
    public var microphoneIsOpen: Bool { isRecording || startingCapture != nil }
    /// Work outside dictation that excludes a new recording.
    var exclusiveWorkReason: String? {
        if isQuitting { return String(localized: "Glyvox is quitting. Open it again to dictate.", bundle: .module) }
        if isMaintainingData {
            return maintenanceReason ?? String(localized: "Recording is unavailable while Glyvox manages its data.", bundle: .module)
        }
        return switch transcribeWork {
        case .recording: String(localized: "Stop the audio recording in Transcribe before dictating.", bundle: .module)
        case .savingRecording: String(localized: "Wait for the recording to be saved before dictating.", bundle: .module)
        case .transcription: String(localized: "Wait for the media transcription to finish before dictating.", bundle: .module)
        case .summary: String(localized: "Wait for the summary to finish before dictating, or cancel it in Transcribe.", bundle: .module)
        case .modelDownload: String(localized: "Wait for the model download to finish before dictating.", bundle: .module)
        case nil: nil
        }
    }
    public var transcribeWork: TranscribeWork? {
        guard isCapturingMeeting || isProcessingMedia else { return nil }
        return describeTranscribeWork?() ?? (isCapturingMeeting ? .recording : .transcription)
    }
    /// Whether queued files may run. Everything the user starts comes first, and a
    /// delivered dictation finishes saving before the queue takes the engine back.
    /// Practice ignores the chosen profile's setup, so no batch runs through it.
    public var allowsQueuedMedia: Bool {
        !isBusy && !isFinishingDelivery && !isSavingHistory && !settings.isOnboardingPractice
    }
    public var isBusy: Bool { isProcessingMedia || isBusyBesidesMedia }
    /// Busy with more than a transcription in Transcribe.
    public var isBusyBesidesMedia: Bool { isMaintainingData || isCapturingMeeting || state.isBusy || recordingRequest != nil }

    public func dismissIssue() { lastIssue = nil }

    // MARK: - Shared helpers

    static func elapsed(since start: TimeInterval) -> Int {
        Int(max(0, ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    func isCurrent(_ token: UUID) -> Bool { generation == token && !Task.isCancelled }

    func set(_ new: PipelineState) {
        resetTask?.cancel()
        resetTask = nil
        let dueBefore = ignoredPress?.counts == true
        let shown = explainingIgnoredPress(new)
        if case .notice(let result, requiresAttention: false) = new, shown != new { quietResult = result } else { quietResult = nil }
        state = shown
        switch shown {
        case .failed, .notice: lastMessageAt = clock.uptime()
        default: break
        }
        onStateChange?(shown)
        if !shown.isBusy, ignoredPress?.waitsForSave != true || shown != .idle { ignoredPress = nil }
        if shown == .idle { sayUnsaidNotices() }
        guard shown != new else { return }
        if new == .idle { resetLater(after: 3) }
        if dueBefore { onIgnoredPress?(.explained(Self.ignoredPressNotice)) }
    }

    /// Waits for the message before it, and at least for the work under way: a failure often
    /// follows right after the idle state and would replace the explanation at once.
    func sayUnsaidNotices() {
        unsaidNoticeTask?.cancel()
        unsaidNoticeTask = nil
        guard !unsaidNotices.isEmpty else { return }
        let wait = lastMessageAt.map { $0 + Self.messageSeconds * resetDelayScale - clock.uptime() } ?? 0
        unsaidNoticeTask = Task { [weak self, clock] in
            if wait > 0 { await clock.sleep(wait) }
            guard !Task.isCancelled else { return }
            await self?.showUnsaidNotices()
        }
    }

    private var canShowUnsaidNotices: Bool {
        state == .idle && recordingRequest == nil && !isFinishingDelivery && !isMaintainingData
    }

    private func showUnsaidNotices() async {
        // Whoever copied the text has found it already. Anything that is not known in a second is
        // somebody else's, and the message matters more (AD-447).
        guard canShowUnsaidNotices, let copied = await inserter.copiedTexts(within: 1),
              !Task.isCancelled, canShowUnsaidNotices else { return }
        let notices = unsaidNotices.filter { !copied.contains($0.dictation.record.finalText) }
        unsaidNotices = []
        var texts: [String] = []
        var issues: [String] = []
        for notice in notices {
            guard let text = notice.text() else { continue }
            // The newest dictation is the one people have in mind, so name this one by the
            // time History shows.
            let time = Self.timeOfDay(notice.dictation.record.createdAt)
            let named = String(localized: "Earlier dictation (\(time)): \(text)", bundle: .module)
            guard !texts.contains(named) else { continue }
            texts.append(named)
            if notice.isIssue { issues.append(named) }
        }
        guard !texts.isEmpty else { return }
        if lastIssue == nil, !issues.isEmpty { lastIssue = issues.joined(separator: "\n") }
        let notice = texts.joined(separator: "\n")
        explainsAfterSaving = true
        defer { explainsAfterSaving = false }
        set(.notice(notice, requiresAttention: true))
        resetLater(after: 3)
    }

    /// The 24-hour clock in every language, as the app's `ClockTime` writes it in History.
    static func timeOfDay(_ date: Date) -> String {
        var components = Locale.Components(locale: .current)
        components.hourCycle = .zeroToTwentyThree
        return date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(Locale(components: components)))
    }

    /// `openRecovery` shows Home when this failure kept audio for retry.
    func fail(_ message: String, openRecovery: Bool = false) {
        lastIssue = message
        lastFailure = (generation, message)
        set(.failed(message))
        if openRecovery { onRecordingBlocked?() }
        resetLater(after: 4)
    }

    /// Scales notice and failure reset timers; tests shorten them instead of
    /// waiting seconds in real time.
    var resetDelayScale: Double = 1

    /// The time behind recording limits, the release grace, send windows and notice resets.
    /// Tests replace it, so a sequence of steps always runs the same way (AD-316).
    struct Clock {
        /// Seconds since the Mac started, not counting sleep.
        var uptime: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var date: @MainActor () -> Date = { Date() }
        /// Returns early when its task is cancelled.
        var sleep: @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    }
    var clock = Clock()
    /// Writes one dictation to History off the main actor; tests make it slow or fail.
    var saveToHistory: @Sendable (HistoryStore, DictationRecord, [Float]?) async throws -> DictationRecord = { store, record, samples in
        try await Task.detached { try store.save(record, samples: samples) }.value
    }

    /// An earlier timer must not clear a newer failure or notice.
    func resetLater(after seconds: Double) {
        let delay = seconds * resetDelayScale
        resetTask = Task { [weak self, clock] in
            await clock.sleep(delay)
            guard !Task.isCancelled else { return }
            self?.set(.idle)
        }
    }

    /// Shared with iOS through `ApproximateWordCount`.
    nonisolated static func approximateWordCount(_ text: String) -> Int {
        ApproximateWordCount.of(text)
    }
}

#endif
