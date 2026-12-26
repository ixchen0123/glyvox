import AppKit
import AVFoundation
import Foundation
@testable import GlyvoxCore
import SQLite3
import Synchronization

/// One thing a person, a service or the Mac does to Transcribe. The description is the Swift that repeats it.
enum TranscribeStep: Equatable, CustomStringConvertible {
    enum Pick { case newest, oldest }
    /// Text only, the same with refinement, Whisper's own word times (whose speakers come last), timed segments (whose speakers
    /// come first), or a provider.
    enum Mode: CaseIterable { case text, refined, words, wordsAndSpeakers, segments, speakers, cloud
        var identifiesSpeakers: Bool { self == .speakers || self == .wordsAndSpeakers }
        var isTextOnly: Bool { self == .text || self == .refined }
    }
    /// An online service can also ask to slow down, refuse the key, or fail with all of the audio in its hands.
    enum Answer { case works, fails, nothing, limited, locked, down
        /// What the service answers; nil for the answers every engine has.
        var refusal: TranscriberError? {
            switch self {
            case .works, .fails, .nothing: nil
            case .limited: .http(status: 429, body: "")
            case .locked: .http(status: 401, body: "")
            case .down: .http(status: 503, body: "")
            }
        }
    }
    /// Low leaves room for the finished file, not for going on.
    enum Disk { case fine, low, full }
    enum Refusal: CaseIterable { case nothing, everything, newTranscripts, changes, names }

    case record, recordSlowly, sound(Double), stopRecording, cancelStart, interrupt, reachLimit, sleeps, switchesUser, recover(Pick)
    case importFile(Mode), transcribe(Pick, Mode), resume(Pick), resumeWithoutSpeakers(Pick), keepAsIs(Pick), cancelWork
    case submit(Int, Mode, TranscriptionJobOptions.Keep), submitRecording(Pick, Mode)
    case cancelJob(Pick), resumeJob(Pick), retryJob(Pick), retryWithoutSpeakers(Pick), removeJob(Pick), collect(Pick)
    case edit(Pick), summarize(Pick), summarizeFirst(Pick), deleteTranscript(Pick), deleteRecording(Pick)
    case dictate, cancelDictation, changeSetup
    /// Another provider's model, the button that tries waiting files again, a service that refuses every
    /// file, and a Mac without a network.
    case changeModel, continueHeld, service(refuses: Bool), network(works: Bool)
    case answer(Answer), finishWork, answerLate, slowToStop(Bool)
    case disk(Disk), history(refuses: Refusal), list(works: Bool)
    /// Whether the list of copies to delete at providers can be saved, and a provider that deletes what it names.
    case copies(works: Bool), deleteCopies
    /// A recording's file is out of reach, as when its folder was moved, and comes back.
    case hideAudio(Pick), returnAudio
    case cleanUp(DataCleanupScope, stopsBefore: Int?), cleanUpAgain
    case wait(Double), quit, crash

    var changesJob: Bool {
        switch self {
        case .cancelJob, .resumeJob, .retryJob, .retryWithoutSpeakers, .removeJob, .collect: true
        default: false
        }
    }

    var description: String {
        func dots(_ value: Any) -> String { "." + String(describing: value) }
        return switch self {
        case .sound(let seconds): ".sound(\(seconds))"
        case .recover(let pick): ".recover(\(dots(pick)))"
        case .importFile(let mode): ".importFile(\(dots(mode)))"
        case .transcribe(let pick, let mode): ".transcribe(\(dots(pick)), \(dots(mode)))"
        case .resume(let pick): ".resume(\(dots(pick)))"
        case .resumeWithoutSpeakers(let pick): ".resumeWithoutSpeakers(\(dots(pick)))"
        case .keepAsIs(let pick): ".keepAsIs(\(dots(pick)))"
        case .submit(let count, let mode, let keep): ".submit(\(count), \(dots(mode)), \(dots(keep)))"
        case .submitRecording(let pick, let mode): ".submitRecording(\(dots(pick)), \(dots(mode)))"
        case .cancelJob(let pick): ".cancelJob(\(dots(pick)))"
        case .resumeJob(let pick): ".resumeJob(\(dots(pick)))"
        case .retryJob(let pick): ".retryJob(\(dots(pick)))"
        case .retryWithoutSpeakers(let pick): ".retryWithoutSpeakers(\(dots(pick)))"
        case .removeJob(let pick): ".removeJob(\(dots(pick)))"
        case .collect(let pick): ".collect(\(dots(pick)))"
        case .edit(let pick): ".edit(\(dots(pick)))"
        case .summarize(let pick): ".summarize(\(dots(pick)))"
        case .summarizeFirst(let pick): ".summarizeFirst(\(dots(pick)))"
        case .deleteTranscript(let pick): ".deleteTranscript(\(dots(pick)))"
        case .deleteRecording(let pick): ".deleteRecording(\(dots(pick)))"
        case .answer(let answer): ".answer(\(dots(answer)))"
        case .slowToStop(let slow): ".slowToStop(\(slow))"
        case .disk(let disk): ".disk(\(dots(disk)))"
        case .history(let refusal): ".history(refuses: \(dots(refusal)))"
        case .list(let works): ".list(works: \(works))"
        case .copies(let works): ".copies(works: \(works))"
        case .cleanUp(let scope, let step): ".cleanUp(\(dots(scope)), stopsBefore: \(step.map(String.init) ?? "nil"))"
        case .wait(let seconds): ".wait(\(seconds))"
        case .hideAudio(let pick): ".hideAudio(\(dots(pick)))"
        case .returnAudio: ".returnAudio"
        case .record: ".record"
        case .recordSlowly: ".recordSlowly"
        case .stopRecording: ".stopRecording"
        case .cancelStart: ".cancelStart"
        case .interrupt: ".interrupt"
        case .reachLimit: ".reachLimit"
        case .sleeps: ".sleeps"
        case .switchesUser: ".switchesUser"
        case .cancelWork: ".cancelWork"
        case .dictate: ".dictate"
        case .cancelDictation: ".cancelDictation"
        case .changeSetup: ".changeSetup"
        case .changeModel: ".changeModel"
        case .continueHeld: ".continueHeld"
        case .service(let refuses): ".service(refuses: \(refuses))"
        case .network(let works): ".network(works: \(works))"
        case .finishWork: ".finishWork"
        case .answerLate: ".answerLate"
        case .cleanUpAgain: ".cleanUpAgain"
        case .deleteCopies: ".deleteCopies"
        case .quit: ".quit"
        case .crash: ".crash"
        }
    }
}

extension TranscribeStep {
    /// What a batch of sequences has to do at least once.
    enum Kind: String, CaseIterable {
        case record, recordSlowly, sound, stopRecording, cancelStart, interrupt, reachLimit, sleeps, switchesUser, recover
        case importFile, transcribe, resume, resumeWithoutSpeakers, keepAsIs, cancelWork, submit, submitRecording
        case cancelJob, resumeJob, retryJob, retryWithoutSpeakers, removeJob, collect
        case edit, summarize, summarizeFirst, deleteTranscript, deleteRecording, dictate, cancelDictation, changeSetup
        case changeModel, continueHeld, serviceRefuses, serviceAccepts, networkGoes, networkReturns, answerLimited, answerLocked, answerDown
        case answerWorks, answerFails, answerNothing, finishWork, answerLate, slowToStop, diskFine, diskLow, diskFull
        case historyWorks, historyRefusesEverything, historyRefusesNewTranscripts, historyRefusesChanges, historyRefusesNames, list, copies, deleteCopies
        case hideAudio, returnAudio, cleanUpHistory, cleanUpAudio, cleanUpBoth, cleanUpAgain, wait, quit, crash
    }

    var kind: Kind {
        switch self {
        case .record: .record
        case .recordSlowly: .recordSlowly
        case .sound: .sound
        case .stopRecording: .stopRecording
        case .cancelStart: .cancelStart
        case .interrupt: .interrupt
        case .reachLimit: .reachLimit
        case .sleeps: .sleeps
        case .switchesUser: .switchesUser
        case .recover: .recover
        case .importFile: .importFile
        case .transcribe: .transcribe
        case .resume: .resume
        case .resumeWithoutSpeakers: .resumeWithoutSpeakers
        case .keepAsIs: .keepAsIs
        case .cancelWork: .cancelWork
        case .submit: .submit
        case .submitRecording: .submitRecording
        case .cancelJob: .cancelJob
        case .resumeJob: .resumeJob
        case .retryJob: .retryJob
        case .retryWithoutSpeakers: .retryWithoutSpeakers
        case .removeJob: .removeJob
        case .collect: .collect
        case .edit: .edit
        case .summarize: .summarize
        case .summarizeFirst: .summarizeFirst
        case .deleteTranscript: .deleteTranscript
        case .deleteRecording: .deleteRecording
        case .dictate: .dictate
        case .cancelDictation: .cancelDictation
        case .changeSetup: .changeSetup
        case .changeModel: .changeModel
        case .continueHeld: .continueHeld
        case .service(let refuses): refuses ? .serviceRefuses : .serviceAccepts
        case .network(let works): works ? .networkReturns : .networkGoes
        case .answer(.limited): .answerLimited
        case .answer(.locked): .answerLocked
        case .answer(.down): .answerDown
        case .answer(.works): .answerWorks
        case .answer(.fails): .answerFails
        case .answer(.nothing): .answerNothing
        case .finishWork: .finishWork
        case .answerLate: .answerLate
        case .slowToStop: .slowToStop
        case .disk(.fine): .diskFine
        case .disk(.low): .diskLow
        case .disk(.full): .diskFull
        case .history(.nothing): .historyWorks
        case .history(.everything): .historyRefusesEverything
        case .history(.newTranscripts): .historyRefusesNewTranscripts
        case .history(.changes): .historyRefusesChanges
        case .history(.names): .historyRefusesNames
        case .list: .list
        case .copies: .copies
        case .deleteCopies: .deleteCopies
        case .hideAudio: .hideAudio
        case .returnAudio: .returnAudio
        case .cleanUp(.history, _): .cleanUpHistory
        case .cleanUp(.audio, _): .cleanUpAudio
        case .cleanUp: .cleanUpBoth
        case .cleanUpAgain: .cleanUpAgain
        case .wait: .wait
        case .quit: .quit
        case .crash: .crash
        }
    }
}

struct TranscribeViolation: Error {
    enum Rule: String {
        case audioSurvives = "Recorded audio is never lost without a word"
        case deletedStaysDeleted = "What was deleted never comes back"
        case editsSurvive = "No late result replaces what a person changed"
        case oneRunner = "One transcript never runs twice at the same time"
        case nothingLeftRunning = "Work that ended does not look like work in progress"
        case queueMoves = "The queue goes on whenever it may"
        case failuresExplained = "Every failure says why"
        case messagesAreTrue = "A message about the audio is true"
        case continues = "Everything unfinished can be finished later"
        case rightWords = "A transcript holds the words of its own recording, each once"
        case heardOnce = "Speech whose words are saved is not sent again, and they are refined"
        case answerAwaited = "A dictation does not stop a service that has all of a queued section"
        case keepsWhatWasAsked = "A job leaves in Transcribe what it was asked to keep"
        case providerCopies = "No provider keeps audio that nothing here names"
        case staysFinished = "A transcript with all its words stays finished"
        case noLeftovers = "No working copy stays behind"
        case oneTranscript = "Trying a recording again makes no second transcript"
        case workEnds = "Work ends"
        case paidOnce = "Audio a service may charge for is never sent again by itself"
        case holdsEnd = "What files wait for is over, on its way, or up to the person"
        case holdsSurvive = "Why files wait is still known after a restart"
        case staysAwake = "The Mac stays awake for work, and only for work"
    }
    let rule: Rule
    let detail: String
}

