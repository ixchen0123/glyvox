#if os(macOS)
import AppKit
import ApplicationServices
import Synchronization
@testable import GlyvoxCore

/// One thing a person, their Mac or a service does while dictating. Prints as the Swift that
/// makes it, so a failing sequence can be pasted into a test.
enum SequenceStep: Equatable, CustomStringConvertible {
    enum Load: Equatable { case ready, fails }
    /// `neverAnswers` is a system that says nothing until the time limit of Apple Speech ends the wait (AD-407).
    /// `unsure` are words of which the model was unsure about one.
    enum Speech: Equatable { case words, unsure, nothing, fails, neverAnswers }
    enum Refinement: Equatable { case words, fails, timesOut }
    enum Output: Equatable, CaseIterable { case cursor, copy, script, file }
    enum Which: Equatable { case oldest, newest }
    /// What the person does while Glyvox waits for contents that are produced only when it reads them.
    enum WhileReading: Equatable { case nothing, switches, copies }
    enum Answer: Equatable { case paste, draft }

    // Shortcuts. `press` and `release` are Hold; `toggle` is one press in Toggle; `cancel` is the
    // menu's Cancel, which needs no hold.
    case press, release, toggle, cancel, shift
    // Esc goes down and comes up.
    case escDown, escUp
    case wait(Double)
    // The microphone.
    case room(silent: Bool), cutsOut(Double), interrupt, microphone(works: Bool)
    // Apps: 0 and 1 show their caret, 2 draws its own text, 3 has no text field.
    // `replacesClipboard` is another app that copies something as soon as ⌘V is posted.
    // `copiesLate` copies from an app that produces the contents only when somebody reads them (AD-444).
    // `copiesUnanswered` copies from one that hangs and says nothing until `copyAnswers` (AD-447); `textToo`
    // is a copy whose text is there at once and only its picture is not.
    case leave, arrive(Int), type, pastes(arrive: Bool), userCopies, copiesLate(WhileReading), replacesClipboard(Bool)
    case copiesUnanswered(textToo: Bool), copyAnswers
    // The Mac is locked, sleeps or shows another user until it wakes to the person. `command` is
    // Apple Shortcuts or `glyvox` starting a dictation meanwhile.
    case sleeps, wakes, command
    // Services. `stubborn` engines ignore cancellation. `appleSpeech` is an engine with a time limit.
    case unload, load(Load), speech(Speech), refinement(Refinement), stubborn(Bool), appleSpeech(Bool)
    // The words are known and compared before they are pasted (AD-403). Slow comparisons wait until
    // `compared` ends the one that has waited longest.
    case slowComparison(Bool), compared
    // Optional Review before pasting: on or off, and the person's answer to its panel (AD-190).
    case checksFirst(Bool), answer(Answer)
    // Settings.
    case refines(Bool), output(Output), outputs(work: Bool), sendsWithShift(Bool)
    // History and kept recordings.
    case history(works: Bool), historySlow(Bool), saveAgain
    case retry(Which), discard(Which), remove(DataCleanupScope), copyLast
    case review, closeReview, quit

    var description: String {
        switch self {
        case .press: ".press"
        case .release: ".release"
        case .toggle: ".toggle"
        case .cancel: ".cancel"
        case .shift: ".shift"
        case .escDown: ".escDown"
        case .escUp: ".escUp"
        case .wait(let seconds): ".wait(\(seconds))"
        case .room(let silent): ".room(silent: \(silent))"
        case .cutsOut(let seconds): ".cutsOut(\(seconds))"
        case .interrupt: ".interrupt"
        case .microphone(let works): ".microphone(works: \(works))"
        case .leave: ".leave"
        case .arrive(let place): ".arrive(\(place))"
        case .type: ".type"
        case .pastes(let arrive): ".pastes(arrive: \(arrive))"
        case .userCopies: ".userCopies"
        case .copiesLate(let meanwhile): ".copiesLate(.\(meanwhile))"
        case .replacesClipboard(let on): ".replacesClipboard(\(on))"
        case .copiesUnanswered(let textToo): ".copiesUnanswered(textToo: \(textToo))"
        case .copyAnswers: ".copyAnswers"
        case .sleeps: ".sleeps"
        case .wakes: ".wakes"
        case .command: ".command"
        case .unload: ".unload"
        case .load(let answer): ".load(.\(answer))"
        case .speech(let answer): ".speech(.\(answer))"
        case .refinement(let answer): ".refinement(.\(answer))"
        case .stubborn(let on): ".stubborn(\(on))"
        case .appleSpeech(let on): ".appleSpeech(\(on))"
        case .slowComparison(let on): ".slowComparison(\(on))"
        case .compared: ".compared"
        case .checksFirst(let on): ".checksFirst(\(on))"
        case .answer(let answer): ".answer(.\(answer))"
        case .refines(let on): ".refines(\(on))"
        case .output(let output): ".output(.\(output))"
        case .outputs(let work): ".outputs(work: \(work))"
        case .sendsWithShift(let on): ".sendsWithShift(\(on))"
        case .history(let works): ".history(works: \(works))"
        case .historySlow(let slow): ".historySlow(\(slow))"
        case .saveAgain: ".saveAgain"
        case .retry(let which): ".retry(.\(which))"
        case .discard(let which): ".discard(.\(which))"
        case .remove(let scope): ".remove(.\(scope))"
        case .quit: ".quit"
        case .copyLast: ".copyLast"
        case .review: ".review"
        case .closeReview: ".closeReview"
        }
    }
}

extension SequenceStep {
    /// What a batch of sequences has to do at least once.
    enum Kind: String, CaseIterable {
        case press, release, toggle, cancel, shift, escDown, escUp, wait, room, cutsOut, interrupt, microphone, leave, arrive, type, pastes, userCopies, copiesLate, replacesClipboard, sleeps, wakes, command
        case copiesUnanswered, copiesPartlyUnanswered, copyAnswers
        case unload, loadReady, loadFails, speechWords, speechUnsure, speechNothing, speechFails, speechNeverAnswers, appleSpeech, refinementWords, refinementFails, refinementTimesOut, stubborn, slowComparison, compared, checksFirst, answerPaste, answerDraft
        case refines, outputCursor, outputCopy, outputScript, outputFile, outputs, sendsWithShift, history, historySlow, saveAgain
        case retryNewest, retryOldest, discardNewest, discardOldest, removeHistory, removeAudio, removeBoth, copyLast, review, closeReview, quit
    }

    var kind: Kind {
        switch self {
        case .press: .press
        case .release: .release
        case .toggle: .toggle
        case .cancel: .cancel
        case .shift: .shift
        case .escDown: .escDown
        case .escUp: .escUp
        case .wait: .wait
        case .room: .room
        case .cutsOut: .cutsOut
        case .interrupt: .interrupt
        case .microphone: .microphone
        case .leave: .leave
        case .arrive: .arrive
        case .type: .type
        case .pastes: .pastes
        case .userCopies: .userCopies
        case .copiesLate: .copiesLate
        case .replacesClipboard: .replacesClipboard
        case .copiesUnanswered(let textToo): textToo ? .copiesPartlyUnanswered : .copiesUnanswered
        case .copyAnswers: .copyAnswers
        case .sleeps: .sleeps
        case .wakes: .wakes
        case .command: .command
        case .unload: .unload
        case .load(.ready): .loadReady
        case .load(.fails): .loadFails
        case .speech(.words): .speechWords
        case .speech(.unsure): .speechUnsure
        case .speech(.nothing): .speechNothing
        case .speech(.fails): .speechFails
        case .speech(.neverAnswers): .speechNeverAnswers
        case .appleSpeech: .appleSpeech
        case .refinement(.words): .refinementWords
        case .refinement(.fails): .refinementFails
        case .refinement(.timesOut): .refinementTimesOut
        case .stubborn: .stubborn
        case .slowComparison: .slowComparison
        case .compared: .compared
        case .checksFirst: .checksFirst
        case .answer(.paste): .answerPaste
        case .answer(.draft): .answerDraft
        case .refines: .refines
        case .output(.cursor): .outputCursor
        case .output(.copy): .outputCopy
        case .output(.script): .outputScript
        case .output(.file): .outputFile
        case .outputs: .outputs
        case .sendsWithShift: .sendsWithShift
        case .history: .history
        case .historySlow: .historySlow
        case .saveAgain: .saveAgain
        case .retry(.newest): .retryNewest
        case .retry(.oldest): .retryOldest
        case .discard(.newest): .discardNewest
        case .discard(.oldest): .discardOldest
        case .remove(.history): .removeHistory
        case .remove(.audio): .removeAudio
        case .remove: .removeBoth
        case .copyLast: .copyLast
        case .review: .review
        case .closeReview: .closeReview
        case .quit: .quit
        }
    }
}

/// A rule of `PipelineSequenceWorld` that a sequence broke.
struct SequenceViolation: Error, Equatable {
    enum Rule: String {
        /// Words a person said are in History, waiting to be saved, or kept as audio.
        case wordsSurvive
        /// One recording reaches a destination at most once, and only the one it was made for.
        case deliveredOnce, rightDestination
        /// Nothing is pasted or sent behind the lock screen.
        case nothingWhileAway
        /// The microphone is open only while recording or finding the destination, and closes
        /// when the person leaves.
        case microphoneCloses
        /// The Mac's other sounds are muted only while the microphone records (AD-457).
        case soundReturns
        /// Work ends: nothing stays busy, and an idle pipeline holds nothing of a session.
        case workEnds, leavesNothingBehind
        /// At most three kept dictations within the memory limit.
        case keptAudioIsBounded
        /// A recording that did not do what was asked says why.
        case failureIsExplained
        /// A press that a dictation still being processed ignored is explained once, and only that (AD-378).
        case ignoredPressIsExplained
        /// A message stays for its five seconds unless the person does something.
        case messagesCanBeRead
        /// Where a message says the text is, that very text is.
        case guidanceIsTrue
        /// Only the person, the limit, the time, sleep or the microphone ends a recording.
        case recordingContinues
        /// Esc cancels the dictation it was pressed for once it was held for 0.8 seconds and
        /// a moment for a late release, never earlier, and the recording window says so after a shorter press (AD-384).
        /// Return waits until it is let go, and nothing says that words which were kept are gone.
        case escIsHeld
        /// History has one row per recording, and it tells the truth about the delivery.
        case historyIsTrue
        /// After Remove History a kept recording goes nowhere but History.
        case removedStaysPrivate
        /// Glyvox never loses what the person copied, or leaves delivered text on the clipboard.
        case clipboardReturns
        /// Return follows a paste at most once, and never a recording that misses words.
        case sendsSafely
        /// Text to check is neither pasted nor copied before the person chose Paste, and never sent. Then it
        /// arrives while its app is as it was (AD-445).
        case answerIsFollowed
    }
    let rule: Rule
    let detail: String
}

/// Holds asynchronous work until a test answers it.
final class SequenceGate<Value: Sendable>: Sendable {
    private struct State {
        var waiting: [(id: UUID, continuation: CheckedContinuation<Value, any Error>)] = []
        /// Answers at once while set. Read together with the list: a call must not decide to
        /// wait after the last answer was given.
        var always: Value?
    }
    private let state = Mutex(State())
    var count: Int { state.withLock { $0.waiting.count } }

    init(always: Value? = nil) { state.withLock { $0.always = always } }