struct TranscribeRefusal: LocalizedError { var errorDescription: String? { "Refused by the test." } }

/// Every engine, provider and device Transcribe asks. A call waits until the test answers it.
final class TranscribeDesk: Sendable {
    enum Kind: String, Sendable { case capture, decoding, text, refining, dictation, speakers, upload, job, summary, removal }
    private struct Call { let id: UUID; let kind: Kind; let continuation: CheckedContinuation<TranscribeStep.Answer, any Error> }
    private struct State {
        var waiting: [Call] = []
        /// Decoders that did not stop when they were told to.
        var late: [Call] = []
        var always = false
        var closed = false
        var ignoresCancellation = false
    }
    private let state = Mutex(State())
    var waiting: [Kind] { state.withLock { $0.waiting.map(\.kind) } }
    var late: Int { state.withLock { $0.late.count } }
    /// File IDs a provider holds.
    let held = Mutex<Set<String>>([])
    /// Those the list of copies on disk names; nil while it cannot be saved. `CloudCopiesTests` checks the list itself.
    let listed = Mutex<Set<String>>([])
    let listsCopies = Mutex(true)
    /// How often each sound was sent to the speech model of a text-only transcript.
    let heard = Mutex<[Int: Int]>([:])
    /// Sounds whose refinement failed or gave nothing: they keep the recognized words.
    let unpolished = Mutex<Set<Int>>([])
    /// Sounds a service had completely when it failed, so that it may charge for them, and those of them
    /// that were sent once more although nobody asked for it.
    let paid = Mutex<Set<Int>>([]), paidTwice = Mutex<Set<Int>>([])
    /// Tells the queue that a failure cost nothing although it may have, to show that `paidOnce` sees it.
    let hidesCharges = Mutex(false)
    /// Makes another job whoever asked, for the same reason.
    let alwaysOrdersAgain = Mutex(false)
    /// Every file is turned away at once.
    let refuses = Mutex(false)
    private struct Network { var isGone = false; var watchers: [UUID: AsyncStream<Bool>.Continuation] = [:] }
    private let network = Mutex(Network())
    var isOffline: Bool { network.withLock(\.isGone) }
    func setOffline(_ isGone: Bool) {
        network.withLock { $0.isGone = isGone; $0.watchers.values.forEach { $0.yield(isGone) } }
    }
    func offlineStates() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            let id = UUID()
            continuation.onTermination = { [weak self] _ in self?.network.withLock { _ = $0.watchers.removeValue(forKey: id) } }
            network.withLock { $0.watchers[id] = continuation; continuation.yield($0.isGone) }
        }
    }

    /// Only online services refuse. Everything else fails without saying more.
    func ask(_ kind: Kind) async throws -> TranscribeStep.Answer {
        let isService = kind == .text || kind == .upload || kind == .job
        if isService, refuses.withLock({ $0 }) { return .limited }
        let answer = try await wait(for: kind)
        return !isService && answer.refusal != nil ? .fails : answer
    }

    private func wait(for kind: Kind) async throws -> TranscribeStep.Answer {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let answer: Result<TranscribeStep.Answer, any Error>? = state.withLock { state in
                    if state.closed { return .failure(CancellationError()) }
                    if state.always { return .success(.works) }
                    state.waiting.append(Call(id: id, kind: kind, continuation: continuation))
                    return nil
                }
                if let answer { continuation.resume(with: answer) } else if Task.isCancelled { stop(id) }
            }
        } onCancel: { stop(id) }
    }

    private func stop(_ id: UUID) {
        let call: Call? = state.withLock { state in
            guard let index = state.waiting.firstIndex(where: { $0.id == id }) else { return nil }
            let call = state.waiting.remove(at: index)
            // Only a decoder window has a deadline that goes on without it.
            guard state.ignoresCancellation, call.kind == .decoding, !state.closed else { return call }
            state.late.append(call)
            return nil
        }
        call?.continuation.resume(throwing: CancellationError())
    }

    func answer(_ answer: TranscribeStep.Answer) {
        state.withLock { $0.waiting.isEmpty ? nil : $0.waiting.removeFirst() }?.continuation.resume(returning: answer)
    }
    func answerLate() { state.withLock { let late = $0.late; $0.late = []; return late }.forEach { $0.continuation.resume(returning: .works) } }
    func ignoreCancellation(_ ignores: Bool) { state.withLock { $0.ignoresCancellation = ignores } }
    func answerAlways(_ always: Bool) {
        let calls = state.withLock { state in
            state.always = always
            defer { if always { state.waiting = [] } }
            return always ? state.waiting : []
        }
        calls.forEach { $0.continuation.resume(returning: .works) }
    }
    /// The process is gone: nothing it asked for arrives any more.
    func close() {
        let calls = state.withLock { state in
            state.closed = true
            defer { state.waiting = []; state.late = [] }
            return state.waiting + state.late
        }
        calls.forEach { $0.continuation.resume(throwing: CancellationError()) }
    }
}

/// Time that moves only when a test says so.
final class TranscribeClock: Sendable {
    private struct Sleeper { let id: UUID; let deadline: Double; let continuation: CheckedContinuation<Void, any Error> }
    private struct State { var now: Double; var sleepers: [Sleeper] = []; var closed = false }
    private let state: Mutex<State>
    private let start: Date
    init(start: Date, now: Double) { self.start = start; state = Mutex(State(now: now)) }

    var now: Double { state.withLock(\.now) }
    var date: Date { start.addingTimeInterval(now) }
    var next: Double? { state.withLock { $0.sleepers.map(\.deadline).min() } }

    func sleep(_ seconds: Double) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let closed = state.withLock { state in
                    if !state.closed { state.sleepers.append(Sleeper(id: id, deadline: state.now + seconds, continuation: continuation)) }
                    return state.closed
                }
                if closed { continuation.resume(throwing: CancellationError()) } else if Task.isCancelled { cancel(id) }
            }
        } onCancel: { cancel(id) }
    }
    private func cancel(_ id: UUID) {
        take { $0.id == id }.forEach { $0.resume(throwing: CancellationError()) }
    }
    private func take(_ matches: (Sleeper) -> Bool) -> [CheckedContinuation<Void, any Error>] {
        state.withLock { state in
            let found = state.sleepers.filter(matches)
            state.sleepers.removeAll(where: matches)
            return found.map(\.continuation)
        }
    }
    func move(to time: Double) { state.withLock { $0.now = max($0.now, time) } }
    /// Wakes everyone who is due.
    func wake() { let now = now; take { $0.deadline <= now + 1e-6 }.forEach { $0.resume() } }
    func close() {
        state.withLock { $0.closed = true }
        take { _ in true }.forEach { $0.resume(throwing: CancellationError()) }
    }
}

/// Every sound holds its own number, so a file, a window and a transcript can be traced back to it.
enum TranscribeSound {
    static let dictation = 99
    static func samples(_ number: Int, seconds: Double) -> [Float] {
        [Float](repeating: 0.1 + Float(number) * 0.004, count: Int((seconds * 16_000).rounded()))
    }
    static func number(_ samples: [Float]) -> Int { Int((((samples.first ?? 0) - 0.1) / 0.004).rounded()) }
    static func read(_ url: URL) throws -> (number: Int, seconds: Double) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1)!
        try file.read(into: buffer, frameCount: 1)
        return (number([buffer.floatChannelData![0][0]]), Double(file.length) / file.processingFormat.sampleRate)
    }
    static func marker(_ number: Int) -> String { "sound \(number) says" }
    static func number(in text: String) -> Int? { text.split(separator: " ").dropFirst().first.flatMap { Int($0) } }
    /// What refinement adds.
    static let polish = "."
    static func words(_ number: Int, from start: Double, to end: Double, whole: Bool) -> [TranscriptWord] {
        guard !whole else { return [TranscriptWord(start: start, end: end, text: "\(marker(number)) something worth keeping", timing: .segment)] }
        return stride(from: start, to: end, by: 1).map {
            TranscriptWord(start: $0, end: min(end, $0 + 1), text: " \(marker(number)) something")
        }
    }
}

/// Stands in for ScreenCaptureKit and writes through the production writer.
private final class TranscribeCapture: MeetingCapturing, @unchecked Sendable {
    let id: String
    private let lock = NSLock() // Confines everything below.
    private let writer: MeetingAudioWriter
    private let desk: TranscribeDesk
    private let slow: Bool
    private let onStatus: @Sendable (MeetingCaptureStatus) -> Void
    private let onFailure: @Sendable (String) -> Void
    private var failed = false
    /// What reached the disk.
    private(set) var seconds = 0.0

    init(directory: URL, microphone: Bool, disk: RecordingDisk, desk: TranscribeDesk, slow: Bool,
         onStatus: @escaping @Sendable (MeetingCaptureStatus) -> Void, onFailure: @escaping @Sendable (String) -> Void) throws {
        writer = try MeetingAudioWriter(directory: directory, microphone: microphone, appAudio: true, disk: disk)
        id = writer.id
        self.desk = desk; self.slow = slow; self.onStatus = onStatus; self.onFailure = onFailure
    }
    func start(applicationID: Int32?, microphoneID: String?, includeMicrophone: Bool, microphoneChannel: Int?) async throws {
        guard slow else { return }
        if try await desk.ask(.capture) != .works { throw MeetingError.noDisplay }
    }
    func stop(reason: String?) async throws -> MeetingDraft { try lock.withLock { try writer.finish(reason: reason) } }

    /// Whether the recording goes on.
    func hear(_ number: Int, seconds length: Double) -> Bool {
        lock.withLock {
            guard !failed else { return false }
            do {
                try writer.append(TranscribeSound.samples(number, seconds: length), track: .system, at: seconds)
                seconds += length
                onStatus(.init(duration: seconds, microphoneLevel: 0, systemLevel: 0.2, microphoneReceived: false, systemReceived: true))
            } catch {
                failed = true
                // The writer counts what it wrote before the disk said no.
                seconds = writer.duration
                onFailure(MeetingError.notProcessed(error))
            }
            return !failed
        }
    }
    func report() { onStatus(.init(duration: 0, microphoneLevel: 0, systemLevel: 0.2, microphoneReceived: false, systemReceived: true)) }
    func fail() { onFailure("Audio capture ended by the test.") }
}

private struct TranscribeSpeech: Transcriber {
    let id: String
    let desk: TranscribeDesk
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        let number = TranscribeSound.number(samples)
        // As `TranscriptionHTTP.upload` does. These settings use an online service (AD-423).
        let uploads = SpeechUploads.current, request = try uploads?.begin()
        defer { if let request { uploads?.ended(request) } }
        if number != TranscribeSound.dictation, desk.isOffline { throw URLError(.notConnectedToInternet) }
        if let request { uploads?.sent(request) }
        if number != TranscribeSound.dictation {
            desk.heard.withLock { $0[number, default: 0] += 1 }
            if desk.paid.withLock({ $0.contains(number) }) { desk.paidTwice.withLock { _ = $0.insert(number) } }
        }
        let answer = try await desk.ask(number == TranscribeSound.dictation ? .dictation : .text)
        switch answer {
        case .works, .nothing: break
        case .limited, .locked:
            if let request { uploads?.isFree(request) }
            uploads?.asksToWait(answer == .limited ? 90 : nil)
            throw answer.refusal!
        case .fails, .down:
            if number != TranscribeSound.dictation { desk.paid.withLock { _ = $0.insert(number) } }
            if let request, desk.hidesCharges.withLock({ $0 }) { uploads?.isFree(request) }
            throw answer.refusal ?? TranscribeRefusal()
        }
        return Transcript(text: answer == .nothing ? "" : TranscribeSound.marker(number) + " something worth keeping", engine: id, latencyMs: 1)
    }
}