    /// `whenCancelled` is a late answer: it comes once nobody waits for it any more.
    func wait(ignoringCancellation: Bool = false, whenCancelled late: Value? = nil) async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer = state.withLock { state in
                    if state.always == nil { state.waiting.append((id, continuation)) }
                    return state.always
                }
                if let answer { return continuation.resume(returning: answer) }
                if Task.isCancelled, late != nil || !ignoringCancellation { cancel(id, answering: late) }
            }
        } onCancel: { if late != nil || !ignoringCancellation { cancel(id, answering: late) } }
    }

    private func cancel(_ id: UUID, answering late: Value?) {
        let found = state.withLock { state in
            state.waiting.firstIndex { $0.id == id }.map { state.waiting.remove(at: $0).continuation }
        }
        if let late { found?.resume(returning: late) } else { found?.resume(throwing: CancellationError()) }
    }

    /// Answers the call that has waited longest.
    func answer(_ result: Result<Value, any Error>) {
        state.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst().continuation }?.resume(with: result)
    }

    /// Answers everyone from now on, or makes them wait again.
    func answersAlways(_ value: Value?) {
        let released = state.withLock { state in
            state.always = value
            guard value != nil else { return [] as [CheckedContinuation<Value, any Error>] }
            defer { state.waiting = [] }
            return state.waiting.map(\.continuation)
        }
        if let value { released.forEach { $0.resume(returning: value) } }
    }
}

/// Time that moves only when a test says so.
@MainActor
final class SequenceClock {
    private(set) var now: TimeInterval = 1_000
    private let origin = ContinuousClock.now
    private var sleepers: [(id: UUID, deadline: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []

    var instant: ContinuousClock.Instant { origin.advanced(by: .seconds(now - 1_000)) }
    var next: TimeInterval? { sleepers.map(\.deadline).min() }

    func sleep(_ seconds: TimeInterval) async {
        guard seconds > 0, !Task.isCancelled else { return }
        let id = UUID()
        let deadline = now + seconds
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume() } else { sleepers.append((id, deadline, continuation)) }
            }
        } onCancel: { Task { @MainActor in self.wake { $0 == id } } }
    }

    func sleep(until instant: ContinuousClock.Instant) async {
        let left = self.instant.duration(to: instant).components
        await sleep(Double(left.seconds) + Double(left.attoseconds) / 1e18)
    }

    func advance(to time: TimeInterval) { now = max(now, time) }

    /// Wakes the earliest sleeper that is due; false when none is.
    func wakeNext() -> Bool {
        guard let first = sleepers.min(by: { $0.deadline < $1.deadline }), first.deadline <= now + 1e-6 else { return false }
        wake { $0 == first.id }
        return true
    }

    private func wake(_ matches: (UUID) -> Bool) {
        let due = sleepers.filter { matches($0.id) }
        sleepers.removeAll { matches($0.id) }
        due.forEach { $0.continuation.resume() }
    }
}

/// Each recording holds its own number, so an engine, a paste and a kept recording can all be
/// traced back to what was said.
enum SequenceWords {
    static func samples(_ number: Int, seconds: Double, silent: Bool) -> [Float] {
        [Float](repeating: silent ? Float(number) * 1e-6 : 0.1 + Float(number) * 1e-3, count: max(0, Int((seconds * 16_000).rounded())))
    }
    static func number(_ samples: [Float]) -> Int? {
        samples.first.map { Int((($0 < 0.05 ? $0 * 1e6 : ($0 - 0.1) * 1e3)).rounded()) }
    }
    static func marker(_ number: Int) -> String { "number \(number) of" }
    static func raw(_ number: Int) -> String { "please add \(marker(number)) the list to our notes" }
    static func refined(_ number: Int) -> String { "Please add \(marker(number)) the list to our notes." }
}

/// Unchecked: used only by the main-actor pipeline under test.
final class SequenceRecorder: AudioRecording, @unchecked Sendable {
    var levelHandler: (@Sendable (Float) -> Void)?
    var samplesHandler: (@Sendable ([Float]) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    private(set) var isRecording = false
    /// When the open input delivers nothing.
    private var outages: [(from: TimeInterval, to: TimeInterval)] = []
    var missedSeconds: TimeInterval { outages.reduce(0) { $0 + max(0, min(stoppedAt ?? time(), $1.to) - $1.from) } }
    private var stoppedAt: TimeInterval?
    private(set) var number = 0
    private(set) var startedAt: TimeInterval = 0
    /// Seconds of audio in each finished recording.
    private(set) var captured: [Int: Double] = [:]
    private(set) var missed: [Int: Double] = [:]
    var works = true
    var isSilent = false
    private(set) var silent: Set<Int> = []
    let time: () -> TimeInterval

    init(time: @escaping () -> TimeInterval) { self.time = time }

    func start(microphone: MicrophonePreference) throws {
        guard !isRecording else { throw AudioRecorderError.alreadyRecording }
        guard works else { throw AudioRecorderError.formatUnavailable }
        isRecording = true
        number += 1
        startedAt = time()
        outages = []
        stoppedAt = nil
        if isSilent { silent.insert(number) }
    }

    func miss(_ seconds: Double) { if isRecording { outages.append((time(), time() + seconds)) } }

    func stop() -> [Float] {
        guard isRecording else { return [] }
        close()
        return SequenceWords.samples(number, seconds: captured[number] ?? 0, silent: silent.contains(number))
    }

    /// Audio thrown away counts as captured too: otherwise nobody would notice that it is gone.
    func cancel() { if isRecording { close() } }

    private func close() {
        isRecording = false
        stoppedAt = time()
        captured[number] = max(0, time() - startedAt - missedSeconds)
        missed[number] = missedSeconds
    }
}

final class SequenceSpeech: Transcriber {
    let id: String
    let ready = Locked(true)
    let stubborn = Locked(false)
    let loads = SequenceGate<Void>()
    let decodes = SequenceGate<SequenceStep.Speech>()
    /// Seconds of audio in each request.
    let heard = Locked<[Double]>([])
    /// Whether the production time limit of Apple Speech applies, and how many limits run.
    let isLimited = Locked(false)
    let limits = Locked(0)
    private let clock: SequenceClock

    init(id: String, clock: SequenceClock) { (self.id, self.clock) = (id, clock) }
    func isReady() async -> Bool { ready.value }
    func prepare() async throws {
        guard !ready.value else { return }
        try await loads.wait(ignoringCancellation: stubborn.value)
        ready.value = true
    }
    func unload() async { ready.value = false }
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard let number = SequenceWords.number(samples) else { throw TranscriberError.emptyAudio }
        heard.withLock { $0.append(Double(samples.count) / 16_000) }
        guard isLimited.value else { return try await decode(number, whenCancelled: nil) }
        // An engine that ignores cancellation says its words after the limit or the person ended it.
        let late: SequenceStep.Speech? = stubborn.value ? .words : nil
        return try await AppleSpeechTranscriber(locale: "sequence", sleep: { [clock, limits] seconds in
            await Self.sleep(seconds, on: clock, counting: limits)
        }, recognizer: { _ in try await self.decode(number, whenCancelled: late) }).transcribe(samples: samples, hints: hints)
    }

    /// Counted on the main actor together with the sleep, so a limit that counts can end.
    @MainActor private static func sleep(_ seconds: TimeInterval, on clock: SequenceClock, counting limits: Locked<Int>) async {
        limits.withLock { $0 += 1 }
        await clock.sleep(seconds)
        limits.withLock { $0 -= 1 }
    }

    private func decode(_ number: Int, whenCancelled late: SequenceStep.Speech?) async throws -> Transcript {
        switch try await decodes.wait(ignoringCancellation: stubborn.value, whenCancelled: late) {
        case .words: return Transcript(text: SequenceWords.raw(number), engine: id, latencyMs: 0)
        case .unsure:
            var transcript = Transcript(text: SequenceWords.raw(number), engine: id, latencyMs: 0)
            transcript.cues = [.init(text: "notes", start: 0, end: 0.1, uncertain: true)]
            return transcript
        case .nothing: return Transcript(text: "", engine: id, latencyMs: 0)
        case .fails, .neverAnswers: throw TranscriberError.timedOut
        }
    }
}

struct SequenceRefiner: Refiner {
    let id = "sequence-refiner"
    let answers: SequenceGate<SequenceStep.Refinement>
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        switch try await answers.wait() {
        case .words:
            let text = request.transcript
            return RefineResult(text: text.prefix(1).uppercased() + text.dropFirst() + ".", engine: id, latencyMs: 0, promptVersion: "sequence")
        case .fails: throw RefinerError.http(status: 500, body: "refused by the test")
        case .timesOut: throw RefinerError.timeout
        }
    }
}

/// Copied contents that their app produces only when somebody reads them, as large pictures and tables are.
@MainActor
private final class LateCopy: NSObject, NSPasteboardItemDataProvider {
    let text: String
    private let whileReading: () -> Void
    private(set) var changeCount = 0
    private(set) var wasRead = false
    init(text: String, whileReading: @escaping () -> Void) { (self.text, self.whileReading) = (text, whileReading) }

    func copy(to clipboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.string])
        clipboard.clearContents()
        clipboard.writeObjects([item])
        changeCount = clipboard.changeCount
    }

    nonisolated func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        item.supply(text, as: type) { [self] in
            guard !wasRead else { return }
            wasRead = true
            whileReading()
        }
    }
}

/// Four apps and one clipboard. `front` is nil while the person switches between them.
@MainActor
final class SequenceDesktop {
    struct Place {
        let processID: Int32
        let bundleID: String
        let showsCaret: Bool
        var value = "Draft. "
        var caret = 7
        /// One field per app; its element is unique to the app.
        let field: AXUIElement
        init(_ processID: Int32, _ bundleID: String, showsCaret: Bool) {
            (self.processID, self.bundleID, self.showsCaret) = (processID, bundleID, showsCaret)
            field = AXUIElementCreateApplication(processID)
        }
    }
    var places = [Place(601, "test.sequence.notes", showsCaret: true), Place(602, "test.sequence.editor", showsCaret: true),
                  Place(603, "dev.zed.Zed", showsCaret: false), Place(604, "test.sequence.viewer", showsCaret: false)]
    /// Whoever goes to an app has its keyboard at once.
    var front: Int? = 0 { didSet { foreignFocusReads = 0 } }
    /// The panel with the places to check takes the keyboard and leaves the app in front.
    private var panelHasKeyboard = false
    /// How often the focus is still read as the panel's after it has closed.
    private var foreignFocusReads = 0
    private let panelField = AXUIElementCreateApplication(699)
    var pastesArrive = true
    /// Another app copies something as soon as ⌘V is posted.
    var replacesClipboard = false
    var isAway = false
    /// Keys posted while the lock screen was in front.
    private(set) var postedAway = 0
    let clipboard = TestScratch.clipboard()
    private(set) var userCopy = "Copied before 0"
    private var lateCopy: LateCopy?
    private var unanswered: [UnansweredCopy] = []
    private weak var inserter: TextInserter?
    /// The reading of the clipboard whose time passes, when it began, and the contents it is about.
    private var reading = (number: 0, since: 0.0, change: 0)
    /// How long one reading had taken when it last began to wait, by the contents it waited for.
    private var waited: [Int: TimeInterval] = [:]
    /// Called before the person does what they do while late contents are read.
    var onLateRead: ((SequenceStep.WhileReading) -> Void)?
    private(set) var pasted: [(place: Int, text: String)] = []
    /// ⌘V posted, whether or not the app took it.
    private(set) var posted: [(place: Int, text: String)] = []
    private(set) var returns: [Int] = []

    init() { clipboard.setString(userCopy, forType: .string) }
    func close() {
        unanswered.forEach { $0.answer() }
        clipboard.clearContents()
        clipboard.releaseGlobally()
    }

    func copyUnanswered(textToo: Bool) {
        userCopy = "Copied from an app that hangs \(UUID().uuidString)"
        lateCopy = nil
        let copy = UnansweredCopy(userCopy)
        copy.copy(to: clipboard, [textToo ? [(.tiff, nil), (.string, userCopy)] : [(.string, nil)]])
        unanswered.append(copy)
    }

    func answerCopies() { unanswered.forEach { $0.answer() } }
    var hasUnansweredCopy: Bool { unanswered.contains { $0.waiting > 0 } }