/// Refines text-only transcripts. A dictation is answered at once: its refinement is not tested here.
private struct TranscribePolish: Refiner {
    let id = "transcribe-polish"
    let desk: TranscribeDesk
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        guard let number = TranscribeSound.number(in: request.transcript) else { throw TranscribeRefusal() }
        let answer: TranscribeStep.Answer = try await number == TranscribeSound.dictation ? .works : desk.ask(.refining)
        if answer != .works { desk.unpolished.withLock { _ = $0.insert(number) } }
        if answer == .fails { throw TranscribeRefusal() }
        return RefineResult(text: answer == .nothing ? "" : request.transcript + TranscribeSound.polish, engine: id, latencyMs: 1, promptVersion: "test")
    }
}

private struct TranscribeRefiner: Refiner {
    let id = "transcribe-sequence"
    let desk: TranscribeDesk
    let summary: String
    func refine(_ request: RefineRequest) async throws -> RefineResult {
        let answer = try await desk.ask(.summary)
        if answer == .fails { throw TranscribeRefusal() }
        return RefineResult(text: answer == .nothing ? "" : summary, engine: id, latencyMs: 1, promptVersion: "test")
    }
}

/// How many holds keep this Mac awake. Nothing here asks macOS.
@MainActor
final class AwakeCount {
    private(set) var holds = 0
    private(set) var started = 0
    func hold() -> @MainActor () -> Void {
        holds += 1; started += 1
        return { self.holds -= 1 }
    }
}

/// One launch of the app on one data folder, wired as `AppContainer` wires it. A crash copies
/// the folder as it is and opens the copy, so nothing of the old launch reaches the new one.
@MainActor
final class TranscribeLaunch {
    let directory: URL
    let desk = TranscribeDesk()
    let clock: TranscribeClock
    let settings: AppSettings
    let history: HistoryStore
    let pipeline: DictationPipeline
    let media: MediaJobRunner
    let queueRunner: MediaJobRunner
    let queue: TranscriptionQueue
    let meeting: MeetingController
    let workspace = NotificationCenter()
    let cleanup: DataCleanupCoordinator
    let awake = AwakeCount()
    /// The window's runner is only busy with a cleanup, which is no work in Transcribe.
    private(set) var clearsCopies = false
    private(set) var isSettling = false
    var told: [String] = []
    fileprivate var capture: TranscribeCapture?
    var capturesSlowly = false
    var summary = ""
    private let disk: Mutex<TranscribeStep.Disk>
    private final class Summary: Sendable { let text = Mutex("") }
    private let summaryText = Summary()

    init(directory: URL, settings: AppSettings, clock: TranscribeClock, held: Set<String>, listed: Set<String> = [],
         listsCopies: Bool = true, disk: TranscribeStep.Disk) throws {
        self.directory = directory; self.settings = settings; self.clock = clock
        let desk = desk, summaryText = summaryText
        desk.held.withLock { $0 = held }
        desk.listed.withLock { $0 = listed }
        desk.listsCopies.withLock { $0 = listsCopies }
        self.disk = Mutex(disk)
        cleanup = DataCleanupCoordinator(directory: directory)
        history = try HistoryStore(directory: directory)
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { TranscribeSpeech(id: $0.engineID, desk: desk) },
                                    refinerBuilder: { _ in TranscribePolish(desk: desk) })
        pipeline = DictationPipeline(settings: settings, dictionary: DictionaryStore(directory: directory),
            profiles: ProfileStore(directory: directory), history: history, factory: factory,
            recordingPreflight: { _, _, _, _, _ in throw CancellationError() }, requestMicrophoneAccess: { false })
        pipeline.mediaPreflight = { _, _, _ in }
        let removal: MediaJobRunner.RemoteCleanup = { document in
            if try await desk.ask(.removal) != .works { throw TranscribeRefusal() }
            if let file = document.remoteFileID { desk.held.withLock { _ = $0.remove(file) } }
        }
        let store = history
        func runner() -> MediaJobRunner {
            let runner = MediaJobRunner(history: store, directory: directory, factory: factory, credentialReader: { _ in nil },
                windowDecoder: { samples, offset, config in
                    let end = offset + Double(samples.count) / 16_000
                    return switch try await desk.ask(.decoding) {
                    case .works: MediaWindow(words: TranscribeSound.words(TranscribeSound.number(samples), from: offset, to: end, whole: config.kind != .whisperKit))
                    case .nothing: MediaWindow(gaps: [.init(start: offset, end: end)])
                    default: throw TranscribeRefusal()
                    }
                }, speakerDecoder: { _, duration in
                    switch try await desk.ask(.speakers) {
                    case .works: stride(from: 0, to: duration, by: 2).enumerated().map {
                        SpeakerInterval(start: $0.element, end: min(duration, $0.element + 2), speaker: String($0.offset % 2 + 1)) }
                    case .nothing: []
                    default: throw TranscribeRefusal()
                    }
                }, remoteCleanup: removal, refinerProvider: { _ in TranscribeRefiner(desk: desk, summary: summaryText.text.withLock { $0 }) },
                now: { clock.now })
            runner.handsOver = { copies in
                guard desk.listsCopies.withLock({ $0 }) else { return false }
                desk.listed.withLock { $0.formUnion(copies.filter { $0.kind == .sonioxFile }.map(\.id)) }
                return true
            }
            runner.cloudTranscriber = { url, document, checkpoint in
                var file = document.remoteFileID
                if desk.isOffline { throw URLError(.notConnectedToInternet) }
                if file == nil {
                    // Refused, or lost before all of it was sent: neither costs anything.
                    let answer = try await desk.ask(.upload)
                    if answer != .works { throw answer.refusal ?? TranscribeRefusal() }
                    let id = UUID().uuidString
                    desk.held.withLock { _ = $0.insert(id) }
                    file = id
                    do { try await checkpoint(id, nil) } catch {
                        // As `SonioxMediaTranscriber` does; `SonioxMediaTests` checks it.
                        desk.held.withLock { _ = $0.remove(id) }
                        throw error
                    }
                }
                let sound = try TranscribeSound.read(url)
                SpeechUploads.current?.order()
                var needsJob = document.remoteJobID == nil
                // As `SonioxMediaTranscriber` does with a job of an earlier try that ended without text;
                // `SonioxMediaTests` checks it.
                var mayReplace = !needsJob && (SpeechUploads.current?.mayOrderAgain != false || desk.alwaysOrdersAgain.withLock { $0 })
                while true {
                    if needsJob {
                        if desk.paid.withLock({ $0.contains(sound.number) }) { desk.paidTwice.withLock { _ = $0.insert(sound.number) } }
                        do { try await checkpoint(file, UUID().uuidString) } catch {
                            // The job was made, and nothing names it any more. One that a dictation or the person stopped may be made again.
                            if !Task.isCancelled { desk.paid.withLock { _ = $0.insert(sound.number) } }
                            throw error
                        }
                    }
                    let answer = try await desk.ask(.job)
                    if answer == .works { return TranscribeSound.words(sound.number, from: 0, to: sound.seconds, whole: false) }
                    if answer == .nothing, (try? await checkpoint(file, nil)) != nil, mayReplace {
                        needsJob = true; mayReplace = false
                        continue
                    }
                    desk.paid.withLock { _ = $0.insert(sound.number) }
                    if answer == .nothing { throw TranscriberError.jobFailed("Soniox", "") }
                    throw answer.refusal ?? TranscribeRefusal()
                }
            }
            return runner
        }
        media = runner(); queueRunner = runner()
        let pipeline = pipeline
        queue = TranscriptionQueue(history: history, directory: directory, runner: queueRunner,
            resolve: { try await pipeline.mediaRequest(for: $0) }, setup: { pipeline.mediaSetup(for: $0) },
            allowed: { pipeline.allowsQueuedMedia },
            awaitsAnswer: { !pipeline.isProcessingMedia && !pipeline.isMaintainingData },
            offline: { desk.offlineStates() }, now: { clock.date },
            sleep: { try await clock.sleep(Double($0.components.seconds) + Double($0.components.attoseconds) / 1e18) })
        meeting = MeetingController(directory: directory, history: history, workspace: workspace,
            canStart: { !pipeline.isBusy && !pipeline.isSavingHistory && !pipeline.isFinishingDelivery })
        meeting.readCallApps = { [] }
        meeting.onBusyChanged = { pipeline.isCapturingMeeting = $0 }
        media.onBusyChanged = { pipeline.isProcessingMedia = $0 }
        media.keepAwake = { [awake] in awake.hold() }
        queue.keepAwake = { [awake] in awake.hold() }
        meeting.onUnexpectedStop = { [weak self] in self?.told.append($0) }
        meeting.captureFactory = { [weak self] directory, microphone, onStatus, onFailure in
            guard let self else { throw CancellationError() }
            let capture = try TranscribeCapture(directory: directory, microphone: microphone, disk: recordingDisk(), desk: desk, slow: capturesSlowly,
                                                onStatus: onStatus, onFailure: onFailure)
            self.capture = capture
            return capture
        }
        let state: @Sendable () -> TranscribeStep.Disk = { [weak self] in self?.disk.withLock { $0 } ?? .fine }
        meeting.surroundings = .init(now: { clock.date }, sleep: { try await clock.sleep($0) }, freeSpace: { _ in Self.space(state()) },
            recover: { try MeetingAudioStore.recover($0, directory: $1, history: $2, interrupted: $3, disk: Self.recordingDisk(state)) })
        if cleanup.blocksWork { try? pipeline.beginDataMaintenance() } else {
            queue.start()
            isSettling = true
            Task {
                await media.settleFinished()
                queue.removeFinished()
                isSettling = false
            }
        }
    }

    func summarizes(_ text: String) { summaryText.text.withLock { $0 = text } }
    func setDisk(_ state: TranscribeStep.Disk) { disk.withLock { $0 = state } }
    private func recordingDisk() -> RecordingDisk { Self.recordingDisk { [weak self] in self?.disk.withLock { $0 } ?? .fine } }
    nonisolated private static func space(_ state: TranscribeStep.Disk) -> Int64 {
        switch state { case .fine: .max; case .low: RecordingDisk.reserve / 2; case .full: 0 }
    }
    nonisolated private static func recordingDisk(_ state: @escaping @Sendable () -> TranscribeStep.Disk) -> RecordingDisk {
        RecordingDisk(write: { if state() == .full { throw CocoaError(.fileWriteOutOfSpace) }; try $0.write(contentsOf: $1) },
                      synchronize: { _ in }, available: { _ in space(state()) })
    }

    /// Nothing this launch still does can matter: its folder is no longer used.
    func end() {
        desk.close(); clock.close()
        media.cancel(); queueRunner.cancel(); pipeline.cancel(); meeting.cancelStart()
    }

    /// `AppContainer.performCleanup` without the parts that touch the Mac itself.
    func performCleanup(_ scope: DataCleanupScope, stopsBefore: Int?, removing: @escaping @MainActor (String, Bool) -> Void) async {
        let directory = directory, history = history
        var steps: [DataCleanupCoordinator.Step] = [
            .init("pending", title: "pending") { try await self.pipeline.prepareDataRemoval(scope) },
            .init("history", title: "history") {
                try await Task.detached {
                    switch scope {
                    case .history: try history.deleteHistoryKeepingAudio()
                    case .audio: try history.deleteAllAudio()
                    case .historyAndAudio, .reset: try history.deleteAll()
                    }
                }.value
            },
            .init("transcriptionQueue", title: "transcriptionQueue") {
                try self.queue.removeContent(history: scope.removesHistory, audio: scope.removesAudio)
            }
        ]
        if scope != .history {
            steps.append(.init("meetingDrafts", title: "meetingDrafts") {
                try await Task.detached { try MeetingAudioStore.removeDrafts(in: directory) }.value
                self.meeting.refreshDrafts()
            })
        }
        steps = steps.enumerated().map { index, step in
            .init(step.id, title: step.title) {
                if index == stopsBefore { throw TranscribeRefusal() }
                removing(step.id, false)
                try await step.run()
                removing(step.id, true)
            }
        }
        await cleanup.execute(scope, prepare: {
            await self.pipeline.finishPendingDelivery()
            await self.queue.beginDataMaintenance()
            guard !self.pipeline.isBusy || self.pipeline.isMaintainingData, !self.pipeline.isSavingHistory,
                  !self.pipeline.isFinishingDelivery else { throw CleanupError.busy }
            guard !self.media.isBusy else { throw MediaError.busy }
            self.clearsCopies = true
            defer { self.clearsCopies = false }
            try await self.media.prepareCleanup(resuming: self.cleanup.pendingScope != nil)
            try self.pipeline.beginDataMaintenance()
        }, steps: steps, finish: { _ in
            if !self.cleanup.blocksWork {
                self.pipeline.endDataMaintenance()
                self.queue.endDataMaintenance()
            }
        })
    }
}

/// Runs steps against the app and checks after each one what must always hold.
@MainActor
final class TranscribeSequenceWorld {
    enum Situation: String, CaseIterable {
        case recording, recordingInterrupted = "recording interrupted", recordingLeft = "left while recording", recordingFailedToSave = "recording not saved", recovered
        case windowJob = "window job", queueJob = "queue job", queueYielded = "queue yielded", jobFailed = "job failed", jobPaused = "job paused"
        case lateDecoder = "late decoder", resumed, edited, summarized, deleted, held = "result held", cloud
        case cleanupCut = "cleanup cut short", quitWhileWorking = "quit while working", crashedWhileWorking = "crashed while working"
        case dayPassed = "day passed", audioMissing = "audio missing"
        case stoppedRefining = "stopped while refining", refinedLater = "refined after a stop"
        case answerAwaited = "answer awaited during a dictation"
        case copyListed = "copy left to the list", copyRemained = "finished, copy not deleted"
        case askedWhileAdding = "quit question while adding a file", askedWhileSummarizing = "quit question while summarizing"
        case filesHeld = "files held", filesWaitForPerson = "files wait for the person", filesWaitForNetwork = "files wait for the network"
        case triedAgain = "tried again by itself", heldAfterReopening = "files held after a restart", mayHaveCost = "failed file that may have cost"
        case jobCancelled = "job cancelled", jobResumed = "job resumed", jobRetried = "job retried", jobRemoved = "job removed"
    }