    var isReading: Bool { inserter.map { $0.clipboardReads.begun > $0.clipboardReads.ended } ?? false }
    /// A reading goes on only when time passes, or when the app answers.
    var isReadingStuck: Bool { isReading && unanswered.contains { $0.changeCount == reading.change && $0.waiting > 0 } }
    /// How long Glyvox has been reading now, and how long it waited for what the person copied last.
    func readingSeconds(at now: TimeInterval) -> TimeInterval { isReadingStuck ? now - reading.since : 0 }
    var secondsWaitedForUserCopy: TimeInterval {
        unanswered.last { $0.text == userCopy }.flatMap { waited[$0.changeCount] } ?? 0
    }

    private func noteStep(at now: TimeInterval) {
        guard let inserter else { return }
        if inserter.clipboardReads.begun != reading.number { reading.number = inserter.clipboardReads.begun; reading.since = now }
        reading.change = clipboard.changeCount
        waited[reading.change] = max(waited[reading.change] ?? 0, now - reading.since)
    }

    func copy() {
        userCopy = "Copied \(UUID().uuidString)"
        lateCopy = nil
        clipboard.clearContents()
        clipboard.setString(userCopy, forType: .string)
    }

    func copyLate(_ meanwhile: SequenceStep.WhileReading) {
        userCopy = "Copied late \(UUID().uuidString)"
        let contents = LateCopy(text: userCopy) { [weak self] in
            guard let self else { return }
            onLateRead?(meanwhile)
            switch meanwhile {
            case .nothing: break
            case .switches: front = front == 0 ? 1 : 0
            case .copies: copy()
            }
        }
        contents.copy(to: clipboard)
        lateCopy = contents
    }

    /// What the clipboard holds. A test that looks never makes an app produce late contents.
    var clipboardText: String {
        if let lateCopy, !lateCopy.wasRead, lateCopy.changeCount == clipboard.changeCount { return lateCopy.text }
        if let copy = unanswered.last, copy.changeCount == clipboard.changeCount { return copy.text }
        return clipboard.string(forType: .string) ?? ""
    }

    func openPanel() { panelHasKeyboard = true }
    /// macOS gives the keyboard back a moment after the panel has closed.
    func closePanel() { (panelHasKeyboard, foreignFocusReads) = (false, 2) }

    private func systemFocus() -> AXUIElement? {
        if panelHasKeyboard { return panelField }
        if foreignFocusReads > 0 {
            foreignFocusReads -= 1
            return panelField
        }
        return front.map { places[$0].field }
    }

    func type() {
        guard let front, places[front].showsCaret else { return }
        places[front].value.insert(contentsOf: "x", at: places[front].value.startIndex)
        places[front].caret += 1
    }

    private func index(_ processID: Int32) -> Int? { places.firstIndex { $0.processID == processID } }
    private func index(_ field: AXUIElement) -> Int? { places.firstIndex { CFEqual($0.field, field) } }

    func inserter(clock: SequenceClock) -> TextInserter {
        let environment = TextInserter.Environment(frontmostApplication: {
            self.front.map { .init(processID: self.places[$0].processID, bundleID: self.places[$0].bundleID) }
        }, application: { id in
            self.index(id).map { .init(processID: id, bundleID: self.places[$0].bundleID) }
        }, activate: { id in
            self.front = self.index(id)
            return self.front != nil
        }, isTrusted: { true }, applicationFocus: { id in self.index(id).map { self.places[$0].field } },
        systemFocus: { self.systemFocus() }, focusedWindow: { _ in nil },
        processID: { field in self.index(field).map { self.places[$0].processID } }, readAttribute: { field, attribute in
            guard let index = self.index(field), self.places[index].showsCaret else { return (.attributeUnsupported, nil) }
            let place = self.places[index]
            switch attribute as String {
            case kAXSelectedTextRangeAttribute:
                var range = CFRange(location: place.caret, length: 0)
                return (.success, AXValueCreate(.cfRange, &range))
            case kAXValueAttribute: return (.success, place.value as CFString)
            case kAXRoleAttribute: return (.success, kAXTextAreaRole as CFString)
            case kAXNumberOfCharactersAttribute: return (.success, (place.value as NSString).length as CFNumber)
            default: return (.attributeUnsupported, nil)
            }
        }, enableWebAccessibility: { _ in false }, postPaste: {
            if self.isAway { self.postedAway += 1 }
            guard let front = self.front, let text = self.clipboard.string(forType: .string) else { return true }
            self.posted.append((front, text))
            if self.replacesClipboard { self.copy() }
            guard self.pastesArrive else { return true }
            self.pasted.append((front, text))
            let caret = self.places[front].caret
            self.places[front].value = (self.places[front].value as NSString).replacingCharacters(in: NSRange(location: caret, length: 0), with: text)
            self.places[front].caret += (text as NSString).length
            return true
        }, pasteboard: clipboard, readText: { field, range in
            guard let index = self.index(field), self.places[index].showsCaret else { return nil }
            let value = self.places[index].value as NSString
            guard range.location >= 0, range.length >= 0, range.location + range.length <= value.length else { return nil }
            return value.substring(with: NSRange(location: range.location, length: range.length))
        }, postReturn: {
            if self.isAway { self.postedAway += 1 }
            if let front = self.front { self.returns.append(front) }
            return true
        }, isAway: { self.isAway })
        let inserter = TextInserter(environment: environment)
        inserter.confirmationTimeout = .milliseconds(20)
        // Only the person ends a switch between apps here.
        inserter.captureTimeout = .seconds(120)
        inserter.clock = .init(now: { clock.instant }, sleep: { await clock.sleep(until: $0) }, pause: { [weak self] in
            self?.noteStep(at: clock.now)
            await clock.sleep($0)
        })
        self.inserter = inserter
        return inserter
    }
}

/// The production pipeline with a fake microphone, engines, apps, clipboard, History and clock.
/// Runs one step at a time, waits until everything that can happen has happened, and checks
/// what must always hold (`SequenceViolation.Rule`).
@MainActor
final class PipelineSequenceWorld {
    /// Situations a batch of sequences must reach, or passing would prove nothing.
    enum Situation: String, CaseIterable {
        case pasted, pasteIgnored, pastedUnconfirmed, pastedWithoutField, copied, ranScript, wroteFile, outputFailed
        case refined, refinementFailed, modelFailedToLoad, pressedReturn
        case stoppedAtLimit, missedAudio, interrupted, releasedWhileStarting, noWords
        case keptForRetry, keptThree, retried, reviewed, savedAfterRemoval
        case unsaved, unsavedAndNowhereElse, savedLater, recordedWhileSaving, waitedForClipboard
        case cancelledStarting, cancelledRecording, cancelledRecognizing, cancelledRefining, cancelledWaiting, cancelledSend
        case leftStarting, leftRecording, leftProcessing, leftSending, copiedAway, pressedAway
        case cancelledComparing, escHeldComparing, leftComparing, quitComparing
        case switchedWhileReading, copiedWhileReading
        case lostCopy, keptPartOfCopy, copyAnswered, cancelledReading, quitReading
        case checked, pastedAfterCheck, refusedAfterCheck, leftChecking, cancelledChecking, quitChecking
        case neverAnswered
        case escTapped, escHeldRecording, escHeldRecognizing, escHeldRefining, escHeldSend, escPressedSend, escUpLate, escCutOff
        case ignoredPress, ignoredTap, ignoredInGrace, ignoredBesideMessage, ignoredPastTheEnd, ignoredAfterLimit
        case quitIdle, quitStarting, quitRecording, quitRecognizing, quitRefining, quitDelivering
    }
    private(set) var reached: Set<Situation> = []
    /// How often each step had something to act on. The steps of `finish` do not count.
    private(set) var acted: [SequenceStep.Kind: Int] = [:]
    private var isFinishing = false
    /// What the test knows about one recording.
    struct Recording {
        /// The app it was made for, and whether its text field was known at the start.
        var place: Int?
        var knewField = false
        var reachedRecording = false
        var released = false
        /// The microphone stopped after the person had let go or left, before the destination was known.
        var wasComplete = false
        /// Released while its destination was being found: audio after this is dropped.
        var keepsSeconds = Double.infinity
        /// At its limit, or because the person left.
        var stoppedAtLimit = false
        /// The person left before it was sent.
        var isLeft = false
        var isReview = false
        var isRetry = false
        /// Why its words may be gone.
        var givenUp: String?
        /// Nothing more to say: the person ended it.
        var endedByPerson = false
        /// Remove History cleared where it was going.
        var isRemoved = false
        /// Cancelling or quitting ended it before anything was written, so nothing may be copied either.
        var isCancelled = false
        /// Copy Last Dictation was chosen for it: the one way its words may reach the clipboard then.
        var isCopiedByPerson = false
        /// What its text field held at the start.
        var field: (value: String, caret: Int)?
        /// The person was shown its places to check, and chose Paste.
        var isChecked = false, mayPaste = false
        var firstMessage = 0
        var output = SequenceStep.Output.cursor
        var sentWithReturn = false
    }

    static let limit = 30
    static let budget = 60.0

    let clock = SequenceClock()
    let desktop = SequenceDesktop()
    let recorder: SequenceRecorder
    let outputs = FakeOutputs()
    private let muter: OutputMuter
    /// The recording whose microphone failed. Its sound returns at once, whenever it is stopped.
    private var interrupted: Int?
    let speech: SequenceSpeech
    let answers = SequenceGate<SequenceStep.Refinement>()
    let comparisons = SequenceGate<Void>(always: ())
    private var comparisonIsSlow = false
    /// Dictations whose comparison has begun and not ended.
    private var comparing: Set<UUID> = []
    /// The panel with the places to check, until it is answered.
    private var panel: (reply: CheckedContinuation<DictationReview.Decision, Never>, text: String)?
    /// Paste was chosen for this recording, and its app is still as it was when the recording began.
    private var answered: (number: Int, isOwed: Bool)?
    let saves = SequenceGate<Void>(always: ())
    let historyWorks = Locked(true)
    private var historyIsSlow = false
    let scripts = Locked<[String]>([])
    let files = Locked<[String]>([])
    let outputsWork = Locked(true)
    let settings: AppSettings
    let profiles: ProfileStore
    let history: HistoryStore
    let pipeline: DictationPipeline
    private(set) var recordings: [Int: Recording] = [:]
    /// The recording being made or processed.
    private(set) var active: Int?
    /// Recordings whose work ended while History was still saving.
    private var unexplained: [Int] = []
    private(set) var messages: [String] = []
    private(set) var messageTimes: [TimeInterval] = []
    /// The message on screen, until the person's next action.
    private var unread: (text: String, since: TimeInterval)?
    private var replaced: String?
    /// Messages of this step, with the records that existed when each appeared.
    private var unchecked: [(text: String, records: [(record: DictationRecord, isSaved: Bool)])] = []
    /// Every message that explained an ignored press. `messages` leaves that line out.
    private(set) var explanations: [String] = []
    /// A shortcut that an earlier dictation ignores and that is held, but not yet as long as a recording needs.
    private var ignoredHold: (since: TimeInterval, inGrace: Bool, isCovered: Bool, dictationEnded: Bool)?
    private var owesExplanation = false
    private var explainedAt: TimeInterval?
    private var wronglyExplained: String?
    private var hasQuit = false
    private var shiftIsDown = false
    /// Glyvox hears Esc only while it records or waits to send, and then until that press ends, as `EscapeKey` does.
    private var escIsDown = false, escIsHeard = false
    /// Esc held for the dictation that recorded when it went down.
    private var escHold: (token: UUID, since: TimeInterval, returns: Int)?
    /// Recordings that the window said were discarded.
    private var saidDiscarded: Set<Int> = []
    /// Until when the recording window explains Esc.
    private var escHint: (token: UUID, until: TimeInterval)?
    private var escCancelled = false
    private var wronglyCancelled: String?
    private var reviews = 0
    private let suite = "glyvox.sequence.\(UUID().uuidString)"
    private let directory: URL