    private(set) var launch: TranscribeLaunch
    private(set) var reached: Set<Situation> = []
    /// How often each step had something to act on. The steps of `finish` do not count.
    private(set) var acted: [TranscribeStep.Kind: Int] = [:]
    private var didNothing = false
    private var isFinishing = false
    let root: URL
    private let suite = "transcribe-sequence-\(UUID().uuidString)"
    private let start = Date()
    private var ended: [TranscribeLaunch] = []
    private var launches = 0
    private var lastNumber = 0
    private var background: [Task<Void, Never>] = []
    private var running = 0
    private var disk = TranscribeStep.Disk.fine
    private var refusal = TranscribeStep.Refusal.nothing
    private var listWorks = true
    private var copiesWork = true
    private var isSlowToStop = false
    private var serviceRefuses = false
    private var networkWorks = true
    /// Whether files were held at the last check.
    private var hadHolds = false
    private static let models = [ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en"), ASRConfig(kind: .groq, language: "en")]
    /// Recordings whose file is out of reach, and those a queued file could not use meanwhile.
    private var hidden: [String: String] = [:]
    private var wasHidden: Set<String> = []
    /// Finished files whose job was not to keep everything.
    private var finished: [String: (name: String, number: Int, document: String?, keep: TranscriptionJobOptions.Keep)] = [:]
    /// Every transcript each queued recording had.
    private var tries: [String: Set<String>] = [:]

    /// The recording being made, or the last one, and what of it reached the disk.
    private var current: (id: String, number: Int)?
    /// The draft recovered last. The page then speaks about it, not about `current`.
    private var recovering: String?
    private var captured: [String: Double] = [:]
    private var numbers: [String: Int] = [:]
    private var soundLengths: [Int: Double] = [:]
    private var documentNumbers: [String: Int] = [:]
    private var lengths: [String: Double] = [:]
    private var edits: [String: (title: String, turn: Int?, text: String, speaker: String?, name: String)] = [:]
    private var summaries: [String: String] = [:]
    /// The recognized words of text-only transcripts, as first saved, by transcript and turn.
    private var firstWords: [String: [Int: String]] = [:]
    /// Transcripts that waited for refinement at the last check, with how often their sound had been sent.
    private var unrefined: [String: Int] = [:]
    private var stoppedRefining: Set<String> = []
    /// The last step began a dictation while a service had all of a queued section.
    private var awaitsAnswer = false
    private var unpolished: Set<Int> = []
    private var knownAssets: Set<String> = []
    private var knownDocuments: Set<String> = []
    private var discardable: Set<String> = []
    /// Recordings of the queue's that the person transcribed again: they stay after all.
    private var usedAgain: Set<String> = []
    /// Those with more than one use at the last check.
    private var shared: Set<String> = []
    /// Asked to go, so it may be missing; and gone, so it must be.
    private var mayBeMissing: Set<String> = []
    private var gone: Set<String> = []
    /// Work a crash, a quit or a refusing disk cut off without a chance to say so.
    private var cutOff: Set<String> = []
    private var expectsNotice: Int?
    private var checkedMessages = 0
    private var checkedIssue: String?
    private var deletionIssue: String?

    init() throws {
        root = TestScratch.directory.appendingPathComponent("glyvox-transcribe-sequence-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("launch-0", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = Self.models[0]
        settings.llm = LLMConfig(kind: .openAI, model: "fixture-model")
        launch = try TranscribeLaunch(directory: folder, settings: settings, clock: TranscribeClock(start: start, now: 0), held: [], disk: .fine)
    }

    func close() {
        background.forEach { $0.cancel() }
        launch.end()
        setListFlag(false)
        try? FileManager.default.removeItem(at: root)
        TestScratch.removeDefaults(suite)
    }

    private var history: HistoryStore { launch.history }
    private var queue: TranscriptionQueue { launch.queue }
    private var pipeline: DictationPipeline { launch.pipeline }
    var clock: TranscribeClock { launch.clock }

    // MARK: - Steps

    func run(_ step: TranscribeStep) async throws {
        setListFlag(!listWorks) // The file may have appeared only now.
        // Both the page and the command refuse a job until a cleanup is over.
        if !(step.changesJob && launch.cleanup.blocksWork) {
            didNothing = !acts(step)
            try await perform(step)
            if !didNothing, !isFinishing { acted[step.kind, default: 0] += 1 }
        }
        try await settle(after: step)
        noteSituations(after: step)
        do { try check() } catch is TranscribeViolation {
            // A slow Mac can still be handing over a result.
            try await Task.sleep(for: .milliseconds(80))
            try await settle(after: step)
            try check()
        }
    }

    /// Whether `step` finds what it is about. `perform` notes the steps that must look for it.
    private func acts(_ step: TranscribeStep) -> Bool {
        switch step {
        case .stopRecording, .interrupt, .sleeps, .switchesUser: launch.meeting.state == .recording
        case .cancelStart: launch.meeting.state == .starting
        case .cancelWork: launch.media.isBusy
        case .cancelDictation: pipeline.state.isBusy
        case .answer, .finishWork: !launch.desk.waiting.isEmpty
        case .answerLate: launch.desk.late > 0
        case .slowToStop(let slow): slow != isSlowToStop
        case .disk(let state): state != disk
        case .history(let refuses): refuses != refusal
        case .list(let works): works != listWorks
        case .copies(let works): works != copiesWork
        case .service(let refuses): refuses != serviceRefuses
        case .network(let works): works != networkWorks
        case .continueHeld: queue.jobs.contains { queue.hold(jobID: $0.id) != nil }
        case .deleteCopies: !launch.desk.listed.withLock(\.isEmpty)
        case .returnAudio: !hidden.isEmpty
        case .cleanUp(let scope, _): mayCleanUp(scope)
        case .cleanUpAgain: launch.cleanup.pendingScope.map(mayCleanUp) == true
        case .summarize: !pipeline.isBusy
        case .quit: !launch.cleanup.isRunning
        default: true
        }
    }
    private func skip() { didNothing = true }

    private func perform(_ step: TranscribeStep) async throws {
        awaitsAnswer = false
        switch step {
        // The person asks for it, whatever it costs.
        case .retryJob, .retryWithoutSpeakers, .resumeJob, .transcribe, .resume, .resumeWithoutSpeakers, .submitRecording: allowAgain()
        default: break
        }
        switch step {
        case .record, .recordSlowly:
            guard !pipeline.isBusy, !launch.meeting.isBusy else { return skip() }
            lastNumber += 1
            current = nil; recovering = nil
            launch.capturesSlowly = step == .recordSlowly
            launch.capture = nil
            launch.meeting.start(applicationID: nil, microphoneID: nil, microphone: false, title: lastNumber % 2 == 0 ? "Named \(lastNumber)" : "")
        case .sound(let seconds):
            guard launch.meeting.state == .recording, let capture = launch.capture else { return skip() }
            let told = launch.told.count
            if !capture.hear(numbers[capture.id] ?? lastNumber, seconds: seconds) { expectsNotice = told }
        case .stopRecording: background { await $0.meeting.stop() }
        case .cancelStart: if launch.meeting.state == .starting { launch.meeting.cancelStart() }
        case .interrupt:
            if launch.meeting.state == .recording { expectsNotice = launch.told.count; reached.insert(.recordingInterrupted) }
            launch.capture?.fail()
        case .sleeps, .switchesUser:
            let records = launch.meeting.state == .recording
            if records { expectsNotice = launch.told.count; reached.insert(.recordingLeft) }
            launch.workspace.post(name: step == .sleeps ? NSWorkspace.willSleepNotification : NSWorkspace.sessionDidResignActiveNotification, object: nil)
            let end = ContinuousClock.now + .seconds(20)
            while launch.meeting.state == .recording, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(5)) }
            if records, launch.meeting.state == .recording { throw fail(.workEnds, "Still recording after \(step)") }
        case .reachLimit:
            guard launch.meeting.state == .recording, let capture = launch.capture else { return skip() }
            expectsNotice = launch.told.count
            clock.move(to: clock.now + MediaConfiguration.maximumDuration)
            capture.report()
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(1)) }
            clock.wake()
        case .recover(let pick):
            guard !pipeline.isBusy, let draft = pick == .newest ? launch.meeting.drafts.last : launch.meeting.drafts.first else { return skip() }
            recover(draft)
        case .importFile(let mode):
            guard !pipeline.isBusy else { return skip() }
            let url = root.appendingPathComponent("original-\(lastNumber + 1).wav")
            try newSound().write(to: url)
            launch.media.importFile(url, configuration: configuration(mode), dictation: dictation(mode))
            try checkQuitQuestion()
        case .transcribe(let pick, let mode):
            guard !pipeline.isBusy, let asset = try choose(pick, from: recordings().filter { !isQueued($0) }) else { return skip() }
            launch.media.transcribeRecording(asset, configuration: configuration(mode), dictation: dictation(mode))
        case .resume(let pick), .resumeWithoutSpeakers(let pick):
            guard !pipeline.isBusy, let document = try choose(pick, from: resumable()) else { return skip() }
            reached.insert(.resumed)
            var without = false
            if case .resumeWithoutSpeakers = step { without = document.configuration.identifySpeakers && document.configuration.engine == .local }
            launch.media.resume(id: document.id, withoutSpeakers: without, dictation: dictation(for: document))
        case .keepAsIs(let pick):
            guard !pipeline.isBusy, let document = try choose(pick, from: resumable().filter { $0.transcriptionComplete && $0.remoteFileID == nil }) else { return skip() }
            try? launch.media.keepTranscript(id: document.id)
        case .cancelWork: launch.media.cancel()
        case .submit(let count, let mode, let keep):
            guard (try? queue.prepareInputsDirectory()) != nil else { return skip() }
            var inputs: [TranscriptionQueue.Input] = []
            for _ in 0..<count {
                let sound = newSound(), name = "file-\(lastNumber).wav"
                try sound.write(to: queue.inputsDirectory.appendingPathComponent(name))
                inputs.append(.staged(name, name: name))
            }
            _ = try? queue.submit(inputs, options: options(mode, keep: keep))
        case .submitRecording(let pick, let mode):
            guard let asset = try choose(pick, from: recordings().filter { !isQueued($0) }) else { return skip() }
            if (try? queue.submit([.recording(id: asset.id, name: "Recording")], options: options(mode, keep: .all))) != nil { usedAgain.insert(asset.id) }
        case .cancelJob(let pick): if let job = choose(pick, from: queue.jobs.filter { !$0.isFinished }) { try? queue.cancel(jobID: job.id); reached.insert(.jobCancelled) } else { skip() }
        case .resumeJob(let pick): if let job = choose(pick, from: queue.jobs.filter { $0.count(.cancelled) > 0 }) { _ = try? queue.resume(jobID: job.id); reached.insert(.jobResumed) } else { skip() }
        case .retryJob(let pick):
            if let job = choose(pick, from: queue.jobs.filter { $0.count(.failed) > 0 }) { _ = try? queue.retry(jobID: job.id); reached.insert(.jobRetried) } else { skip() }
        case .retryWithoutSpeakers(let pick):
            if let job = choose(pick, from: queue.jobs.filter { $0.count(.failed) > 0 }) { _ = try? queue.retry(jobID: job.id, withoutSpeakers: true) } else { skip() }
        case .removeJob(let pick):
            guard let job = choose(pick, from: queue.jobs.filter(\.isFinished)) else { return skip() }
            mayBeMissing.insert(job.id)
            if (try? queue.remove(jobID: job.id)) != nil { gone.insert(job.id); reached.insert(.jobRemoved) }
        case .collect(let pick):
            guard let job = choose(pick, from: queue.jobs.filter { $0.items.contains(where: \.holdsResult) }) else { return skip() }
            for item in job.items where item.holdsResult { try checkHeld(job, item) }
            try? queue.discardResults(jobID: job.id, itemIDs: job.items.map(\.id))
        case .edit(let pick):
            guard !pipeline.isBusy, var document = try choose(pick, from: editable()) else { return skip() }
            lastNumber += 1
            document.title = "Title \(lastNumber)"
            let turn = document.turns.first?.id
            if turn != nil { document.turns[0].editedText = "Edited \(lastNumber)" }
            let speaker = document.editableSpeakerIDs.first
            if let speaker { document.speakerNames[speaker] = "Name \(lastNumber)" }
            guard (try? history.updateDocument(document)) != nil else { return skip() }
            edits[document.id] = (document.title, turn, "Edited \(lastNumber)", speaker, "Name \(lastNumber)")
            reached.insert(.edited)
        case .summarize(let pick), .summarizeFirst(let pick):
            guard let document = try choose(pick, from: editable().filter { !$0.text.isEmpty }) else { return skip() }
            lastNumber += 1
            launch.summarizes("Summary \(lastNumber)")
            let configuration = LLMConfig(kind: .openAICompatible)
            if case .summarize = step {
                if !pipeline.isBusy { launch.media.summarize(id: document.id, configuration: configuration) }
            } else {
                background { launch in await launch.queue.runFirst { launch.media.summarize(id: document.id, configuration: configuration) } }
            }
        case .deleteTranscript(let pick):
            guard !pipeline.isBusy, let document = try choose(pick, from: documents().filter { !queue.owns(documentID: $0.id) }) else { return skip() }
            mayBeMissing.insert(document.id)
            shared = []
            deletionIssue = nil
            background { [weak self] launch in
                do {
                    try await launch.media.cleanRemote(documentID: document.id)
                    try launch.history.deleteDocument(id: document.id)
                    self?.gone.insert(document.id)
                    self?.reached.insert(.deleted)
                } catch { self?.deletionIssue = FailureText.reason(error) }
            }
        case .deleteRecording(let pick):
            guard !pipeline.isBusy, let asset = try choose(pick, from: recordings().filter { !isQueued($0) }) else { return skip() }
            mayBeMissing.insert(asset.id)
            if (try? history.deleteRecording(id: asset.id)) != nil { gone.insert(asset.id); reached.insert(.deleted) }
        case .dictate:
            guard !pipeline.isBusy else { return skip() }
            let samples = TranscribeSound.samples(TranscribeSound.dictation, seconds: 1)
            if queue.activity != nil {
                reached.insert(.queueYielded)
                awaitsAnswer = launch.desk.waiting.contains(.text)
                if awaitsAnswer { reached.insert(.answerAwaited) }
            }
            pipeline.retranscribe(loadSamples: { samples })
        case .cancelDictation: pipeline.cancel()
        case .changeSetup: launch.settings.asr.language = launch.settings.asr.language == "en" ? "ja" : "en"
        case .changeModel:
            let language = launch.settings.asr.language
            var next = Self.models.first { $0.kind != launch.settings.asr.kind }!
            next.language = language
            launch.settings.asr = next
        case .continueHeld:
            // The person asks for these files. One that failed is not among them.
            let files = queue.jobs.filter { queue.hold(jobID: $0.id) != nil }.flatMap(\.items).filter { !$0.state.isFinished }
            // When that cannot be saved, nothing was asked for.
            if (try? queue.continueHeld()) != nil {
                launch.desk.paid.withLock { $0.subtract(files.map { $0.recordingID.flatMap { numbers[$0] } ?? soundNumber($0) }) }
            }
        case .service(let refuses): serviceRefuses = refuses; launch.desk.refuses.withLock { $0 = refuses }
        case .network(let works): networkWorks = works; launch.desk.setOffline(!works)
        case .answer(let answer): launch.desk.answer(answer)
        case .finishWork:
            for _ in 0..<200 where !launch.desk.waiting.isEmpty {
                launch.desk.answer(.works)
                try await settle(after: step)
            }
        case .answerLate:
            if launch.desk.late > 0 { reached.insert(.lateDecoder) }
            launch.desk.answerLate()
        case .slowToStop(let slow): isSlowToStop = slow; launch.desk.ignoreCancellation(slow)
        case .disk(let state): disk = state; launch.setDisk(state)
        case .history(let refuses): refusal = refuses; try setRefusal(refuses)
        case .list(let works): listWorks = works; setListFlag(!works)
        case .copies(let works): copiesWork = works; launch.desk.listsCopies.withLock { $0 = works }
        case .deleteCopies:
            let listed = launch.desk.listed.withLock { let all = $0; $0 = []; return all }
            launch.desk.held.withLock { $0.subtract(listed) }
        case .hideAudio(let pick):
            guard let asset = try choose(pick, from: recordings()), let url = history.audioURL(for: asset) else { return skip() }
            try FileManager.default.moveItem(at: url, to: root.appendingPathComponent("hidden-" + asset.filename))
            hidden[asset.id] = asset.filename; wasHidden.insert(asset.id)
            reached.insert(.audioMissing)
        case .returnAudio:
            for (id, name) in hidden where try history.recording(id: id) != nil {
                try FileManager.default.moveItem(at: root.appendingPathComponent("hidden-" + name),
                                                 to: launch.directory.appendingPathComponent("Recordings/" + name))
            }
            hidden = [:]
        case .cleanUp(let scope, let cut): cleanUp(scope, stopsBefore: cut)
        case .cleanUpAgain: if let scope = launch.cleanup.pendingScope { cleanUp(scope, stopsBefore: nil) }
        case .wait(let seconds): try await wait(seconds, step)
        case .quit: try await quit()
        case .crash:
            if launch.media.isBusy || queue.activity != nil || launch.meeting.isBusy { reached.insert(.crashedWhileWorking) }
            try await reopen()
        }
    }

    private func allowAgain() { launch.desk.paid.withLock { $0 = [] } }

    private func background(_ work: @escaping @MainActor (TranscribeLaunch) async -> Void) {
        let launch = launch
        running += 1
        background.append(Task {
            await work(launch)
            if launch === self.launch { self.running -= 1 }
        })
    }

    private func wait(_ seconds: Double, _ step: TranscribeStep) async throws {
        let end = clock.now + seconds
        if seconds > 80_000 { reached.insert(.dayPassed) }
        while let next = clock.next, next <= end {
            if launch.meeting.state == .recording { expectsNotice = expectsNotice ?? (next + 1 >= end ? nil : launch.told.count) }
            clock.move(to: next); clock.wake()
            try await settle(after: step)
        }
        if launch.meeting.state == .recording { expectsNotice = nil }
        clock.move(to: end)
    }

    private func mayCleanUp(_ scope: DataCleanupScope) -> Bool {
        !launch.cleanup.isRunning && (launch.cleanup.pendingScope == nil || launch.cleanup.pendingScope == scope)
    }

    private func cleanUp(_ scope: DataCleanupScope, stopsBefore: Int?) {
        guard mayCleanUp(scope) else { return }
        background { [weak self] launch in
            let jobs = Set(launch.queue.jobs.map(\.id))
            await launch.performCleanup(scope, stopsBefore: stopsBefore) { step, isOver in
                if let self, launch === self.launch { self.noteRemoval(step, scope, jobs: jobs, isOver: isOver) }
            }
            if launch.cleanup.pendingScope != nil { self?.reached.insert(.cleanupCut) }
        }
    }

    private func noteRemoval(_ step: String, _ scope: DataCleanupScope, jobs: Set<String>, isOver: Bool) {
        var removed: Set<String> = []
        switch step {
        case "history": removed = (scope.removesHistory ? knownDocuments : []).union(scope.removesAudio ? knownAssets : [])
        case "meetingDrafts": removed = Set(captured.keys)
        case "transcriptionQueue": mayBeMissing.formUnion(jobs)
        default: break
        }
        mayBeMissing.formUnion(removed)
        if isOver { gone.formUnion(removed) }
    }

    /// The app delegate's order, and then the process is gone.
    private func quit() async throws {
        let launch = launch
        if launch.media.isBusy || queue.activity != nil || launch.meeting.isBusy { reached.insert(.quitWhileWorking) }
        guard !launch.cleanup.isRunning else { return }
        launch.media.cancel(); pipeline.beginQuitting()
        let quitting = Task { @MainActor in
            await launch.pipeline.finishDeliveryForQuit()
            await launch.queue.suspendWork()
            await launch.meeting.prepareForQuit()
        }
        let watchdog = Task { @MainActor in
            // Quitting never waits for a provider.
            try await Task.sleep(for: .seconds(20))
            launch.desk.close()
        }
        await quitting.value
        watchdog.cancel()
        observeCapture()
        try await reopen()
    }

    private func reopen() async throws {
        observeCapture()
        // What was still at work had no chance to say how it ended.
        cutOff.formUnion(try documents().map(\.id))
        // Nor does a list that could not be saved name what its files have made; the queue said so.
        if queue.issue != nil { wasHidden.formUnion(knownAssets) }
        setListFlag(false)
        launches += 1
        let folder = root.appendingPathComponent("launch-\(launches)", isDirectory: true)
        try await copy(launch.directory, to: folder)
        let held = launch.desk.held.withLock { $0 }, listed = launch.desk.listed.withLock { $0 }
        let now = clock.now
        // A list that could not be saved names neither what failed nor why files wait.
        let isSaved = queue.issue == nil && listWorks && !launch.cleanup.blocksWork
        let paid = isSaved ? launch.desk.paid.withLock { $0 } : [], holds = queue.holds
        launch.end(); ended.append(launch)
        running = 0; background = []
        expectsNotice = nil; checkedMessages = 0; checkedIssue = nil; deletionIssue = nil
        let settings = AppSettings(defaults: TestScratch.defaults(suite))
        launch = try TranscribeLaunch(directory: folder, settings: settings, clock: TranscribeClock(start: start, now: now), held: held,
                                      listed: listed, listsCopies: copiesWork, disk: disk)
        launch.desk.paid.withLock { $0 = paid }
        launch.desk.refuses.withLock { $0 = serviceRefuses }
        launch.desk.setOffline(!networkWorks)
        setListFlag(!listWorks)
        if isSaved, !launch.cleanup.blocksWork {
            let (now, before) = (queue.holds, holds)
            guard now.map(\.reason) == before.map(\.reason), now.map(\.failures) == before.map(\.failures), now.map(\.charged) == before.map(\.charged) else { throw fail(.holdsSurvive, "\(holds.map(\.reason)) became \(queue.holds.map(\.reason))") }
            if !holds.isEmpty { reached.insert(.heldAfterReopening) }
        }
    }

    /// A folder as a crash leaves it: nothing is written to the database while it is copied.
    private func copy(_ source: URL, to target: URL) async throws {
        let database = try Database(url: source.appendingPathComponent("history.sqlite"))
        try database.run("BEGIN IMMEDIATE")
        defer { try? database.run("ROLLBACK") }
        for attempt in 1... {
            do { return try FileManager.default.copyItem(at: source, to: target) } catch {
                // A working copy went away meanwhile.
                guard attempt < 20 else { throw error }
                try? FileManager.default.removeItem(at: target)
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    // MARK: - What the person can choose

    private func newSound() -> Data {
        lastNumber += 1
        let seconds = lastNumber % 2 == 0 ? 3.0 : 6
        soundLengths[lastNumber] = seconds
        return WAVEncoder.encode(samples: TranscribeSound.samples(lastNumber, seconds: seconds))
    }
    private func choose<T>(_ pick: TranscribeStep.Pick, from list: [T]) -> T? { pick == .newest ? list.last : list.first }
    private func entries() throws -> [MeetingLibraryEntry] { try history.meetings(limit: 500).reversed() }
    private func documents() throws -> [TranscriptDocument] { try entries().flatMap(\.documents).sorted { $0.createdAt < $1.createdAt } }
    private func recordings() throws -> [RecordingAsset] { try entries().filter(\.audioAvailable).compactMap(\.asset) }
    private func isQueued(_ asset: RecordingAsset) -> Bool {
        queue.jobs.contains { $0.items.contains { $0.recordingID == asset.id && !$0.state.isFinished } }
            || ((try? documents().contains { $0.recordingID == asset.id && queue.owns(documentID: $0.id) }) ?? false)
    }
    private func resumable() throws -> [TranscriptDocument] {
        let available = Set(try recordings().map(\.id))
        return try documents().filter { $0.stage != .completed && !queue.owns(documentID: $0.id) && $0.recordingID.map(available.contains) == true }
    }
    private func editable() throws -> [TranscriptDocument] {
        try documents().filter { $0.stage == .completed && !queue.owns(documentID: $0.id) }
    }
    private func speech(_ mode: TranscribeStep.Mode) -> ASRConfig {
        switch mode {
        case .text, .refined: launch.settings.asr
        case .words, .wordsAndSpeakers: ASRConfig(kind: .whisperKit)
        case .segments, .speakers: ASRConfig(kind: .senseVoiceMultilingual)
        case .cloud: ASRConfig(kind: .soniox, model: "stt-async-v6")
        }
    }
    private func configuration(_ mode: TranscribeStep.Mode) -> MediaConfiguration {
        mode.isTextOnly ? MediaConfiguration(identifySpeakers: false)
            : try! MediaConfiguration(timing: speech(mode), identifySpeakers: mode.identifiesSpeakers)
    }
    private func dictation(_ mode: TranscribeStep.Mode) -> MediaDictationRequest? { mode.isTextOnly ? pipeline.mediaDictation(refine: mode == .refined) : nil }
    /// As the page asks for it when a transcript goes on.
    private func dictation(for document: TranscriptDocument) -> MediaDictationRequest? {
        document.configuration.dictation.map { pipeline.mediaDictation(refine: $0.refinement != nil) }
    }
    private func options(_ mode: TranscribeStep.Mode, keep: TranscriptionJobOptions.Keep) -> TranscriptionJobOptions {
        TranscriptionJobOptions(profileID: RefinementProfile.cleanID, speechModel: mode.isTextOnly ? nil : ProfileSpeechModel(config: speech(mode)),
                                refine: mode == .refined, timestamps: !mode.isTextOnly, identifySpeakers: mode.identifiesSpeakers, keep: keep)
    }

    // MARK: - Trouble

    private func setRefusal(_ refusal: TranscribeStep.Refusal) throws {
        let database = try Database(url: launch.directory.appendingPathComponent("history.sqlite"))
        let events = ["INSERT ON recordingAsset", "INSERT ON mediaDocument", "UPDATE ON recordingAsset", "UPDATE ON mediaDocument", "UPDATE OF title ON recordingAsset"]
        let refused: Set<Int> = switch refusal {
        case .nothing: []
        case .everything: [0, 1, 2, 3]
        case .newTranscripts: [1]
        case .changes: [2, 3]
        case .names: [4]
        }
        for (index, event) in events.enumerated() {
            try database.run("DROP TRIGGER IF EXISTS refuses\(index)")
            if refused.contains(index) { try database.run("CREATE TRIGGER refuses\(index) BEFORE \(event) BEGIN SELECT RAISE(ABORT, 'refused by the test'); END") }
        }
    }
    /// A file that cannot be replaced, as on a disk with errors.
    private func setListFlag(_ locked: Bool) {
        _ = chflags(launch.directory.appendingPathComponent("transcription-queue.json").path, locked ? UInt32(UF_IMMUTABLE) : 0)
    }

    private final class Database {
        private var handle: OpaquePointer?
        init(url: URL) throws {
            guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
            sqlite3_busy_timeout(handle, 5_000)
        }
        deinit { sqlite3_close(handle) }
        func run(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "TranscribeSequence", code: 1, userInfo: [NSLocalizedDescriptionKey: sql + ": " + String(cString: sqlite3_errmsg(handle))])
            }
        }
    }

    // MARK: - Settling

    private var busyParts: [String] {
        var parts: [String] = []
        if launch.media.isBusy { parts.append("window job") }
        if queue.activity != nil { parts.append("queue") }
        if pipeline.state.isBusy { parts.append("dictation") }
        if launch.meeting.state == .starting || launch.meeting.state == .finishing { parts.append("recording") }
        if launch.isSettling { parts.append("launch") }
        if running > 0 { parts.append("background work") }
        return parts
    }
    /// The queue may run, has something to run, and does not.
    private var queueStandsStill: Bool {
        queue.activity == nil && queue.jobs.contains { !$0.isFinished && queue.hold(jobID: $0.id) == nil } && pipeline.allowsQueuedMedia && !launch.cleanup.blocksWork && running == 0
            && !(clock.next.map { $0 <= clock.now + 3 } ?? false)
    }

    private func settle(after step: TranscribeStep) async throws {
        var quiet = 0
        let began = ContinuousClock.now
        while true {
            if let id = launch.media.document?.id, launch.media.isBusy, launch.queueRunner.isBusy, launch.queueRunner.document?.id == id {
                throw TranscribeViolation(rule: .oneRunner, detail: "\(id) runs in the window and in the queue")
            }
            observeCapture()
            let busy = busyParts, waiting = launch.desk.waiting
            let isStuck = queueStandsStill
            let isQuiet = !isStuck && (busy.isEmpty || !waiting.isEmpty) && launch.meeting.state != .finishing
            quiet = isQuiet ? quiet + 1 : 0
            // Several parts behind one waiting call may still be on their way.
            if quiet >= (busy.count > waiting.count ? 25 : 4) { break }
            let elapsed = began.duration(to: .now)
            if isStuck, elapsed > .seconds(5) {
                throw TranscribeViolation(rule: .queueMoves, detail: "\(queue.remainingCount) files wait although the queue may run. \(state)")
            }
            if elapsed > .seconds(20) { throw TranscribeViolation(rule: .workEnds, detail: "Still busy after \(step): \(busy), asked \(waiting). \(state)") }
            try await Task.sleep(for: .milliseconds(1))
        }
        if !pipeline.isBusy, pipeline.reviewOutcome != nil || pipeline.recoveries.contains(where: { $0.info.isReview }) { pipeline.dismissReview() }
    }

    private func recover(_ draft: MeetingDraft) {
        recovering = draft.id
        launch.meeting.recover(draft)
    }

    private func observeCapture() {
        guard let capture = launch.capture else { return }
        if numbers[capture.id] == nil { numbers[capture.id] = lastNumber }
        current = (capture.id, numbers[capture.id]!)
        captured[capture.id] = capture.seconds
    }

    private func noteSituations(after step: TranscribeStep) {
        let media = launch.media
        if launch.meeting.state == .recording { reached.insert(.recording) }
        if media.isBusy { reached.insert(media.isSummarizing ? .summarized : .windowJob) }
        if queue.activity != nil { reached.insert(.queueJob) }
        let states = queue.jobs.flatMap(\.items).map(\.state)
        if states.contains(.failed) { reached.insert(.jobFailed) }
        if states.contains(.paused) { reached.insert(.jobPaused) }
        let holds = queue.jobs.compactMap { queue.hold(jobID: $0.id) }
        if !holds.isEmpty { reached.insert(.filesHeld) }
        if holds.contains(where: \.needsPerson) { reached.insert(.filesWaitForPerson) }
        if holds.contains(where: { $0.reason == .offline }) { reached.insert(.filesWaitForNetwork) }
        if hadHolds, queue.activity != nil, case .wait = step { reached.insert(.triedAgain) }
        if queue.holds.contains(where: { $0.charged > 0 }), states.contains(.failed) { reached.insert(.mayHaveCost) }
        hadHolds = !holds.isEmpty
        if queue.jobs.contains(where: { $0.items.contains(where: \.holdsResult) }) { reached.insert(.held) }
        if !launch.desk.held.withLock(\.isEmpty) { reached.insert(.cloud) }
        if !launch.desk.listed.withLock(\.isEmpty) { reached.insert(.copyListed) }
        if !launch.meeting.drafts.isEmpty, !launch.meeting.isBusy { reached.insert(.recordingFailedToSave) }
    }

    var state: String {
        let jobs = queue.jobs.map { job in "\(job.options.keep)" + job.items.map { "[\($0.name) \($0.state) \($0.error?.message ?? "")]" }.joined() }
        let stages = ((try? documents()) ?? []).map { "\(documentNumbers[$0.id] ?? 0) \($0.stage) \($0.issue ?? "")" }
        let holds = queue.holds.map { hold in
            let next = hold.nextTry.map { String($0.timeIntervalSince(clock.date)) } ?? "-"
            return "\(hold.reason) \(hold.failures)/\(hold.charged) until \(next)"
        }
        return "jobs \(jobs), holds \(holds), transcripts \(stages), window \(launch.media.issue ?? "-"), queue \(queue.issue ?? "-"), recording \(launch.meeting.issue ?? "-"), told \(launch.told)"
    }

    // MARK: - Rules

    private func fail(_ rule: TranscribeViolation.Rule, _ detail: String) -> TranscribeViolation { .init(rule: rule, detail: detail + "\n  " + state) }

    /// What quitting would say now: only audio that Glyvox holds can be kept (AD-358). A cleanup
    /// also keeps this runner busy, from its preparation on, and the app does not quit during one.
    private func checkQuitQuestion() throws {
        guard launch.media.isBusy, !launch.cleanup.isRunning else { return }
        let work = QuitReview.work(of: launch.media)
        if launch.media.isImporting != (work == .importing) || launch.media.isSummarizing != (work == .summary) {
            throw fail(.messagesAreTrue, "Quitting speaks of \(work)")
        }
        switch work {
        case .importing:
            if launch.media.document != nil { throw fail(.messagesAreTrue, "The file is in Glyvox already") }
            reached.insert(.askedWhileAdding)
        case .summary: reached.insert(.askedWhileSummarizing)
        default:
            // A recording is there before its transcript.
            if launch.media.document == nil, try recordings().isEmpty { throw fail(.messagesAreTrue, "Quitting promises to keep audio that is not there") }
        }
    }

    /// One hold for the window's job and one for the queue, whatever ended the work before (AD-410).
    private func checkAwake() throws {
        let window = launch.media.isBusy && !launch.clearsCopies, queued = queue.activity != nil
        let expected = (window ? 1 : 0) + (queued ? 1 : 0)
        guard launch.awake.holds == expected else {
            throw fail(.staysAwake, "\(launch.awake.holds) holds, window job \(window), queue \(queued)")
        }
    }

    private func check() throws {
        try checkQuitQuestion()
        try checkAwake()
        if awaitsAnswer, !launch.desk.waiting.contains(.text) { throw fail(.answerAwaited, "The section was given up") }
        let entries = try entries()
        let documents = entries.flatMap(\.documents)
        let assets = Dictionary(uniqueKeysWithValues: entries.compactMap(\.asset).map { ($0.id, $0) })
        let working = Set([launch.media.isBusy ? launch.media.document?.id : nil, queue.activity?.documentID].compactMap { $0 })
        try learn(entries)

        // Deleted.
        for id in gone where assets[id] != nil || documents.contains(where: { $0.id == id }) || queue.job(id) != nil {
            throw fail(.deletedStaysDeleted, "\(id) is back")
        }

        // Audio.
        let onDisk = try MeetingAudioStore.scanDrafts(in: launch.directory).drafts.map(\.id)
        let kept = Set(onDisk.filter { (try? MeetingAudioStore.isEmpty(id: $0, directory: launch.directory)) == false })
        for (id, seconds) in captured where seconds > 0 && !mayBeMissing.contains(id) {
            if let asset = assets[id] {
                guard asset.duration >= seconds - 0.01 else { throw fail(.audioSurvives, "Recording \(numbers[id] ?? 0) holds \(asset.duration) of \(seconds) seconds") }
            } else if !kept.contains(id) { throw fail(.audioSurvives, "Recording \(numbers[id] ?? 0) of \(seconds) seconds is gone") }
        }
        if !launch.meeting.isBusy, Set(launch.meeting.drafts.map(\.id)) != Set(onDisk) {
            throw fail(.audioSurvives, "Transcribe lists \(launch.meeting.drafts.count) unfinished recordings, the disk holds \(onDisk.count)")
        }
        for id in knownAssets.subtracting(mayBeMissing).subtracting(discardable).subtracting(hidden.keys) {
            guard let asset = assets[id], let url = history.audioURL(for: asset), FileManager.default.isReadableFile(atPath: url.path) else {
                throw fail(.audioSurvives, "The recording of sound \(numbers[id] ?? 0) is gone")
            }
        }
        for id in shared.subtracting(mayBeMissing).subtracting(hidden.keys) where assets[id] == nil {
            throw fail(.audioSurvives, "The recording of sound \(numbers[id] ?? 0) went while something else used it")
        }
        for id in knownDocuments.subtracting(mayBeMissing).subtracting(discardable) where !documents.contains(where: { $0.id == id }) {
            throw fail(.audioSurvives, "The transcript of sound \(documentNumbers[id] ?? 0) is gone")
        }

        try check(documents, working: working)
        try checkHeardOnce(documents, working: working)
        try checkQueue(assets: assets, documents: documents)
        try checkHolds()
        try checkMessages(kept: kept, assets: assets)

        let named = Set(documents.compactMap(\.remoteFileID))
        let orphans = launch.desk.held.withLock { $0 }.subtracting(named).subtracting(launch.desk.listed.withLock { $0 })
        if !orphans.isEmpty, refusal == .nothing { throw fail(.providerCopies, "\(orphans.count) uploaded files are named by no transcript and no list") }
        shared = usedTwice(entries)
    }

    private func usedTwice(_ entries: [MeetingLibraryEntry]) -> Set<String> {
        let uses = entries.flatMap(\.documents).compactMap(\.recordingID)
            + queue.jobs.flatMap(\.items).filter { $0.state != .done && $0.documentID == nil }.compactMap(\.recordingID)
        return Set(Dictionary(grouping: uses) { $0 }.filter { $1.count > 1 }.keys)
    }

    /// Notes what exists now, so that it can be missed later.
    private func learn(_ entries: [MeetingLibraryEntry]) throws {
        for entry in entries {
            if let asset = entry.asset, let url = history.audioURL(for: asset), !knownAssets.contains(asset.id) {
                let sound = try TranscribeSound.read(url)
                if let expected = numbers[asset.id], expected != sound.number, captured[asset.id] != nil {
                    throw fail(.rightWords, "Recording \(expected) holds sound \(sound.number)")
                }
                numbers[asset.id] = sound.number
                lengths[asset.id] = sound.seconds
                knownAssets.insert(asset.id)
                if captured[asset.id] != nil { reached.insert(.recovered) }
            }
            for document in entry.documents where !knownDocuments.contains(document.id) {
                let item = queue.jobs.flatMap(\.items).first { $0.documentID == document.id }
                guard let number = document.recordingID.flatMap({ numbers[$0] }) ?? item.map(soundNumber) else { continue }
                knownDocuments.insert(document.id)
                documentNumbers[document.id] = number
                lengths[document.id] = document.recordingID.flatMap { lengths[$0] } ?? soundLengths[number]
            }
        }
        for item in queue.jobs.flatMap(\.items) where item.recordingID != nil { if let id = item.documentID { tries[item.id, default: []].insert(id) } }
        // A job that does not keep everything removes its own copies.
        for job in queue.jobs where job.options.keep != .all {
            for item in job.items {
                guard let id = item.documentID else { continue }
                if job.options.keep == .none { discardable.insert(id) }
                let number = documentNumbers[id]
                discardable.formUnion(knownAssets.filter { numbers[$0] == number })
            }
        }
        usedAgain.formUnion(usedTwice(entries))
        // The profile changed: a file of the queue starts over.
        for job in queue.jobs { for item in job.items where !item.state.isFinished { if let id = item.documentID { discardable.insert(id) } } }
    }

    private func check(_ documents: [TranscriptDocument], working: Set<String>) throws {
        for document in documents {
            let number = documentNumbers[document.id] ?? 0
            if let edit = edits[document.id] {
                let turn = document.turns.first { $0.id == edit.turn }
                guard document.title == edit.title, edit.turn == nil || turn?.text == edit.text,
                      edit.speaker.map({ document.speakerNames[$0] == edit.name }) ?? true else {
                    throw fail(.editsSurvive, "“\(edit.title)” reads “\(document.title)”, “\(turn?.text ?? "nothing")”")
                }
            }
            if let summary = document.summary { summaries[document.id] = summary } else if summaries[document.id] != nil {
                throw fail(.editsSurvive, "The summary of sound \(number) is gone")
            }
            if document.hasWholeProviderText, !working.contains(document.id) {
                if document.stage == .completed { if document.remoteFileID != nil { reached.insert(.copyRemained) } } else if refusal == .nothing, !cutOff.contains(document.id) {
                    throw fail(.staysFinished, "The transcript of sound \(number) is \(document.stage)")
                }
            }
            switch document.stage {
            case .transcribing, .identifyingSpeakers:
                if working.contains(document.id) { cutOff.remove(document.id) } else if refusal != .nothing { cutOff.insert(document.id) }
                guard working.contains(document.id) || cutOff.contains(document.id) else {
                    throw fail(.nothingLeftRunning, "The transcript of sound \(number) still says \(document.stage)")
                }
            case .paused, .failed:
                guard document.issue?.isEmpty == false else { throw fail(.failuresExplained, "The transcript of sound \(number) is \(document.stage) without a reason") }
            case .completed: try checkWords(document, number: number)
            case .ready: break
            }
        }
        if !launch.media.isBusy {
            if case .failed = launch.media.outcome, launch.media.issue == nil { throw fail(.failuresExplained, "A window job failed without a reason") }
            guard !pipeline.isProcessingMedia else { throw fail(.nothingLeftRunning, "The pipeline still waits for media") }
        }
        if launch.meeting.state == .idle, pipeline.isCapturingMeeting { throw fail(.nothingLeftRunning, "The pipeline still waits for a recording") }
        if launch.cleanup.pendingScope != nil, !launch.cleanup.isRunning, launch.cleanup.error == nil, ended.isEmpty {
            throw fail(.failuresExplained, "A cleanup stopped without a reason")
        }
    }

    /// AD-413: the words are saved before they are refined. Whatever stops that, the same transcript
    /// never sends its speech again, and its words stay as they were recognized.
    private func checkHeardOnce(_ documents: [TranscriptDocument], working: Set<String>) throws {
        unpolished.formUnion(launch.desk.unpolished.withLock { $0 })
        var waiting: [String: Int] = [:]
        for document in documents where document.configuration.dictation != nil {
            let number = documentNumbers[document.id] ?? 0
            for turn in document.turns {
                let first = firstWords[document.id]?[turn.id] ?? turn.originalText
                guard first == turn.originalText else { throw fail(.heardOnce, "“\(first)” became “\(turn.originalText)”") }
                firstWords[document.id, default: [:]][turn.id] = first
            }
            if let missing = firstWords[document.id]?.keys.first(where: { id in !document.turns.contains { $0.id == id } }) {
                throw fail(.heardOnce, "Passage \(missing) of sound \(number) is gone")
            }
            // Another transcript of the same sound may send it.
            let isOnly = documentNumbers.values.count(where: { $0 == number }) == 1
            let sent = (ended + [launch]).reduce(0) { $0 + $1.desk.heard.withLock { $0[number] ?? 0 } }
            if isOnly, let before = unrefined[document.id], sent > before {
                throw fail(.heardOnce, "Sound \(number) was sent \(sent) times, \(sent - before) of them after its words were saved")
            }
            if let turn = document.unrefinedTurn {
                guard document.turns.contains(where: { $0.id == turn }) else { throw fail(.heardOnce, "Nothing is there to refine for sound \(number)") }
                guard document.stage != .completed else { throw fail(.heardOnce, "Sound \(number) is finished and still waits for refinement") }
                waiting[document.id] = sent
                if !working.contains(document.id) { stoppedRefining.insert(document.id); reached.insert(.stoppedRefining) }
            }
            guard document.stage == .completed, document.configuration.dictation?.refinement != nil,
                  edits[document.id] == nil, !unpolished.contains(number) else { continue }
            guard document.turns.allSatisfy({ $0.text == $0.originalText + TranscribeSound.polish }) else {
                throw fail(.heardOnce, "Sound \(number) was not refined: “\(document.text)”")
            }
            if stoppedRefining.contains(document.id), !document.turns.isEmpty { reached.insert(.refinedLater) }
        }
        unrefined = waiting
    }

    private func checkWords(_ document: TranscriptDocument, number: Int) throws {
        let length = lengths[document.id] ?? soundLengths[number] ?? 0
        let spans: [(Double, Double)]
        if document.configuration.dictation != nil {
            guard document.turns.allSatisfy({ $0.originalText.contains(TranscribeSound.marker(number) + " ") }) else {
                throw fail(.rightWords, "The transcript of sound \(number) reads “\(document.originalText)”")
            }
            spans = document.turns.map { ($0.start, $0.end) }
            // A file without words is a finished transcript without text.
            if spans.isEmpty { return }
        } else {
            guard document.words.allSatisfy({ $0.text.contains(TranscribeSound.marker(number) + " ") }) else {
                throw fail(.rightWords, "The transcript of sound \(number) reads “\(document.originalText)”")
            }
            spans = document.words.map { ($0.start, $0.end) } + (document.gaps ?? []).map { ($0.start, $0.end) }
        }
        var end = 0.0
        for span in spans.sorted(by: { $0.0 < $1.0 }) {
            guard abs(span.0 - end) < 0.02 else { throw fail(.rightWords, "The transcript of sound \(number) goes from \(end) to \(span.0)") }
            end = span.1
        }
        guard abs(end - length) < 0.02 else { throw fail(.rightWords, "The transcript of sound \(number) ends at \(end) of \(length)") }
    }

    private func checkHeld(_ job: TranscriptionJob, _ item: TranscriptionItem) throws {
        guard let document = try? queue.document(jobID: job.id, itemID: item.id) else { throw fail(.audioSurvives, "The held result of \(item.name) is gone") }
        try checkWords(document, number: documentNumbers[document.id] ?? soundNumber(item))
    }
    private func soundNumber(_ item: TranscriptionItem) -> Int { Int(item.name.filter(\.isNumber)) ?? 0 }

    private func checkQueue(assets: [String: RecordingAsset], documents: [TranscriptDocument]) throws {
        for made in tries.values where documents.count(where: { made.contains($0.id) }) > 1 {
            throw fail(.oneTranscript, "\(made.count) transcripts of sound \(made.compactMap { documentNumbers[$0] }.first ?? 0)")
        }
        for job in queue.jobs {
            for item in job.items {
                if item.state == .failed, item.error?.message.isEmpty != false { throw fail(.failuresExplained, "\(item.name) failed without a reason") }
                if item.state == .done, item.holdsResult { try checkHeld(job, item) }
                // Someone who deleted the audio or transcript of a cancelled file is told so when it runs.
                if !item.state.isFinished, !audioWasDeleted(item) {
                    let input = item.input.map { FileManager.default.fileExists(atPath: queue.inputsDirectory.appendingPathComponent($0).path) } ?? false
                    let recording = item.recordingID ?? documents.first { $0.id == item.documentID }?.recordingID
                    guard input || recording.map({ assets[$0] != nil }) == true else { throw fail(.audioSurvives, "\(item.name) waits for audio that is gone") }
                }
                if item.state == .running, queue.activity?.itemID != item.id { throw fail(.nothingLeftRunning, "\(item.name) says it is running") }
                // A crash can take back that a file was finished.
                let isDone = item.state == .done && item.recordingID == nil && job.options.keep != .all
                finished[item.id] = isDone ? (item.name, soundNumber(item), item.documentID ?? finished[item.id]?.document, job.options.keep) : nil
            }
        }
        // Also when the job left the list meanwhile.
        guard queue.issue == nil, !launch.cleanup.blocksWork else { return }
        for file in finished.values {
            if assets.keys.contains(where: { numbers[$0] == file.number && !wasHidden.contains($0) && !mayBeMissing.contains($0) && !usedAgain.contains($0) }) {
                throw fail(.keepsWhatWasAsked, "\(file.name) left its recording and nothing says so")
            }
            if file.keep == .none, documents.contains(where: { $0.id == file.document }) {
                throw fail(.keepsWhatWasAsked, "\(file.name) left its transcript and nothing says so")
            }
        }
    }

    /// AD-431: files wait only for something that ends, or that the person has to deal with.
    private func checkHolds() throws {
        if let number = launch.desk.paidTwice.withLock({ $0.min() }) { throw fail(.paidOnce, "Sound \(number) was sent again") }
        guard !launch.cleanup.blocksWork, running == 0 else { return }
        for job in queue.jobs {
            guard let hold = queue.hold(jobID: job.id) else { continue }
            guard !hold.error.message.isEmpty else { throw fail(.failuresExplained, "Files wait without a reason") }
            if let seconds = hold.remaining(at: clock.date) {
                guard let next = clock.next, next <= clock.now + seconds + 0.01 else { throw fail(.holdsEnd, "Nothing tries again in \(seconds) seconds") }
                guard seconds <= TranscriptionHold.longestWait else { throw fail(.holdsEnd, "The next try is \(seconds) seconds away") }
            } else if hold.reason == .offline, networkWorks { throw fail(.holdsEnd, "The network is back") }
        }
    }

    private func audioWasDeleted(_ item: TranscriptionItem) -> Bool {
        // A cleanup that was cut short still has to tell the queue.
        if launch.cleanup.blocksWork, let id = item.recordingID, mayBeMissing.contains(id) { return true }
        guard let id = item.documentID else { return false }
        let number = documentNumbers[id]
        return mayBeMissing.contains(id) || knownAssets.contains { numbers[$0] == number && mayBeMissing.contains($0) }
    }

    private func checkMessages(kept: Set<String>, assets: [String: RecordingAsset]) throws {
        if let asset = assets.values.first(where: { Self.asksToRecover($0.captureIssue ?? "") }) {
            throw fail(.messagesAreTrue, "A saved recording says “\(asset.captureIssue ?? "")”")
        }
        let meeting = launch.meeting
        guard !meeting.isBusy else { return }
        if let count = expectsNotice {
            guard launch.told.count > count else { throw fail(.failuresExplained, "The recording ended by itself and nobody was told") }
        }
        var holds = false
        var messages = Array(launch.told.dropFirst(checkedMessages))
        if let issue = meeting.issue, issue != checkedIssue { messages.append(issue) }
        // Only what passed counts as read: a broken rule is looked at twice.
        defer { if holds { expectsNotice = nil; checkedMessages = launch.told.count; checkedIssue = meeting.issue } }
        guard let subject = recovering ?? current?.id else { holds = true; return }
        for message in messages {
            if Self.asksToRecover(message), !kept.contains(subject) {
                throw fail(.messagesAreTrue, "“\(message)” although nothing waits for recovery")
            }
            if message.contains("is saved in Transcribe"), assets[subject] == nil {
                throw fail(.messagesAreTrue, "“\(message)” although it is not")
            }
            if message.contains("Nothing was recorded"), captured[subject] ?? 0 > 0 {
                throw fail(.messagesAreTrue, "“\(message)” although \(captured[subject] ?? 0) seconds were")
            }
        }
        holds = true
    }

    private static func asksToRecover(_ message: String) -> Bool {
        ["available for recovery", "recover the saved audio", "recover it from"].contains(where: message.contains)
    }

    // MARK: - The end

    /// Every trouble is over: whatever is left can be finished, also by the next launch.
    func finish() async throws {
        isFinishing = true
        for step: TranscribeStep in [.service(refuses: false), .network(works: true), .disk(.fine), .history(refuses: .nothing), .list(works: true), .copies(works: true), .returnAudio, .slowToStop(false), .answerLate] { try await run(step) }
        launch.desk.answerAlways(true)
        try await settle(after: .finishWork)
        try await run(.stopRecording)
        if launch.cleanup.pendingScope != nil { try await run(.cleanUpAgain) }
        if launch.cleanup.blocksWork { throw fail(.continues, "The cleanup cannot be finished: \(launch.cleanup.error ?? "no reason")") }
        allowAgain()
        try await run(.continueHeld)
        for _ in 0..<20 where queue.remainingCount > 0 { try await run(.wait(4)) }
        for job in queue.jobs where job.count(.failed) + job.count(.cancelled) > 0 {
            // Its audio was deleted, or a day has passed.
            let ids = job.items.filter { item in
                item.state != .done && (item.input != nil || item.recordingID.map { !mayBeMissing.contains($0) && !discardable.contains($0) } == true)
            }.map(\.id)
            // Its setup may have changed: then it starts over, and `check` sees only the new transcript.
            discardable.formUnion(job.items.filter { $0.state != .done }.compactMap(\.documentID))
            if job.count(.failed) > 0 { _ = try? queue.retry(jobID: job.id) }
            if job.count(.cancelled) > 0 { _ = try? queue.resume(jobID: job.id) }
            for _ in 0..<20 where queue.remainingCount > 0 { try await run(.wait(4)) }
            if let item = queue.job(job.id)?.items.first(where: { ids.contains($0.id) && $0.state != .done }) {
                throw fail(.continues, "\(item.name) cannot be finished")
            }
        }
        if queue.remainingCount > 0 { throw fail(.queueMoves, "Files are left over") }
        for draft in launch.meeting.drafts where captured[draft.id] ?? 0 > 0 {
            recover(draft)
            try await run(.wait(0))
            guard try history.recording(id: draft.id) != nil else { throw fail(.continues, "Recording \(numbers[draft.id] ?? 0) cannot be recovered") }
        }
        let speech = launch.settings.asr
        for document in try resumable() {
            if let selection = document.configuration.dictation, var used = Self.models.first(where: { $0.engineID == selection.engineID }) {
                used.language = selection.language
                launch.settings.asr = used
            }
            launch.media.resume(id: document.id, dictation: dictation(for: document))
            try await run(.wait(0))
            guard try history.document(id: document.id)?.stage == .completed else {
                throw fail(.continues, "The transcript of sound \(documentNumbers[document.id] ?? 0) cannot be finished")
            }
        }
        launch.settings.asr = speech
        let done = Set(queue.jobs.flatMap(\.items).filter { $0.state == .done }.map(\.id))
        try await run(.quit)
        for item in queue.jobs.flatMap(\.items) where done.contains(item.id) && item.state != .done {
            throw fail(.nothingLeftRunning, "\(item.name) was finished and is \(item.state) after quitting")
        }
        // The last launch let go of every copy of a finished transcript.
        if let document = try documents().first(where: { $0.stage == .completed && $0.remoteFileID != nil }) {
            throw fail(.providerCopies, "The finished transcript of sound \(documentNumbers[document.id] ?? 0) still names its copy")
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: launch.directory.appendingPathComponent("MediaStaging").path)) ?? []
        guard left.isEmpty else { throw fail(.noLeftovers, "MediaStaging still holds \(left.count) files") }
    }
}