    init(began: Date = Date()) throws {
        directory = TestScratch.directory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("deliver.sh")
        try "#!/bin/sh\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .parakeet)
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        settings.outputScriptPath = script.path
        profiles = ProfileStore(directory: directory)
        history = try HistoryStore(inMemory: true)
        let clock = clock
        recorder = SequenceRecorder(time: { MainActor.assumeIsolated { clock.now } })
        speech = SequenceSpeech(id: settings.asr.engineID, clock: clock)
        muter = OutputMuter(system: outputs.system, marks: .inMemory())
        pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory), profiles: profiles, history: history,
            factory: EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                   transcriberBuilder: { [speech] _ in speech },
                                   refinerBuilder: { [answers] _ in SequenceRefiner(answers: answers) }),
            recorder: MutingRecorder(recorder, outputs: muter, isOn: { true }), inserter: desktop.inserter(clock: clock),
            sendScript: { [scripts, outputsWork] text, _ in
                scripts.withLock { $0.append(text) }
                if !outputsWork.value { throw ScriptDelivery.Failure.execution("refused by the test") }
            }, appendToFile: { [files, outputsWork] text, _, _ in
                guard outputsWork.value else { throw FileAppendDelivery.Failure.write("refused by the test") }
                files.withLock { $0.append(text) }
            }, recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        pipeline.clock = .init(uptime: { clock.now }, date: { began.addingTimeInterval(clock.now) }, sleep: { await clock.sleep($0) })
        pipeline.recordingLimitSeconds = { _, _ in Self.limit }
        pipeline.keptAudioBudgetSeconds = Self.budget
        pipeline.accessibilityAccess = { .full }
        pipeline.hasPersonLeft = { [desktop] in desktop.isAway }
        pipeline.saveToHistory = { [saves, historyWorks] store, record, samples in
            try await saves.wait()
            guard historyWorks.value else { throw CocoaError(.fileWriteOutOfSpace) }
            return try store.save(record, samples: samples)
        }
        pipeline.comparisonStarts = { [weak self] in await self?.holdComparison() }
        pipeline.reviewBeforePaste = { [weak self] review, _ in await self?.present(review) ?? .draft(review.proposed) }
        desktop.onLateRead = { [weak self] in self?.noteLateRead($0) }
        pipeline.frontmostBundleID = { [desktop] in desktop.front.map { desktop.places[$0].bundleID } }
        pipeline.applicationName = { $0 }
        pipeline.cancelKeyIsDown = { [weak self] in self?.answerCancelKey() ?? false }
        pipeline.modifierFlags = { [weak self] in self?.shiftIsDown == true ? Hotkey.maskShift : 0 }
        pipeline.onStateChange = { [weak self] state in
            if let self, self.pipeline.isDiscardingRecording, let active = self.active { self.saidDiscarded.insert(active) }
            switch state {
            case .recording: self?.noteRecording()
            case .failed(let text), .notice(let text, _):
                self?.noteMessage(text)
            default: break
            }
            if let self, !state.isBusy, let hold = self.ignoredHold, self.clock.now - hold.since < 0.3 { self.ignoredHold?.dictationEnded = true }
        }
    }

    /// A stubborn comparison goes on after its dictation was cancelled, and ends late.
    private func holdComparison() async {
        let token = pipeline.generation
        comparing.insert(token)
        try? await comparisons.wait(ignoringCancellation: speech.stubborn.value)
        comparing.remove(token)
    }

    /// The current dictation's words are known, and nothing is pasted yet.
    var isComparing: Bool { comparisons.count > 0 && comparing.contains(pipeline.generation) }

    /// As `DictationReviewPanel` does: Cancel and quitting keep the draft.
    private func present(_ review: DictationReview) async -> DictationReview.Decision {
        reached.insert(.checked)
        if let active { recordings[active]?.isChecked = true }
        desktop.openPanel()
        pipeline.onKeepReviewDraft = { [weak self] in self?.closePanel(.draft(review.proposed)) }
        defer { pipeline.onKeepReviewDraft = nil }
        return await withCheckedContinuation { panel = ($0, review.proposed) }
    }

    private func closePanel(_ decision: DictationReview.Decision) {
        guard let reply = panel?.reply else { return }
        panel = nil
        desktop.closePanel()
        reply.resume(returning: decision)
    }

    private func answerPanel(_ answer: SequenceStep.Answer) {
        guard let panel, let active, !desktop.isAway else { return }
        switch answer {
        case .paste:
            recordings[active]?.mayPaste = true
            answered = (active, isAsAtStart(active))
            allowTimeToPaste()
            closePanel(.paste(panel.text))
        case .draft:
            recordings[active]?.endedByPerson = true
            recordings[active]?.isCancelled = true
            closePanel(.draft(panel.text))
        }
    }

    /// The app is in front, with the same text and caret as when the recording began.
    private func isAsAtStart(_ number: Int) -> Bool {
        guard !desktop.isAway, let recording = recordings[number], recording.knewField, let place = recording.place,
              desktop.front == place, let field = recording.field else { return false }
        return desktop.places[place].value == field.value && desktop.places[place].caret == field.caret
    }

    /// A field that is as it was gets all the time a slow machine needs to have the keyboard again.
    /// Any other is refused at the first look.
    private func allowTimeToPaste() {
        pipeline.inserter.reviewedFocusTimeout = answered.map { $0.isOwed && isAsAtStart($0.number) } == true ? .seconds(10) : .zero
    }

    private func checkAnswer() throws {
        guard let (number, wasOwed) = answered else { return }
        if desktop.posted.contains(where: { $0.text.contains(SequenceWords.marker(number)) }) {
            reached.insert(.pastedAfterCheck)
            answered = nil
            return
        }
        let isCancelled = recordings[number]?.isCancelled == true
        let isOwed = wasOwed && !isCancelled && isAsAtStart(number)
        answered = pipeline.isBusy ? (number, isOwed) : nil
        guard !pipeline.isBusy, !isCancelled else { return }
        if isOwed {
            throw SequenceViolation(rule: .answerIsFollowed, detail: "Paste was chosen for recording \(number) and its app is as it was, but nothing was pasted: “\(messages.last ?? "")”")
        }
        reached.insert(.refusedAfterCheck)
    }

    /// Something newer than the contents being read refuses a checked text.
    private func noteCopy() { if desktop.isReading, pipeline.state == .inserting { answered?.isOwed = false } }

    private func noteLateRead(_ meanwhile: SequenceStep.WhileReading) {
        // Something newer on the clipboard refuses a checked text.
        if meanwhile == .copies { answered?.isOwed = false }
        guard pipeline.state == .inserting else { return }
        switch meanwhile {
        case .nothing: break
        case .switches: reached.insert(.switchedWhileReading)
        case .copies: reached.insert(.copiedWhileReading)
        }
    }

    /// The pipeline asks this only when it is about to cancel.
    private func answerCancelKey() -> Bool {
        let held = clock.now - (escHold?.since ?? .infinity)
        if escHold?.token != pipeline.generation || held < Self.escHoldSeconds - 1e-6 {
            wronglyCancelled = "Esc was held for \(held) s, and that was enough"
        }
        escHold = nil
        escCancelled = true
        if pipeline.isSendPending { reached.insert(.escHeldSend) }
        else {
            switch pipeline.state {
            case _ where isComparing: reached.insert(.escHeldComparing)
            case _ where panel != nil: break
            case .recording: reached.insert(.escHeldRecording)
            case .transcribing: reached.insert(.escHeldRecognizing)
            case .refining: reached.insert(.escHeldRefining)
            default: break
            }
            countIgnoredHold()
            if !pipeline.deliveryCommitted { (owesExplanation, ignoredHold) = (false, nil) }
        }
        noteCancel()
        return true
    }

    private static let escHoldSeconds = DictationPipeline.cancelHoldSeconds + DictationPipeline.cancelSettleSeconds

    private func checkEsc() throws {
        func fail(_ detail: String) -> SequenceViolation { SequenceViolation(rule: .escIsHeld, detail: detail) }
        if let wronglyCancelled { throw fail(wronglyCancelled) }
        if let escHold, escHold.token == pipeline.generation, pipeline.state.isBusy, !pipeline.deliveryCommitted,
           clock.now - escHold.since > Self.escHoldSeconds + 1e-3 {
            throw fail("Esc is held for \(clock.now - escHold.since) s and cancelled nothing: \(pipeline.state)")
        }
        if let escHold, escHold.token == pipeline.generation, desktop.returns.count > escHold.returns {
            throw fail("Return was pressed while Esc was still held")
        }
        let hint = escHint.flatMap { $0.token == pipeline.generation && pipeline.isRecording ? $0.until : nil } ?? -.infinity
        guard abs(clock.now - hint) > 1e-3 else { return }
        if pipeline.showsCancelHint != (clock.now < hint) {
            throw fail(pipeline.showsCancelHint ? "Still explains Esc: \(pipeline.state)" : "Does not say that Esc has to be held")
        }
    }

    /// Counts a held press that the earlier dictation ignored, once it lasted as long as a recording needs.
    private func countIgnoredHold() {
        guard let hold = ignoredHold, clock.now - hold.since >= 0.3 - 1e-6 else { return }
        ignoredHold = nil
        // The panel has a message of its own.
        if panel != nil { return }
        if hold.isCovered { reached.insert(.ignoredAfterLimit); return }
        // Another press during the same dictation was explained meanwhile.
        if let explainedAt, explainedAt >= hold.since { return }
        owesExplanation = true
        if hold.inGrace { reached.insert(.ignoredInGrace) }
        if hold.dictationEnded { reached.insert(.ignoredPastTheEnd) }
    }

    private func noteExplanation(beside own: String) {
        countIgnoredHold()
        explanations.append(own)
        // A later message about the same dictation keeps the explanation it replaces.
        if !owesExplanation, !own.isEmpty, let explainedAt, clock.now - explainedAt < DictationPipeline.messageSeconds { return }
        if !owesExplanation { wronglyExplained = "Explained a press that nobody made, or explained it again" }
        owesExplanation = false
        explainedAt = clock.now
        reached.insert(own.isEmpty ? .ignoredPress : .ignoredBesideMessage)
    }

    /// Follows what `step` does to a press that the earlier dictation ignores.
    private func noteIgnoredPress(_ step: SequenceStep) {
        countIgnoredHold()
        let isStarting = pipeline.recordingRequest != nil && !pipeline.isRecording
        let inGrace = pipeline.isRecording && pipeline.stopping || isStarting && pipeline.pendingStartupStop != nil
        let isProcessing = pipeline.state.isBusy && !pipeline.isRecording && !isStarting
        let isCovered = pipeline.limitStop?.token == pipeline.generation && pipeline.limitNoticeCoversSpeech == pipeline.generation
        switch step {
        case .press, .toggle:
            guard !desktop.isAway else { return }
            if !pipeline.isBusy || step == .toggle && isStarting { (owesExplanation, ignoredHold) = (false, nil) }
            else if step == .press, isProcessing || inGrace { ignoredHold = (clock.now, inGrace, isCovered, false) }
            else if step == .toggle {
                ignoredHold = nil
                if isProcessing, !isCovered, panel == nil { owesExplanation = true }
            }
        case .release:
            if ignoredHold != nil { reached.insert(.ignoredTap) }
            ignoredHold = nil
        case .sleeps: if isStarting { ignoredHold = nil }
        case .cancel: if !pipeline.isSendPending, !pipeline.deliveryCommitted { (owesExplanation, ignoredHold) = (false, nil) }
        // Closing the sheet cancels its transcription.
        case .closeReview: if pipeline.reviewGeneration == pipeline.generation { (owesExplanation, ignoredHold) = (false, nil) }
        default: break
        }
    }

    private func checkIgnoredPress() throws {
        countIgnoredHold()
        let text = DictationPipeline.ignoredPressNotice
        if let wronglyExplained { throw SequenceViolation(rule: .ignoredPressIsExplained, detail: wronglyExplained) }
        if owesExplanation, !pipeline.isBusy, pipeline.ignoredPress?.waitsForSave != true {
            throw SequenceViolation(rule: .ignoredPressIsExplained, detail: "A press was ignored, and nothing said so: \(pipeline.state)")
        }
        if [pipeline.lastIssue, pipeline.lastFailure?.message].contains(where: { $0?.contains(text) == true }) {
            throw SequenceViolation(rule: .ignoredPressIsExplained, detail: "An ignored press counts as a problem of the earlier dictation")
        }
    }

    private func noteMessage(_ shown: String) {
        let lines = shown.components(separatedBy: "\n")
        let text = lines.filter { $0 != DictationPipeline.ignoredPressNotice }.joined(separator: "\n")
        let before = unread
        if text != shown { noteExplanation(beside: text) }
        // A longer version of the same message replaces it, and so does the news that a text said
        // to be in History could not be saved there.
        let isCorrection = unread.map { Self.pointsToHistory($0.text) && Self.saysUnsaved(text) } ?? false
        if let unread, clock.now - unread.since < 5, !unread.text.components(separatedBy: "\n").allSatisfy(shown.contains), !isCorrection {
            replaced = "“\(unread.text)” was replaced after \(clock.now - unread.since) s by “\(text)”"
        }
        unread = (shown, clock.now)
        // The explanation is no message of a dictation, nor is the same message with it added.
        if text != shown, text.isEmpty || before?.text == text { return }
        unchecked.append((text, savedOrWaiting()))
        messages.append(text)
        messageTimes.append(clock.now)
    }

    func close() {
        saves.answersAlways(())
        comparisons.answersAlways(())
        for _ in 0..<8 {
            speech.loads.answer(.success(()))
            speech.decodes.answer(.success(.nothing)); answers.answer(.success(.words))
        }
        pipeline.cancel()
        desktop.close()
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }

    // MARK: - Steps

    func run(_ step: SequenceStep) async throws {
        guard !hasQuit else { return }
        let before = active
        // Once asked to stop, it ends by itself after the short grace period.
        let wasRecording = pipeline.isRecording && !pipeline.stopping
        let messagesBefore = messages.count
        let recordingsBefore = recorder.number
        let wasBusy = pipeline.isBusy
        escCancelled = false
        allowTimeToPaste()
        if !Self.happensByItself(step) { unread = nil }
        noteIgnoredPress(step)
        if !isFinishing, acts(step) { acted[step.kind, default: 0] += 1 }
        try await perform(step)
        try await settle()
        if let replaced { throw SequenceViolation(rule: .messagesCanBeRead, detail: replaced) }
        defer { unchecked = [] }
        for message in unchecked { try checkGuidance(message.text, message.records) }
        try checkWhatStaysOnScreen()
        try checkIgnoredPress()
        try checkEsc()
        try checkAnswer()
        if step == .cancel, panel != nil { throw SequenceViolation(rule: .workEnds, detail: "Cancel left the text to check open") }
        do { try check() } catch {
            // Give a slow machine one more chance before calling anything lost.
            try await Task.sleep(for: .milliseconds(80))
            try await settle()
            try check()
        }
        if wasRecording, let before, !Self.mayEndRecording(step), !escCancelled, !(pipeline.isRecording && active == before) {
            throw SequenceViolation(rule: .recordingContinues, detail: "Recording \(before) ended during \(step)")
        }
        if !wasBusy, step == .press || step == .toggle, desktop.isAway {
            reached.insert(.pressedAway)
            guard recorder.number == recordingsBefore, !pipeline.isBusy else {
                throw SequenceViolation(rule: .nothingWhileAway, detail: "\(step) started a dictation behind the lock screen")
            }
        } else if !wasBusy, step == .press || step == .toggle, recorder.number == recordingsBefore, !pipeline.isBusy, messages.count == messagesBefore {
            throw SequenceViolation(rule: .failureIsExplained, detail: "\(step) started nothing and said nothing")
        }
    }

    /// Whether `step` finds what it is about. A step that changes nothing proves nothing.
    private func acts(_ step: SequenceStep) -> Bool {
        switch step {
        case .press, .review: !pipeline.isBusy
        case .release: pipeline.isRecording || pipeline.recordingRequest != nil
        case .cancel: pipeline.isBusy
        case .escDown: !escIsDown && (pipeline.isRecording || pipeline.isSendPending)
        case .escUp: escIsHeard
        case .shift, .cutsOut, .interrupt: recorder.isRecording
        case .room(let silent): silent != recorder.isSilent
        case .microphone(let works): works != recorder.works
        case .leave: desktop.front != nil
        case .arrive(let place): desktop.front != place
        case .type: desktop.front.map { desktop.places[$0].showsCaret } == true
        case .pastes(let arrive): arrive != desktop.pastesArrive
        case .replacesClipboard(let on): on != desktop.replacesClipboard
        case .sleeps: !desktop.isAway
        case .wakes: desktop.isAway
        case .command: desktop.isAway && !pipeline.isRecording
        case .unload: !pipeline.isBusy && speech.ready.value
        case .load: speech.loads.count > 0
        case .speech(.neverAnswers): speech.decodes.count > 0 && speech.limits.value > 0
        case .appleSpeech(let on): on != speech.isLimited.value
        case .speech: speech.decodes.count > 0
        case .refinement: answers.count > 0
        case .stubborn(let on): on != speech.stubborn.value
        case .slowComparison(let on): on != comparisonIsSlow
        case .compared: comparisons.count > 0
        case .checksFirst(let on): on != profiles.activeProfile.reviewBeforePasting
        case .answer: panel != nil && !desktop.isAway
        case .refines(let on): on == (settings.llm.kind == .none)
        case .output(let output): output != selectedOutput
        case .outputs(let work): work != outputsWork.value
        case .sendsWithShift(let on): on != settings.sendWithShift
        case .history(let works): works != historyWorks.value
        case .historySlow(let slow): slow != historyIsSlow
        case .saveAgain: pipeline.hasUnsavedDictations && !pipeline.isSavingHistory
        // With one kept recording the oldest is the newest.
        case .retry(let which), .discard(let which): !pipeline.isBusy && pipeline.recoveries.count > (which == .oldest ? 1 : 0)
        case .remove: !historyIsSlow && !pipeline.isBusy && !pipeline.isSavingHistory && !pipeline.isFinishingDelivery
        case .copyLast: pipeline.copyableDictationID != nil
        case .closeReview: pipeline.reviewOutcome != nil || active.map { recordings[$0]?.isReview == true } == true
        case .copyAnswers: desktop.hasUnansweredCopy
        case .toggle, .wait, .userCopies, .copiesLate, .copiesUnanswered, .quit: true
        }
    }

    private var selectedOutput: SequenceStep.Output {
        switch pipeline.selectedOutput(profile: profiles.activeProfile).target {
        case .cursor: .cursor
        case .copy: .copy
        case .script: .script
        case .file: .file
        }
    }

    private static func mayEndRecording(_ step: SequenceStep) -> Bool {
        switch step {
        case .release, .toggle, .cancel, .wait, .cutsOut, .interrupt, .sleeps, .quit: true
        default: false
        }
    }

    private static func happensByItself(_ step: SequenceStep) -> Bool {
        switch step {
        case .wait, .sleeps, .wakes, .command, .copyAnswers, .load, .speech, .refinement, .history, .historySlow, .outputs, .pastes, .replacesClipboard, .microphone, .room, .stubborn, .appleSpeech, .slowComparison, .compared: true
        default: false
        }
    }

    private func perform(_ step: SequenceStep) async throws {
        switch step {
        case .press: pipeline.startRecording()
        case .release:
            noteRelease()
            pipeline.stopAndProcess()
        case .toggle:
            if pipeline.recordingRequest != nil, !pipeline.isRecording { giveUp("cancelled while starting") }
            pipeline.toggle()
        case .cancel:
            noteCancel()
            if pipeline.isSendPending { pipeline.cancelPendingSend(); return }
            // A checked text becomes a draft, which takes a moment longer.
            let mayCancel = !(pipeline.state == .inserting && !pipeline.deliveryAwaitingClipboard) && pipeline.onKeepReviewDraft == nil
            pipeline.cancel()
            if mayCancel, pipeline.isBusy { throw SequenceViolation(rule: .workEnds, detail: "Still busy right after Cancel: \(pipeline.state)") }
        case .shift:
            let (token, wasLocked) = (pipeline.generation, pipeline.sendLocked)
            shiftIsDown = true
            try await advance(0.1)
            // What Shift changed takes the place of the hint.
            if pipeline.generation == token, pipeline.isRecording, pipeline.sendLocked != wasLocked { escHint = nil }
            shiftIsDown = false
            try await advance(0.1)
        case .escDown:
            guard !escIsDown else { return }
            if escIsHeard {
                // The press before ended unseen.
                (escHold, escHint) = (nil, nil)
                pipeline.interruptCancelKey()
            }
            escIsDown = true
            escIsHeard = pipeline.isRecording || pipeline.isSendPending
            guard escIsHeard else { return }
            if pipeline.isSendPending { reached.formUnion([.cancelledSend, .escPressedSend]) }
            else {
                escHold = (pipeline.generation, clock.now, desktop.returns.count)
                escHint = (pipeline.generation, .infinity)
            }
            pipeline.pressCancelKey()
        case .escUp:
            escIsDown = false
            guard escIsHeard else { return }
            escIsHeard = false
            if let escHold, pipeline.isRecording {
                reached.insert(clock.now - escHold.since < DictationPipeline.cancelHoldSeconds ? .escTapped : .escUpLate)
            }
            escHold = nil
            if escHint != nil { escHint?.until = clock.now + DictationPipeline.cancelHintSeconds }
            pipeline.releaseCancelKey()
        case .wait(let seconds): try await advance(seconds)
        case .room(let silent): recorder.isSilent = silent
        case .cutsOut(let seconds):
            guard pipeline.isRecording else { return }
            recorder.miss(seconds)
            try await advance(seconds)
        case .interrupt:
            guard recorder.isRecording else { return }
            noteStart()
            if !pipeline.isRecording, let active {
                // Once the person let go or left, the words are complete and must survive (AD-334).
                if recordings[active]?.released == true { recordings[active]?.wasComplete = true } else { giveUp("the microphone stopped while starting", said: false) }
            }
            // The recorder keeps what it captured until it is stopped.
            reached.insert(.interrupted)
            interrupted = recorder.number
            recorder.interruptionHandler?(.inputChanged)
        case .microphone(let works): recorder.works = works
        case .leave: desktop.front = nil
        case .arrive(let place): desktop.front = place
        case .type: desktop.type()
        case .pastes(let arrive): desktop.pastesArrive = arrive
        case .replacesClipboard(let on): desktop.replacesClipboard = on
        case .userCopies:
            noteCopy()
            desktop.copy()
        case .copiesLate(let meanwhile):
            noteCopy()
            desktop.copyLate(meanwhile)
        case .copiesUnanswered(let textToo):
            noteCopy()
            desktop.copyUnanswered(textToo: textToo)
        case .copyAnswers:
            if desktop.isReadingStuck, pipeline.state == .inserting { reached.insert(.copyAnswered) }
            desktop.answerCopies()
        case .sleeps:
            desktop.isAway = true
            if pipeline.isSendPending { reached.insert(.leftSending) }
            if pipeline.isBusy, pipeline.state != .inserting || pipeline.isSendPending {
                switch pipeline.state {
                case _ where isComparing: reached.insert(.leftComparing)
                case _ where panel != nil: reached.insert(.leftChecking)
                case .recording: reached.insert(.leftRecording)
                case .transcribing, .refining: reached.insert(.leftProcessing)
                default: if pipeline.recordingRequest != nil { reached.insert(.leftStarting) }
                }
                noteRelease()
                if let active { recordings[active]?.isLeft = true }
            }
            pipeline.personLeft()
            if escHold != nil { reached.insert(.escCutOff) }
            (escIsDown, escIsHeard, escHold, escHint) = (false, false, nil, nil)
            pipeline.interruptCancelKey()
            if pipeline.isRecording || (pipeline.startingCapture != nil && pipeline.pendingStartupStop == nil) {
                throw SequenceViolation(rule: .microphoneCloses, detail: "Still recording after the person left")
            }
        case .wakes: desktop.isAway = false
        case .command:
            guard desktop.isAway, !pipeline.isRecording else { return }
            let started = recorder.number
            do {
                try await pipeline.startFromAutomation()
                throw SequenceViolation(rule: .nothingWhileAway, detail: "A command started a dictation behind the lock screen")
            } catch let error as RecordingPrerequisiteError {
                guard error.kind == .away, recorder.number == started else {
                    throw SequenceViolation(rule: .nothingWhileAway, detail: "A command behind the lock screen: \(error.message)")
                }
            }
        case .unload: if !pipeline.isBusy { speech.ready.value = false }
        case .load(.ready): speech.loads.answer(.success(()))
        case .load(.fails):
            if speech.loads.count > 0 { reached.insert(.modelFailedToLoad) }
            speech.loads.answer(.failure(TranscriberError.modelNotDownloaded))
        case .speech(.neverAnswers):
            guard speech.decodes.count > 0, speech.limits.value > 0 else { return }
            reached.insert(.neverAnswered)
            try await advance(AppleSpeechDeadline.transcribing(recordedSeconds: Double(Self.limit)) + 1)
        case .appleSpeech(let on): speech.isLimited.value = on
        case .speech(let answer):
            if answer == .nothing, speech.decodes.count > 0 { reached.insert(.noWords) }
            if answer == .words || answer == .unsure, let active, recordings[active]?.isRetry == true { reached.insert(.retried) }
            if answer == .nothing, let active, speech.decodes.count == 1, recordings[active]?.isReview == false { recordings[active]?.givenUp = "a recording without words" }
            speech.decodes.answer(.success(answer))
        case .refinement(let answer): answers.answer(.success(answer))
        case .stubborn(let on): speech.stubborn.value = on
        case .slowComparison(let on):
            comparisonIsSlow = on
            comparisons.answersAlways(on ? nil : ())
        case .compared: comparisons.answer(.success(()))
        case .checksFirst(let on):
            var profile = profiles.activeProfile
            profile.reviewBeforePasting = on
            profiles.update(profile)
        case .answer(let answer): answerPanel(answer)
        case .refines(let on): settings.llm = on ? LLMConfig(kind: .openAICompatible, model: "fixture-model", timeoutSeconds: 600) : LLMConfig(kind: .none)
        case .output(let output):
            settings.outputDestination = output == .script ? .script : .cursor
            var profile = profiles.activeProfile
            profile.output = switch output {
            case .cursor, .script: nil
            case .copy: .copy
            case .file: ProfileOutput(kind: .file, filePath: directory.appendingPathComponent("notes.md").path)
            }
            profiles.update(profile)
        case .outputs(let work): outputsWork.value = work
        case .sendsWithShift(let on): settings.sendWithShift = on
        case .history(let works): historyWorks.value = works
        case .historySlow(let slow):
            historyIsSlow = slow
            saves.answersAlways(slow ? nil : ())
        case .saveAgain:
            // Home's button returns at once.
            Task { await self.pipeline.retryHistorySave() }
        case .retry(let which):
            guard !pipeline.isBusy, let kept = kept(which) else { return }
            pipeline.retryRecording(kept.info.id)
            if pipeline.isBusy { try begin(kept) }
        case .discard(let which):
            guard !pipeline.isBusy, let kept = kept(which) else { return }
            SequenceWords.number(kept.samples).map { recordings[$0]?.givenUp = "discarded" }
            pipeline.discardRecording(kept.info.id)
        case .remove(let scope): try await remove(scope)
        case .quit: try await quit()
        case .copyLast:
            guard let id = pipeline.copyableDictationID, let text = pipeline.lastOutcome?.final else { return }
            for number in numbers(in: text) { recordings[number]?.isCopiedByPerson = true }
            Task { await self.pipeline.copyLastDictation(id) }
        case .review:
            guard !pipeline.isBusy else { return }
            reviews += 1
            // Numbers of their own: a review is never delivered or saved.
            let number = 200 + reviews
            recordings[number] = Recording(isReview: true, givenUp: "a review", firstMessage: messages.count)
            pipeline.retranscribe { SequenceWords.samples(number, seconds: 2, silent: false) }
            active = number
        case .closeReview:
            // The sheet had to say something before the person closed it, even when an earlier
            // dictation is still being saved and `check` therefore waits.
            for number in unexplained where recordings[number]?.isReview == true {
                try checkExplained(number, saved: nil)
                recordings[number]?.endedByPerson = true
            }
            if let active, recordings[active]?.isReview == true { recordings[active]?.endedByPerson = true }
            pipeline.dismissReview()
        }
    }

    /// Seconds of audio the pipeline processes.
    private func seconds(_ number: Int) -> Double {
        min(recorder.captured[number, default: 0], recordings[number]?.keepsSeconds ?? .infinity)
    }
    private func hasGap(_ number: Int) -> Bool { recorder.missed[number, default: 0] >= 1 }

    /// The person ended a recording whose words nobody knows yet.
    private func giveUp(_ reason: String, said: Bool = true) {
        noteStart()
        guard let active else { return }
        if recordings[active]?.isRetry == false { recordings[active]?.givenUp = reason }
        if said { recordings[active]?.endedByPerson = true }
    }

    /// The dictation is about to be cancelled, by the menu or by holding Esc.
    private func noteCancel() {
        if pipeline.isSendPending { reached.insert(.cancelledSend); return }
        // Only words nobody has recognized yet may go. A retry keeps its audio.
        switch pipeline.state {
        case _ where isComparing: reached.insert(.cancelledComparing)
        case _ where panel != nil: reached.insert(.cancelledChecking)
        case .recording: reached.insert(.cancelledRecording)
        case .transcribing: reached.insert(.cancelledRecognizing)
        case .refining: reached.insert(.cancelledRefining)
        case .inserting where pipeline.deliveryAwaitingClipboard: reached.insert(desktop.isReading ? .cancelledReading : .cancelledWaiting)
        default: if pipeline.recordingRequest != nil { reached.insert(.cancelledStarting) }
        }
        let knowsWords = switch pipeline.state {
        case .refining, .inserting: true
        default: isComparing || panel != nil
        }
        guard knowsWords else { return giveUp("cancelled before its words were known") }
        guard let active else { return }
        recordings[active]?.endedByPerson = true
        if !pipeline.deliveryCommitted { recordings[active]?.isCancelled = true }
    }

    private func noteRelease() {
        noteStart()
        guard let active, pipeline.recordingRequest != nil, !pipeline.isRecording, recordings[active]?.released == false || !recorder.isRecording else { return }
        // Released while the microphone was opening, or a tap. Letting go again later ends nothing.
        if !recorder.isRecording || clock.now - recorder.startedAt < 0.3 { giveUp("a tap") }
        recordings[active]?.released = true
        if recorder.isRecording { recordings[active]?.keepsSeconds = clock.now - recorder.startedAt + DictationPipeline.releaseGraceSeconds }
    }

    /// Notices a recording the microphone has started.
    private func noteStart() {
        guard recorder.number > 0, recordings[recorder.number] == nil else { return }
        if let active { unexplained.append(active) }
        recordings[recorder.number] = Recording(firstMessage: messages.count, output: selectedOutput)
        active = recorder.number
    }

    /// Its destination is known. An early release ends this state at once, so waiting for a
    /// quiet moment would miss it.
    private func noteRecording() {
        noteStart()
        guard let active, recordings[active]?.reachedRecording == false else { return }
        recordings[active]?.reachedRecording = true
        let target = pipeline.insertionTargetAtStart
        let place = desktop.places.firstIndex { $0.processID == target?.processID }
        recordings[active]?.place = place
        recordings[active]?.knewField = target?.element != nil
        recordings[active]?.field = place.map { (desktop.places[$0].value, desktop.places[$0].caret) }
    }

    private func begin(_ kept: DictationPipeline.Recovery) throws {
        guard let number = SequenceWords.number(kept.samples) else { return }
        // `check` waits while an earlier dictation is still being saved, and by then this one is busy again.
        if unexplained.contains(number) { try checkExplained(number, saved: nil) }
        unexplained.removeAll { $0 == number }
        recordings[number]?.isRetry = true
        recordings[number]?.endedByPerson = false
        recordings[number]?.isCancelled = false
        recordings[number]?.firstMessage = messages.count
        active = number
    }

    private func kept(_ which: SequenceStep.Which) -> DictationPipeline.Recovery? {
        which == .oldest ? pipeline.recoveries.first : pipeline.recoveries.last
    }

    private func remove(_ scope: DataCleanupScope) async throws {
        // Settings waits for a slow save before it removes anything.
        guard !historyIsSlow, (try? pipeline.beginDataMaintenance()) != nil else { return }
        try await bounded("Cleanup") { try await self.pipeline.prepareDataRemoval(scope) }
        switch scope {
        case .history: try history.deleteHistoryKeepingAudio()
        case .audio: break
        default: try history.deleteAll()
        }
        pipeline.endDataMaintenance()
        let kept = Set(pipeline.recoveries.compactMap { SequenceWords.number($0.samples) })
        let rows = try savedNumbers()
        for number in recordings.keys {
            if scope == .audio { if !kept.contains(number), rows[number] == nil { recordings[number]?.givenUp = "its audio was removed" } }
            else if kept.contains(number) { recordings[number]?.isRemoved = true }
            else { recordings[number]?.givenUp = "History was removed" }
        }
    }

    /// Moves time in the order things are due, letting each finish.
    func advance(_ seconds: Double) async throws {
        let end = clock.now + seconds
        while let next = clock.next, next <= end + 1e-6 {
            // Monitors that look every few milliseconds need not run hundreds of times.
            clock.advance(to: next - clock.now < 0.05 ? min(end, clock.now + 0.1) : next)
            while clock.wakeNext() { try await settle() }
        }
        clock.advance(to: end)
    }

    // MARK: - Waiting

    /// Reading the clipboard takes a moment of real time, and no other unless its app does not answer.
    private var mayTimePass: Bool { !desktop.isReading || desktop.isReadingStuck }

    /// Everything that can happen has happened: the rest waits for a step.
    private var isSettled: Bool {
        if !mayTimePass { return false }
        if pipeline.recordingRequest != nil, !pipeline.isRecording {
            if speech.loads.count > 0 { return true }
            if !speech.ready.value, speech.decodes.count > 0 { return true }
            return recorder.isRecording && desktop.front == nil
        }
        switch pipeline.state {
        case _ where isComparing || panel != nil: return true
        case .recording: return !pipeline.isSavingHistory || saves.count > 0
        case .preparingModel, .transcribing:
            // With a time limit, time may pass only once the limit runs.
            return speech.loads.count > 0 || speech.decodes.count > 0 && (!speech.isLimited.value || speech.limits.value > 0)
        case .refining: return answers.count > 0
        case .inserting: return (pipeline.deliveryAwaitingClipboard || pipeline.isSendPending) && clock.next != nil
        case .idle, .failed, .notice:
            return !(pipeline.isFinishingDelivery || pipeline.isSavingHistory) || saves.count > 0
        }
    }

    func settle() async throws {
        let started = ContinuousClock.now
        var quiet = 0
        while quiet < 4 {
            await Task.yield()
            try await Task.sleep(for: .microseconds(300))
            noteStart()
            quiet = isSettled ? quiet + 1 : 0
            if ContinuousClock.now - started > .seconds(20) {
                throw SequenceViolation(rule: .workEnds, detail: "Still busy: \(pipeline.state), starting \(pipeline.recordingRequest != nil), saving \(pipeline.isSavingHistory)")
            }
        }
        if let active, pipeline.limitStop != nil { recordings[active]?.stoppedAtLimit = true }
    }

    // MARK: - What must always hold

    private func numbers(in text: String) -> [Int] {
        recordings.keys.filter { text.contains(SequenceWords.marker($0)) }
    }

    private func savedNumbers() throws -> [Int: [DictationRecord]] {
        var rows: [Int: [DictationRecord]] = [:]
        for row in try history.recent(limit: 500) { for number in numbers(in: row.rawTranscript) { rows[number, default: []].append(row) } }
        return rows
    }

    private func check() throws {
        func require(_ condition: Bool, _ rule: SequenceViolation.Rule, _ detail: @autoclosure () -> String) throws {
            if !condition { throw SequenceViolation(rule: rule, detail: detail()) }
        }
        let saved = try savedNumbers()
        let unsaved = Set(pipeline.unsavedHistory.flatMap { numbers(in: $0.record.rawTranscript) })
        let kept = pipeline.recoveries
        let keptNumbers = Set(kept.compactMap { SequenceWords.number($0.samples) })
        let clipboard = desktop.clipboardText
        noteSituations(saved: saved.values.flatMap { $0 }, unsaved: unsaved, clipboard: clipboard)

        try require(recorder.isRecording == (pipeline.isRecording || pipeline.startingCapture != nil), .microphoneCloses,
                    "Microphone open: \(recorder.isRecording), state \(pipeline.state)")
        muter.drain()
        try require(outputs.isMuted("speakers") == (recorder.isRecording && interrupted != recorder.number), .soundReturns,
                    "Speakers muted: \(outputs.isMuted("speakers")), microphone open: \(recorder.isRecording)")

        let keptWords = saidDiscarded.intersection(Set(saved.keys).union(unsaved).union(keptNumbers))
        try require(keptWords.isEmpty, .escIsHeld, "Said that recordings \(keptWords.sorted()) were discarded, but their words were kept")

        try require(desktop.postedAway == 0, .nothingWhileAway, "\(desktop.postedAway) keys posted behind the lock screen")

        let dictations = kept.filter { !$0.info.isReview }
        let keptSeconds = dictations.reduce(0) { $0 + $1.info.seconds }
        try require(dictations.count <= DictationPipeline.maximumPendingRecordings && keptSeconds <= Self.budget + 0.01 && kept.count - dictations.count <= 1,
                    .keptAudioIsBounded, "\(dictations.count) kept, \(keptSeconds) seconds")

        // A session ended when nothing works on it any more.
        if let ended = active, !pipeline.isBusy { unexplained.append(ended); active = nil }

        for (number, recording) in recordings {
            let pastes = desktop.posted.filter { $0.text.contains(SequenceWords.marker(number)) }
            let arrived = desktop.pasted.filter { $0.text.contains(SequenceWords.marker(number)) }
            let script = scripts.value.filter { $0.contains(SequenceWords.marker(number)) }
            let file = files.value.filter { $0.contains(SequenceWords.marker(number)) }
            try require(pastes.count + script.count + file.count <= 1, .deliveredOnce, "Recording \(number): \(pastes.count) pastes, \(script.count) scripts, \(file.count) files")
            if let paste = pastes.first {
                try require(paste.place == recording.place || (!recording.knewField && desktop.places[paste.place].showsCaret), .rightDestination,
                            "Recording \(number) was made for app \(recording.place.map(String.init) ?? "none") and pasted into \(paste.place)")
            }
            try require(!recording.isReview || (pastes + arrived).isEmpty && script.isEmpty && file.isEmpty && saved[number] == nil && !clipboard.contains(SequenceWords.marker(number)),
                        .deliveredOnce, "Review \(number) left History")
            if recording.isRemoved {
                let isCopied = clipboard.contains(SequenceWords.marker(number)) && !recording.isCopiedByPerson
                try require(pastes.isEmpty && script.isEmpty && file.isEmpty && !isCopied, .removedStaysPrivate,
                            "Recording \(number) was delivered after History was removed")
            }
            if recording.isChecked {
                let isCopied = clipboard.contains(SequenceWords.marker(number)) && !recording.isCopiedByPerson
                try require(pastes.isEmpty || recording.mayPaste, .answerIsFollowed, "Recording \(number) was pasted, and nobody chose Paste")
                try require(!isCopied || !pastes.isEmpty, .answerIsFollowed, "Recording \(number) was checked and then copied")
                try require(saved[number]?.contains { $0.submitted == true } != true, .answerIsFollowed, "Recording \(number) was checked and then sent")
            }
            if let rows = saved[number] {
                try require(rows.count == 1, .historyIsTrue, "Recording \(number) has \(rows.count) rows")
                let row = rows[0]
                let reached = !arrived.isEmpty || !file.isEmpty || (!script.isEmpty && row.outputSucceeded == true)
                if row.outputDestination != DictationRecord.copyDestination {
                    try require(row.outputSucceeded == true ? reached || pastes.first?.place == 2 : arrived.isEmpty || desktop.places[arrived[0].place].bundleID == "test.sequence.viewer",
                                .historyIsTrue, "Recording \(number): History says delivered \(String(describing: row.outputSucceeded)), arrived \(reached)")
                }
            }
            // The words are somewhere the person can get them back.
            guard number != active, recording.givenUp == nil, !recorder.silent.contains(number) else { continue }
            // One that never reached its recording state counts too, unless a message said so. That the
            // microphone stopped is no reason once the words were complete.
            let isUnsaid = messages.count == recording.firstMessage
                || recording.wasComplete && messages[recording.firstMessage].contains(AudioRecorderError.inputChanged.localizedDescription)
            guard recording.reachedRecording || (recording.released && isUnsaid), seconds(number) >= DictationPipeline.minimumRecordingSeconds else { continue }
            try require(saved[number] != nil || unsaved.contains(number) || keptNumbers.contains(number), .wordsSurvive,
                        "Recording \(number) (\(seconds(number)) s) is neither in History nor kept")
        }

        // An explanation can wait until a newer dictation has ended.
        if !pipeline.isFinishingDelivery, pipeline.unsaidNotices.isEmpty {
            for number in unexplained { try checkExplained(number, saved: saved[number]?.first) }
            unexplained = []
        }

        let pastedTotal = desktop.posted.count
        try require(desktop.returns.count <= pastedTotal, .sendsSafely, "\(desktop.returns.count) returns after \(pastedTotal) pastes")
        for row in try history.recent(limit: 500) where row.submitted == true {
            for number in numbers(in: row.rawTranscript) {
                try require(recordings[number]?.stoppedAtLimit == false && !hasGap(number) && recordings[number]?.isRetry == false
                                && recordings[number]?.isLeft == false, .sendsSafely,
                            "Recording \(number) misses words, is a retry or was left behind, and was sent")
            }
        }

        if !pipeline.isBusy, !pipeline.isFinishingDelivery {
            let left: [(String, Bool)] = [
                ("speech engine pin", pipeline.speechSessionPin != nil), ("refinement preparation", pipeline.refinementPreparation != nil),
                ("capture", pipeline.startingCapture != nil), ("release", pipeline.pendingStartupStop != nil || pipeline.stopping),
                ("retry", pipeline.retryingRecovery != nil), ("recording", pipeline.recordingAtStart != nil || pipeline.recordingStartedAt != nil || pipeline.recordingLimit != nil),
                ("cancelled words", pipeline.keepCancelledText != nil), ("send", pipeline.isSendPending), ("clipboard wait", pipeline.deliveryAwaitingClipboard),
                ("recording window", pipeline.holdsRecordingWindow), ("recording notice", pipeline.limitStop != nil || pipeline.captureGap != nil),
                ("explanation", !pipeline.unsaidNotices.isEmpty && pipeline.state == .idle && clock.next == nil), ("badge", pipeline.recordingBadge != nil),
                ("text to check", panel != nil || pipeline.isReviewOpen || pipeline.onKeepReviewDraft != nil),
                ("explanation of Esc", pipeline.showsCancelHint || pipeline.cancelHintTask != nil), ("Esc", pipeline.cancelHold != nil && !escIsHeard),
                ("ignored press", pipeline.ignoredPress != nil || pipeline.ignoredHold != nil && ignoredHold == nil),
            ]
            let names = left.filter(\.1).map(\.0)
            try require(names.isEmpty, .leavesNothingBehind, "Idle, but still holds: \(names.joined(separator: ", "))")
        }

        // The person's copy, or words they were told to paste. While a paste is under way or
        // waits to be undone, its text is there too.
        let copied = numbers(in: clipboard)
        if copied.isEmpty, clipboard != desktop.userCopy {
            // Only an app that did not answer for five seconds loses what it held, and the person hears about it.
            try require(clipboard.isEmpty && desktop.secondsWaitedForUserCopy > 4.85, .clipboardReturns,
                        "The clipboard holds “\(clipboard)” after a wait of \(desktop.secondsWaitedForUserCopy) s")
            reached.insert(.lostCopy)
            try require(pipeline.isBusy || pipeline.isFinishingDelivery || messages.contains { $0.contains(TextInserter.lostClipboardNotice) },
                        .failureIsExplained, "What the person had copied is gone, and nothing said so")
        } else if copied.isEmpty, desktop.secondsWaitedForUserCopy > 4.85 { reached.insert(.keptPartOfCopy) }
        let reading = desktop.readingSeconds(at: clock.now)
        try require(reading < (pipeline.state == .inserting ? 5.15 : 1.15), .workEnds, "Still waits for the old clipboard after \(reading) s")
        guard !pipeline.isBusy, !pipeline.isFinishingDelivery, !pipeline.inserter.hasPendingClipboardRestoration else { return }
        for number in copied where recordings[number]?.isCopiedByPerson == false {
            try require(mayStayOnClipboard(number), .clipboardReturns, "Recording \(number) is still on the clipboard")
        }
    }

    /// Copy Only, and a paste that failed or that nobody can confirm, leave their text to paste.
    /// App 2 cannot confirm a paste either, but Glyvox knows that and undoes it.
    private func mayStayOnClipboard(_ number: Int) -> Bool {
        // A checked text that could not be pasted is in History only.
        guard let recording = recordings[number], !recording.isCancelled, !recording.isChecked else { return false }
        let marker = SequenceWords.marker(number)
        let isDelivered = desktop.pasted.contains { $0.text.contains(marker) && desktop.places[$0.place].showsCaret }
            || desktop.posted.contains { $0.text.contains(marker) && $0.place == 2 }
        return recording.output == .copy || recording.output == .cursor && !isDelivered
    }

    private func noteSituations(saved rows: [DictationRecord], unsaved: Set<Int>, clipboard: String) {
        func note(_ situation: Situation, _ happened: Bool) { if happened { reached.insert(situation) } }
        note(.pasted, desktop.pasted.contains { desktop.places[$0.place].showsCaret })
        note(.pasteIgnored, desktop.posted.count > desktop.pasted.count)
        note(.pastedUnconfirmed, rows.contains { $0.deliveryStatus == .sentUnverified })
        note(.pastedWithoutField, desktop.pasted.contains { $0.place == 3 })
        note(.copied, !numbers(in: clipboard).isEmpty)
        note(.copiedAway, desktop.isAway && !numbers(in: clipboard).isEmpty)
        note(.ranScript, !scripts.value.isEmpty)
        note(.wroteFile, !files.value.isEmpty)
        note(.outputFailed, !outputsWork.value && rows.contains { $0.outputSucceeded == false && $0.outputDestination != nil && $0.outputDestination != "cursor" })
        note(.refined, rows.contains { $0.finalText.hasPrefix("Please") })
        note(.refinementFailed, rows.contains { $0.error != nil && $0.finalText.hasPrefix("please") && $0.outputSucceeded == true })
        note(.pressedReturn, !desktop.returns.isEmpty)
        note(.stoppedAtLimit, recordings.values.contains(where: \.stoppedAtLimit))
        note(.missedAudio, recorder.missed.values.contains { $0 >= 1 })
        note(.releasedWhileStarting, pipeline.pendingStartupStop != nil)
        note(.keptForRetry, !pipeline.recoveries.isEmpty)
        note(.keptThree, pipeline.recoveries.count >= 3)
        note(.reviewed, pipeline.reviewOutcome != nil)
        note(.savedAfterRemoval, recordings.contains { number, recording in recording.isRemoved && rows.contains { $0.rawTranscript.contains(SequenceWords.marker(number)) } })
        note(.savedLater, reached.contains(.unsaved) && unsaved.isEmpty && historyWorks.value && !rows.isEmpty)
        note(.unsaved, !unsaved.isEmpty && pipeline.historyStorageError != nil)
        note(.unsavedAndNowhereElse, pipeline.historyStorageError != nil && pipeline.unsavedHistory.contains { $0.record.error.map(Self.pointsToHistory) == true })
        note(.recordedWhileSaving, pipeline.isRecording && pipeline.isFinishingDelivery)
        note(.waitedForClipboard, pipeline.deliveryAwaitingClipboard)
    }

    private func checkExplained(_ number: Int, saved: DictationRecord?) throws {
        guard let recording = recordings[number], !recording.endedByPerson else { return }
        let seconds = seconds(number)
        // The failure before a retry already said what the recording misses.
        let misses = !recording.isRetry && (recording.stoppedAtLimit || hasGap(number))
        let marker = SequenceWords.marker(number)
        // History may be unavailable, which is said once and not with every dictation (AD-299).
        // An editor that draws its own text (app 2) cannot say whether a paste arrived.
        let delivered = saved?.outputSucceeded == true || files.value.contains { $0.contains(marker) }
            || saved == nil && ((outputsWork.value && scripts.value.contains { $0.contains(marker) })
                || desktop.pasted.contains { $0.text.contains(marker) && desktop.places[$0.place].showsCaret }
                || desktop.posted.contains { $0.text.contains(marker) && $0.place == 2 })
        let isShort = recording.reachedRecording && seconds < 3 && !recording.isRetry && !recording.isReview
        let hasNoWords = recorder.silent.contains(number) || recording.givenUp == "a recording without words" || seconds < 0.3
        if delivered, !misses { return }
        // Nothing was lost by stopping it early either; only a gap may have held words.
        if isShort, hasNoWords, !hasGap(number) { return }
        // Remove History takes the result with it.
        if recording.givenUp == "History was removed" { return }
        let said = messages.count > recording.firstMessage || (recording.isReview && (pipeline.reviewOutcome != nil || pipeline.lastIssue != nil))
        if !said {
            throw SequenceViolation(rule: .failureIsExplained, detail: "Recording \(number) (\(seconds) s) ended without a word: delivered \(delivered), misses a part \(misses)")
        }
    }

    private func savedOrWaiting() -> [(record: DictationRecord, isSaved: Bool)] {
        ((try? history.recent(limit: 500)) ?? []).map { ($0, true) } + pipeline.unsavedHistory.map { ($0.record, false) }
    }

    private static func pointsToHistory(_ text: String) -> Bool { text.contains("from History") || text.contains("See History") }
    private static func saysUnsaved(_ text: String) -> Bool { text.contains("could not be saved in History") }

    /// Until saving has finished, a message may expect that it works. After that it must be true (AD-358).
    private func checkWhatStaysOnScreen() throws {
        guard let unread, !pipeline.isFinishingDelivery else { return }
        var time: (hour: Int, minute: Int)?
        for line in unread.text.components(separatedBy: "\n") {
            time = Self.namedTime(in: line) ?? time
            guard Self.pointsToHistory(line) else { continue }
            let isThere = savedOrWaiting().contains { item in
                item.isSaved && (time.map { Self.began(item.record, at: $0) } ?? (item.record.rawTranscript == pipeline.lastOutcome?.raw))
            }
            if !isThere { throw SequenceViolation(rule: .guidanceIsTrue, detail: "“\(line)” is still on screen, but the text is not there") }
        }
    }

    /// The time by which a message names an earlier dictation.
    private static func namedTime(in line: String) -> (hour: Int, minute: Int)? {
        guard let named = line.firstMatch(of: #/^Earlier dictation \((\d+):(\d+)\): /#) else { return nil }
        return Int(named.1).flatMap { hour in Int(named.2).map { (hour, $0) } }
    }

    /// History rounds to a millisecond, which can carry a dictation into the next minute.
    private static func began(_ record: DictationRecord, at time: (hour: Int, minute: Int)) -> Bool {
        [0, -0.001].contains { rounding in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: record.createdAt.addingTimeInterval(rounding))
            return parts.hour == time.hour && parts.minute == time.minute
        }
    }

    /// A message without a time is about the newest dictation; one with a time about the
    /// dictation History lists at that time.
    private func checkGuidance(_ message: String, _ records: [(record: DictationRecord, isSaved: Bool)]) throws {
        var time: (hour: Int, minute: Int)?
        var pointsToHistory = false, saysUnsaved = false
        for line in message.components(separatedBy: "\n") {
            if let named = Self.namedTime(in: line) { time = named; (pointsToHistory, saysUnsaved) = (false, false) }
            pointsToHistory = pointsToHistory || Self.pointsToHistory(line)
            saysUnsaved = saysUnsaved || Self.saysUnsaved(line)
            if pointsToHistory, saysUnsaved { throw SequenceViolation(rule: .guidanceIsTrue, detail: "“\(message)” sends people to a text that it says is not saved") }
            let isKept = line.contains("kept in History"), isCopied = line.contains("Copy it from Home"), isRetried = line.contains("Choose Retry Saving on Home")
            guard isKept || isCopied || isRetried else { continue }
            let meant = records.filter { item in
                time.map { Self.began(item.record, at: $0) } ?? (item.record.rawTranscript == pipeline.lastOutcome?.raw)
            }
            // Copy Last Dictation on Home is always the newest text, Retry Saving any that waits.
            let isTrue = meant.contains { $0.record.outputSucceeded == false && $0.isSaved == isKept } && (!isCopied || time == nil)
            if !isTrue { throw SequenceViolation(rule: .guidanceIsTrue, detail: "“\(line)” does not fit \(meant.count) dictations") }
        }
    }

    // MARK: - The end

    /// Lets time pass while `work` runs, and says so when it never ends.
    private func bounded(_ name: String, _ work: @escaping @MainActor () async throws -> Void) async throws {
        var result: Result<Void, any Error>?
        let task = Task { @MainActor in
            do { try await work(); result = .success(()) } catch { result = .failure(error) }
        }
        let started = ContinuousClock.now
        while result == nil {
            if mayTimePass, let next = clock.next { clock.advance(to: next); _ = clock.wakeNext() }
            try await Task.sleep(for: .microseconds(300))
            if ContinuousClock.now - started > .seconds(20) {
                task.cancel()
                throw SequenceViolation(rule: .workEnds, detail: "\(name) never finished: \(pipeline.state), \(saves.count) saves waiting")
            }
        }
        try result?.get()
    }

    /// Quits in the middle of whatever is going on, as `AppDelegate` does: what is delivered is
    /// saved first, then the person confirms that the rest may go. Every word already known at that
    /// moment is in History when the process ends, with nothing left to happen by luck (AD-327).
    /// Audio kept for retry goes too, which the app says before it asks. While History refuses, the
    /// app says that as well; here the person then stays until it works.
    func quit(savesFirst: Bool = true) async throws {
        historyWorks.value = true
        historyIsSlow = false
        saves.answersAlways(())
        if savesFirst, pipeline.hasPendingDelivery || pipeline.hasUnsavedDictations {
            try await bounded("Saving before quitting") { await self.pipeline.finishDeliveryForQuit() }
        }
        noteStart()
        let stage: Situation = switch pipeline.state {
        case _ where isComparing: .quitComparing
        case _ where panel != nil: .quitChecking
        case .recording: .quitRecording
        case .preparingModel, .transcribing: .quitRecognizing
        case .refining: .quitRefining
        case .inserting: .quitDelivering
        case .idle, .failed, .notice: pipeline.recordingRequest == nil ? .quitIdle : .quitStarting
        }
        reached.insert(stage)
        if stage == .quitDelivering, desktop.isReading { reached.insert(.quitReading) }
        let knowsWords = [.quitRefining, .quitComparing, .quitChecking, .quitDelivering].contains(stage)
        let ended = stage == .quitIdle ? nil : active
        if let ended {
            recordings[ended]?.endedByPerson = true
            if knowsWords { recordings[ended]?.isCancelled = !pipeline.deliveryCommitted }
            else if recordings[ended]?.isRetry == false { recordings[ended]?.givenUp = "the app quit before its words were known" }
        }
        let promise = pipeline.dictationAtQuit
        pipeline.beginQuitting()
        (owesExplanation, ignoredHold) = (false, nil)
        try await bounded("Quitting") { await self.pipeline.finishDeliveryForQuit() }
        hasQuit = true
        unexplained = []
        if pipeline.hasUnsavedDictations { throw SequenceViolation(rule: .wordsSurvive, detail: "Quit with unsaved words although History works") }
        if pipeline.isBusy || pipeline.hasPendingDelivery { throw SequenceViolation(rule: .workEnds, detail: "Quit while still at work: \(pipeline.state)") }
        if pipeline.hasWordsToSave { throw SequenceViolation(rule: .wordsSurvive, detail: "Quit while words were still on their way to History") }
        if let ended {
            let isSaved = try savedNumbers()[ended] != nil
            if promise == .text, !isSaved { throw SequenceViolation(rule: .wordsSurvive, detail: "The app said recording \(ended) would be saved") }
            if promise == .speech, isSaved { throw SequenceViolation(rule: .wordsSurvive, detail: "The app said recording \(ended) would be lost") }
        }
        if knowsWords, let ended, recordings[ended]?.isRetry == false, recordings[ended]?.isReview == false, try savedNumbers()[ended] == nil {
            throw SequenceViolation(rule: .wordsSurvive, detail: "Recording \(ended) was understood, and quitting lost it")
        }
    }

    /// Lets everything finish the ordinary way, then quits.
    func finish() async throws {
        guard !hasQuit else { return }
        isFinishing = true
        try await run(.escUp)
        try await run(.history(works: true))
        try await run(.historySlow(false))
        try await run(.stubborn(false))
        try await run(.slowComparison(false))
        if desktop.isAway { try await run(.wakes) }
        if desktop.front == nil { try await run(.arrive(0)) }
        for _ in 0..<40 where pipeline.isBusy || speech.decodes.count + speech.loads.count > 0 {
            if speech.loads.count > 0 { try await run(.load(.ready)) }
            else if speech.decodes.count > 0 { try await run(.speech(.words)) }
            else if answers.count > 0 { try await run(.refinement(.words)) }
            else if panel != nil { try await run(.answer(.paste)) }
            else if pipeline.isRecording, !pipeline.stopping { try await run(.release) }
            else { try await run(.wait(3)) }
        }
        if pipeline.isBusy { throw SequenceViolation(rule: .workEnds, detail: "Never finished: \(pipeline.state)") }
        try await run(.wait(30))
        if pipeline.state != .idle { throw SequenceViolation(rule: .workEnds, detail: "A notice never went away: \(pipeline.state)") }
        if pipeline.inserter.hasPendingClipboardRestoration { throw SequenceViolation(rule: .clipboardReturns, detail: "The clipboard was never given back") }
        try await bounded("Quitting") { await self.pipeline.finishDeliveryForQuit() }
        try check()
        if pipeline.hasUnsavedDictations { throw SequenceViolation(rule: .wordsSurvive, detail: "Quit with unsaved words although History works") }
    }
}
#endif
