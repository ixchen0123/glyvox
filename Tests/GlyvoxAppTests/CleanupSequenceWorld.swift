import Foundation
import GlyvoxControl
@testable import GlyvoxCore
import SQLite3
import Synchronization
import XCTest

/// One thing a person, the disk, a provider or macOS does around Remove Data and Reset App.
/// `CleanupSequenceTests` runs them in random orders; a failure prints them as code.
enum CleanupStep: Equatable, Sendable, CustomStringConvertible {
    typealias Scope = DataCleanupScope
    enum Thing: String, CaseIterable, Sendable {
        case dictation, recording, transcript, cloudTranscript, draft, queuedFile, queueResult, counts
        case kept, unsaved, vocabulary, profile, model, cloudCopy
    }
    /// Where nothing can be changed or deleted, as on a full or failing disk.
    enum Place: String, CaseIterable, Sendable { case folder, recordings, list, counts, model, database }
    /// What is unreadable from the next launch on.
    enum Damage: String, CaseIterable, Sendable { case names, transcripts, database, record }
    enum Moment: String, CaseIterable, Sendable { case starting, done, saved }

    case add(Thing)
    case ask(Scope, counts: Bool), confirm, cancel, retry, stop
    /// The next cleanup ends as in a crash, this many step events after it began.
    case crash(Int, Moment)
    case quit
    case lock(Place, Bool), damage(Damage)
    case provider(works: Bool), keychain(works: Bool), permissions(works: Bool), otherCopy(Bool)
    /// Clearing the settings has no effect this many times.
    case settingsStay(Int)
    /// Words that arrive while the next step runs.
    case dictate(after: Int)
    case saveAgain, command

    enum Kind: String, CaseIterable, Sendable {
        case add, ask, confirm, cancel, retry, stop, crash, quit, lock, damage, provider, keychain, permissions, otherCopy, settingsStay, dictate, saveAgain, command
    }
    var kind: Kind { Kind(rawValue: String(description.dropFirst().prefix { $0 != "(" }))! }

    var description: String {
        switch self {
        case .add(let thing): ".add(.\(thing))"
        case .ask(let scope, let counts): ".ask(.\(scope), counts: \(counts))"
        case .confirm: ".confirm"
        case .cancel: ".cancel"
        case .retry: ".retry"
        case .stop: ".stop"
        case .crash(let count, let moment): ".crash(\(count), .\(moment))"
        case .quit: ".quit"
        case .lock(let place, let on): ".lock(.\(place), \(on))"
        case .damage(let damage): ".damage(.\(damage))"
        case .provider(let works): ".provider(works: \(works))"
        case .keychain(let works): ".keychain(works: \(works))"
        case .permissions(let works): ".permissions(works: \(works))"
        case .otherCopy(let on): ".otherCopy(\(on))"
        case .settingsStay(let count): ".settingsStay(\(count))"
        case .dictate(let after): ".dictate(after: \(after))"
        case .saveAgain: ".saveAgain"
        case .command: ".command"
        }
    }
}

struct CleanupViolation: Error {
    enum Rule: String {
        case onlyConfirmed = "Only what was confirmed is deleted"
        case doneMeansGone = "What a finished cleanup deleted is gone and stays gone"
        case stepsOnce = "A finished step does not run again"
        case providerCopies = "A copy at a provider is deleted, still named, or the person is told"
        case explained = "A cleanup that did not finish says why and can be tried again or left"
        case usableAgain = "Glyvox works again after a cleanup"
        case ends = "Every cleanup can be ended"
    }
    let rule: Rule
    let detail: String
}

/// What lies outside the data folder. Nothing here is this Mac's.
final class CleanupMac: Sendable {
    struct State {
        var keys: Set<String> = ["llm.fixture", "asr.fixture"]
        var hasCaches = true
        var loginItem = true
        var permissionResets = 0
        var preferenceResets = 0
        /// How many times clearing the settings will do nothing.
        var settingsStay = 0
        /// How often settings were cleared again because the test kept them.
        var expectedRepeats = 0
        /// Settings that were still there right after clearing although nothing in the test kept them.
        var unexplainedLeftover: String?
        var keychainWorks = true, permissionsWork = true, providerWorks = true
        var otherCopyRuns = false
        /// Files a provider still holds.
        var held: Set<String> = []
        var speechWaits = false
        var words = ""
    }
    let state = Mutex(State())
    struct Refusal: LocalizedError { var errorDescription: String? { "Refused by the test." } }

    /// With `inMemory` the settings are not on disk, and clearing them says nothing about macOS.
    func actions(settings suite: String, inMemory: Bool = false) -> ResetActions {
        ResetActions(
            removeCaches: { self.state.withLock { $0.hasCaches = false } },
            removeKeys: { try self.state.withLock { guard $0.keychainWorks else { throw Refusal() }; $0.keys = [] } },
            resetPreferences: {
                self.state.withLock { $0.preferenceResets += 1 }
                let isKept = self.state.withLock { $0.settingsStay > 0 }
                var reset = PreferenceReset()
                if inMemory {
                    let memory = MemoryDefaults(suite)
                    reset.clear = { _ in
                        for name in memory.names { memory.removeObject(forKey: name) }
                        for (name, mark) in AppResetAdapters.resetMarks { memory.set(mark, forKey: name) }
                    }
                    reset.names = { _ in (memory.names, memory.names) }
                }
                let clear = reset.clear
                reset.clear = { domain in
                    guard self.state.withLock({ state in
                        guard state.settingsStay > 0 else { return true }
                        state.settingsStay -= 1
                        return false
                    }) else { return }
                    clear(domain)
                }
                if isKept { reset.pause = { _ in } }
                // Gone late, cleared again or not cleared: when nothing here kept them, it is a finding (AD-346).
                do {
                    let found = try await reset.run([TestScratch.domain(suite)])
                    guard !found.isEmpty else { return }
                    self.state.withLock { if isKept { $0.expectedRepeats += 1 } else { $0.unexplainedLeftover = "\(found.map { "\($0.atOnce) at once, \($0.afterWaiting) after waiting" })" } }
                } catch {
                    if !isKept { self.state.withLock { $0.unexplainedLeftover = "\(error)" } }
                    throw error
                }
            },
            resetPermissions: { try self.state.withLock { guard $0.permissionsWork else { throw Refusal() }; $0.permissionResets += 1 } },
            otherCopyIsRunning: { self.state.withLock { $0.otherCopyRuns } })
    }

    struct Speech: Transcriber {
        let id = "cleanup-sequence-speech"
        let mac: CleanupMac
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            while mac.state.withLock({ $0.speechWaits }) { try await Task.sleep(for: .microseconds(200), tolerance: .zero) }
            return Transcript(text: mac.state.withLock { $0.words }, engine: id, latencyMs: 1)
        }
    }
}

/// The real app container on a disposable folder, with everything outside it replaced.
@MainActor
final class CleanupSequenceWorld {
    enum Situation: String, CaseIterable {
        case finished, finishedReset = "finished reset", refused, unfinished, resumed, stopped, stoppedReset = "stopped reset"
        case crashed, previewFailed = "count failed", recordUnreadable = "record unreadable", historyUnavailable = "history unavailable"
        case busy = "words arrived in between", told = "told about a copy at a provider", commandRefused = "command refused"
        case damagedReset = "reset with a damaged database", textCameBack = "saved again after a cleanup"
        case settingsRepeated = "settings cleared twice", settingsStayed = "settings that could not be cleared"
    }
    /// A piece of data that can be recognized by its bytes or by its place in memory.
    private struct Item {
        enum Place { case folder, audio, kept(UUID), unsaved }
        let marker: String
        let place: Place
        var removedBy: Set<DataCleanupScope>
        /// Damage or a quit may have taken it, so it need not be there; a cleanup still has to delete it.
        var mayBeMissing = false
        var isGone = false
    }

    private(set) var reached: Set<Situation> = [] { didSet { if isFinishing { reached = oldValue } } }
    private(set) var acted: [CleanupStep.Kind: Int] = [:]
    private(set) var container: AppContainer
    private let root: URL
    private var directory: URL
    private let suite = "cleanup-sequence-\(UUID().uuidString)"
    private let mac = CleanupMac()
    private var items: [Item] = []
    /// What dictation left at a provider. No isolated container can delete it.
    private var copies: Set<String> = []
    private var number = 0, launches = 0
    private var locked: Set<CleanupStep.Place> = []
    private var damaged: Set<CleanupStep.Damage> = []
    private var releaseAfter: Int?
    private var crash: (left: Int, moment: CleanupStep.Moment)?
    private var crashedInto: URL?
    /// The steps this cleanup has recorded as done, also across launches.
    private var saved: [String] = []
    /// Thrown inside a cleanup, it would only end that cleanup.
    private var repeated: CleanupViolation?
    private var isFinishing = false
    private static let samples = (0..<1_600).map { sinf(Float($0) * 0.09) * 0.3 }
    private static let settingsKey = "cleanup-sequence-choice"

    init() async throws {
        root = TestScratch.directory.appendingPathComponent("glyvox-cleanup-sequence-\(UUID().uuidString)", isDirectory: true)
        // Nothing below may ever see real data.
        guard root.standardizedFileURL.path.hasPrefix(TestScratch.directory.standardizedFileURL.path + "/"),
              !root.path.contains("Application Support") else { fatalError("The test folder is not disposable") }
        directory = root.appendingPathComponent("launch-0", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        TestScratch.defaultsOnDisk(suite).set(true, forKey: Self.settingsKey)
        container = Self.open(directory, suite: suite, mac: mac)
        await prepare()
    }

    private static func open(_ directory: URL, suite: String, mac: CleanupMac) -> AppContainer {
        let settings = AppSettings(defaults: TestScratch.defaultsOnDisk(suite))
        settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        settings.llm = LLMConfig(kind: .none)
        settings.commandLineEnabled = true
        return AppContainer(settings: settings, dataDirectory: directory,
            mediaRemoteCleanup: { document in
                try mac.state.withLock {
                    guard $0.providerWorks else { throw CleanupMac.Refusal() }
                    if let file = document.remoteFileID { $0.held.remove(file) }
                }
            },
            permissions: SystemPermissions(checkAccessibility: { .full }, checkMicrophone: { .authorized },
                                           promptAccessibility: { XCTFail("App tests never prompt for Accessibility") }),
            loginService: .init(isSystem: false, state: { mac.state.withLock { $0.loginItem } ? .on : .off },
                                register: { mac.state.withLock { $0.loginItem = true } },
                                unregister: { mac.state.withLock { $0.loginItem = false } }, openSettings: {}),
            resetActions: mac.actions(settings: suite),
            dictationBoundary: .init(recorder: AudioRecorder(), transcriberBuilder: { _ in CleanupMac.Speech(mac: mac) },
                                     recordingPreflight: { _, _, _, _, _ in throw CancellationError() },
                                     requestMicrophoneAccess: { false }))
    }

    private func prepare() async {
        container.microphones.useRenderDevices([
            Microphone(id: 100, uid: "fixture-main", name: "Fixture Main", inputChannelCount: 2),
        ], systemDefaultID: 100)
        container.pipeline.mediaPreflight = { _, _, _ in }
        // Its files stay where they are; `QueueCleanupTests` covers a queue at work.
        await container.mediaQueue?.suspendWork()
        if container.history == nil { reached.insert(.historyUnavailable) }
        container.cleanup.onStep = { [weak self] id, moment in try self?.note(id, moment) }
    }

    func close() {
        mac.state.withLock { $0.speechWaits = false }
        setLocks(on: false)
        TestScratch.removeDefaults(suite)
        try? FileManager.default.removeItem(at: root)
    }

    private var cleanup: DataCleanupCoordinator { container.cleanup }
    private var pipeline: DictationPipeline { container.pipeline }
    var state: String {
        "pending \(cleanup.pendingScope?.rawValue ?? "nothing") after \(cleanup.completedSteps), finished \(cleanup.finishedScope?.rawValue ?? "nothing"), "
            + "refused \(cleanup.refusedScope?.rawValue ?? "nothing"), said “\(cleanup.error ?? container.cleanupRequest.error ?? "nothing")”, "
            + "dictation \(pipeline.state), kept \(pipeline.pendingRecordings.map(\.issue)), unsaved \(pipeline.unsavedHistory.count)"
    }
    private func fail(_ rule: CleanupViolation.Rule, _ detail: String) -> CleanupViolation { .init(rule: rule, detail: detail + "\n  " + state) }

    // MARK: - Steps

    func run(_ step: CleanupStep) async throws {
        let releases = releaseAfter
        releaseAfter = nil
        if let releases {
            Task { [mac] in
                for _ in 0..<releases { await Task.yield() }
                mac.state.withLock { $0.speechWaits = false }
            }
        }
        if try await act(on: step), !isFinishing { acted[step.kind, default: 0] += 1 }
        if crashedInto != nil { try await reopen() }
        // Words that are still to come wait for the next step.
        if releaseAfter == nil { try await settle() }
        setLocks(on: true)
        if let repeated { throw repeated }
        try check()
    }

    /// False when there was nothing to do.
    private func act(on step: CleanupStep) async throws -> Bool {
        switch step {
        case .add(let thing): return try await add(thing)
        case .ask(let scope, let counts):
            guard container.canStartCleanup else { return false }
            await ask(scope, counts: counts)
        case .confirm:
            guard let scope = container.cleanupRequest.scope, container.cleanupRequest.preview != nil else { return false }
            try await delete(scope) { await self.container.cleanupRequest.confirm(in: self.container) }
        case .cancel:
            guard container.cleanupRequest.isConfirming else { return false }
            container.cleanupRequest.cancel(in: container)
            guard !container.navigation.isConfirmingCleanup, container.cleanupRequest.preview == nil else {
                throw fail(.usableAgain, "A cancelled cleanup is still asked about")
            }
        case .retry: return try await retry()
        case .stop:
            guard cleanup.canStop else { return false }
            let scope = cleanup.pendingScope
            container.stopCleanup()
            guard cleanup.stopped != nil else {
                guard locked.contains(.folder), cleanup.error != nil else { throw fail(.ends, "Stop did nothing") }
                return true
            }
            saved = []
            reached.insert(scope == .reset ? .stoppedReset : .stopped)
        case .crash(let left, let moment):
            crash = (left, moment)
        case .quit:
            guard !cleanup.isRunning else { return false }
            pipeline.beginQuitting()
            await pipeline.finishDeliveryForQuit()
            try await copyFolder()
            try await reopen()
        case .lock(let place, let on):
            guard locked.contains(place) != on else { return false }
            setLocks(on: false)
            if on { locked.insert(place) } else { locked.remove(place) }
        case .damage(let damage): return try await self.damage(damage)
        case .provider(let works): return change(\.providerWorks, works)
        case .keychain(let works): return change(\.keychainWorks, works)
        case .permissions(let works): return change(\.permissionsWork, works)
        case .settingsStay(let count): mac.state.withLock { $0.settingsStay = count }
        case .otherCopy(let on): return change(\.otherCopyRuns, on)
        case .dictate(let after): return dictate(after: after)
        case .saveAgain:
            guard pipeline.hasUnsavedDictations || cleanup.finishedScope != nil else { return false }
            if cleanup.finishedScope != nil { reached.insert(.textCameBack) }
            await pipeline.retryHistorySave()
        case .command: try await command()
        }
        return true
    }

    private func change(_ path: WritableKeyPath<CleanupMac.State, Bool>, _ value: Bool) -> Bool {
        mac.state.withLock {
            guard $0[keyPath: path] != value else { return false }
            $0[keyPath: path] = value
            return true
        }
    }

    private func ask(_ scope: DataCleanupScope, counts: Bool) async {
        let usual = DataCleanupRequest().loadPreview
        container.cleanupRequest.loadPreview = { app, scope in
            guard counts else { throw CleanupMac.Refusal() }
            return try await usual(app, scope)
        }
        await container.cleanupRequest.ask(scope, in: container)
        container.cleanupRequest.loadPreview = usual
        if container.cleanupRequest.error != nil { reached.insert(.previewFailed) }
    }

    /// The Retry button of the sheet over the window, or the one in Settings.
    private func retry() async throws -> Bool {
        if let scope = cleanup.pendingScope {
            reached.insert(.resumed)
            try await delete(scope) { await self.container.performCleanup(scope) }
            return true
        }
        guard let scope = container.cleanupRequest.retryScope(in: container), container.canStartCleanup else { return false }
        await ask(scope, counts: true)
        return true
    }

    /// Runs a cleanup and compares what it says with what is left.
    private func delete(_ scope: DataCleanupScope, _ work: () async -> Void) async throws {
        let resumes = cleanup.pendingScope != nil
        if !resumes { saved = []; openedEmpty = false }
        let before = items
        await work()
        if scope == .audio, cleanup.refusedScope == nil {
            // Files without their audio are cancelled, and History takes finished ones along.
            for index in items.indices where items[index].marker.hasPrefix("queuedFile-") { items[index].removedBy.insert(.history) }
        }
        guard crashedInto == nil else { return }
        if cleanup.finishedScope == scope, cleanup.error == nil {
            reached.insert(scope == .reset ? .finishedReset : .finished)
            if scope == .reset, !damaged.isDisjoint(with: [.names, .transcripts, .database]) { reached.insert(.damagedReset) }
            guard saved == scope.stepIDs else { throw fail(.explained, "The steps were \(saved), the list says \(scope.stepIDs)") }
            for index in items.indices where items[index].removedBy.contains(scope) { items[index].isGone = true }
            if scope != .reset { try checkUsable() }
        } else if cleanup.blocksWork {
            guard resumes || scope == .reset || container.history != nil else {
                throw fail(.ends, "\(scope) began without a database it could empty")
            }
            reached.insert(.unfinished)
        } else {
            reached.insert(.refused)
            guard cleanup.refusedScope == scope, cleanup.error != nil, container.cleanupRequest.retryScope(in: container) == scope else {
                throw fail(.explained, "\(scope) did not begin")
            }
            items = before
            try checkUsable()
        }
    }

    private func checkUsable() throws {
        guard !pipeline.isMaintainingData, !container.hotkeys.suspended, !container.navigation.isConfirmingCleanup, !cleanup.blocksWork else {
            throw fail(.usableAgain, "Maintaining \(pipeline.isMaintainingData), shortcuts off \(container.hotkeys.suspended)")
        }
    }

    private func note(_ id: String, _ moment: DataCleanupCoordinator.Moment) throws {
        if moment == .starting, saved.contains(id) { repeated = fail(.stepsOnce, "“\(id)” ran again") }
        // On disk. A crash after a record that failed to save repeats the step, as it must.
        if moment == .saved { saved.append(id) }
        guard let waiting = crash, "\(moment)" == waiting.moment.rawValue else { return }
        guard waiting.left == 0 else { crash = (waiting.left - 1, waiting.moment); return }
        crash = nil
        setLocks(on: false)
        launches += 1
        let next = root.appendingPathComponent("launch-\(launches)", isDirectory: true)
        try FileManager.default.copyItem(at: directory, to: next)
        crashedInto = next
        reached.insert(.crashed)
        throw CancellationError()
    }

    private func command() async throws {
        let marker = next("command")
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: root.appendingPathComponent("control")).staging)
        let reply = await ControlRouter(container: container, staging: staging)
            .perform(ControlRequest(v: ControlProtocol.version, command: "dictionary add", args: ["term": .string(marker)]),
                     cancellation: ControlCancellation()) { _ in }
        if case .result = reply {
            guard !cleanup.blocksWork else { throw fail(.doneMeansGone, "A command was answered during a cleanup") }
            if !locked.contains(.folder) { items.append(Item(marker: marker, place: .folder, removedBy: [.reset])) }
        } else if cleanup.blocksWork { reached.insert(.commandRefused) }
    }

    // MARK: - Data

    private func next(_ name: String) -> String { number += 1; return "\(name)-\(number)-zq" }

    private func record(_ text: String) -> DictationRecord {
        DictationRecord(appBundleId: "com.example.notes", appName: "Notes", mode: "Clean", family: "other", rawTranscript: text,
                        refinedText: text, finalText: text, asrEngine: "fixture", audioSeconds: 0.1, asrMs: 1, llmMs: 0, inserted: true)
    }

    private func add(_ thing: CleanupStep.Thing) async throws -> Bool {
        guard !cleanup.blocksWork, !pipeline.isBusy, let history = container.history,
              damaged.isDisjoint(with: [.names, .transcripts, .database]) else { return false }
        setLocks(on: false)
        defer { setLocks(on: true) }
        let marker = next(thing.rawValue)
        let text: Set<DataCleanupScope> = [.history, .historyAndAudio, .reset], audio: Set<DataCleanupScope> = [.audio, .historyAndAudio, .reset]
        func write(_ path: String) throws {
            let file = directory.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(marker.utf8).write(to: file)
        }
        func keep(_ asset: RecordingAsset) { items.append(Item(marker: asset.filename, place: .audio, removedBy: audio)) }
        switch thing {
        case .dictation:
            let saved = try history.save(record(marker), samples: Self.samples)
            if let id = saved.recordingID, let asset = try history.recording(id: id) { keep(asset) }
            items.append(Item(marker: marker, place: .folder, removedBy: text))
        case .recording: keep(try history.saveRecording(samples: Self.samples, source: .imported))
        case .transcript, .cloudTranscript:
            let asset = try history.saveRecording(samples: Self.samples, source: .imported)
            keep(asset)
            var document = try history.createDocument(asset: asset, title: marker, configuration: .init(engine: thing == .transcript ? .local : .soniox))
            document.speakerNames = ["1": marker + "-name"]
            if thing == .cloudTranscript {
                let id = UUID().uuidString.lowercased()
                document.remoteFileID = id
                mac.state.withLock { _ = $0.held.insert(id) }
            }
            try history.updateDocument(document)
            try history.rememberSpeakerNames([marker + "-name"])
            items.append(Item(marker: marker, place: .folder, removedBy: text))
        case .draft:
            let writer = try MeetingAudioWriter(directory: directory, microphone: true)
            try writer.append(Self.samples, track: .microphone, at: 0)
            try writer.note(marker)
            items.append(Item(marker: marker, place: .folder, removedBy: audio))
        case .queuedFile:
            guard let queue = container.mediaQueue else { return false }
            queue.start()
            try queue.prepareInputsDirectory()
            let staged = UUID().uuidString + ".wav"
            try WAVEncoder.encode(samples: Self.samples).write(to: queue.inputsDirectory.appendingPathComponent(staged))
            _ = try queue.submit([.staged(staged, name: marker)], options: TranscriptionJobOptions(profileID: RefinementProfile.cleanID, refine: false))
            items.append(Item(marker: staged, place: .folder, removedBy: audio))
            items.append(Item(marker: marker, place: .folder, removedBy: [.historyAndAudio, .reset]))
        case .queueResult:
            try write("TranscriptionResults/\(UUID().uuidString).json")
            items.append(Item(marker: marker, place: .folder, removedBy: text))
        case .counts:
            // Set aside by an earlier launch that could not read it.
            await pipeline.metrics?.noteAcceptedPress()
            try write("speed-metrics.unreadable-\(number).json")
            items.append(Item(marker: marker, place: .folder, removedBy: text))
        case .kept:
            guard pipeline.pendingRecordings.count < 2 else { return false }
            pipeline.retain(Self.samples, context: .empty, target: nil, output: output, issue: marker)
            guard let id = pipeline.latestPendingDictation?.id else { return false }
            items.append(Item(marker: marker, place: .kept(id), removedBy: audio))
        case .unsaved:
            pipeline.unsavedHistory.append(.init(record(marker), samples: Self.samples))
            items.append(Item(marker: marker, place: .unsaved, removedBy: text))
        case .vocabulary:
            container.dictionary.add(DictionaryEntry(term: marker))
            items.append(Item(marker: marker, place: .folder, removedBy: [.reset]))
        case .profile:
            container.profiles.add(RefinementProfile(name: marker, instructions: "Keep it."))
            items.append(Item(marker: marker, place: .folder, removedBy: [.reset]))
        case .model:
            try write("Models/fixture/weights.bin")
            for index in items.indices where items[index].marker.hasPrefix("model-") { items[index].mayBeMissing = true }
            items.append(Item(marker: marker, place: .folder, removedBy: [.reset]))
        case .cloudCopy:
            let id = UUID().uuidString.lowercased()
            await container.cloudCopies.add(CloudCopy(.sonioxFile, id))
            items.append(Item(marker: id, place: .folder, removedBy: [.reset]))
            copies.insert(id)
        }
        return true
    }

    /// Writes into the person's own file, which no cleanup may touch.
    private var output: DictationPipeline.OutputSnapshot {
        .init(destination: .cursor, scriptPath: "", insertionMethod: container.settings.insertionMethod,
              profileOutput: ProfileOutput(kind: .file, filePath: root.appendingPathComponent("notes.txt").path))
    }

    private func dictate(after: Int) -> Bool {
        guard !pipeline.isBusy, !cleanup.blocksWork, container.history != nil, damaged.isEmpty, pipeline.pendingRecordings.isEmpty else { return false }
        let marker = next("spoken")
        mac.state.withLock { $0.words = marker; $0.speechWaits = true }
        // Long enough to be heard.
        pipeline.retain((0..<5).flatMap { _ in Self.samples }, context: .empty, target: nil, output: output, issue: marker)
        pipeline.retryRecording()
        releaseAfter = after
        items.append(Item(marker: marker, place: .unsaved, removedBy: [.history, .historyAndAudio, .reset]))
        reached.insert(.busy)
        return true
    }

    // MARK: - Trouble

    private func path(_ place: CleanupStep.Place) -> URL {
        switch place {
        case .folder: directory
        case .recordings: directory.appendingPathComponent("Recordings")
        case .list: directory.appendingPathComponent("transcription-queue.json")
        case .counts: directory.appendingPathComponent("speed-metrics.json")
        case .model: directory.appendingPathComponent("Models/fixture/weights.bin")
        case .database: directory.appendingPathComponent("history.sqlite")
        }
    }
    private func setLocks(on: Bool) {
        for place in locked {
            let path = path(place).path
            if place == .counts {
                // With what an earlier launch set aside.
                for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix("speed-metrics") {
                    _ = chflags(directory.appendingPathComponent(name).path, on ? UInt32(UF_IMMUTABLE) : 0)
                }
            } else if place == .folder || place == .recordings { _ = chmod(path, on ? 0o500 : 0o700) } else { _ = chflags(path, on ? UInt32(UF_IMMUTABLE) : 0) }
        }
    }

    private func damage(_ damage: CleanupStep.Damage) async throws -> Bool {
        guard !damaged.contains(damage), damage == .record || container.history != nil else { return false }
        if damage == .record { guard cleanup.pendingScope != nil else { return false } }
        try await copyFolder()
        guard let folder = crashedInto else { return false }
        damaged.insert(damage)
        if damage == .record {
            try Data("{".utf8).write(to: folder.appendingPathComponent("cleanup.json"))
            reached.insert(.recordUnreadable)
        } else {
            let table = damage == .names ? "speakerName" : damage == .transcripts ? "mediaDocument" : nil
            let page = try table.map { try Self.rootPage(of: $0, in: folder) } ?? 1
            let file = try FileHandle(forUpdating: folder.appendingPathComponent("history.sqlite"))
            // Its header only: what the page holds stays in the file.
            try file.seek(toOffset: UInt64(page - 1) * 4_096)
            try file.write(contentsOf: Data(repeating: 0xFF, count: 8))
            try file.close()
            for index in items.indices { items[index].mayBeMissing = true }
        }
        try await reopen()
        if damage == .record {
            // The record was the only place that still said so.
            let contents = try contents()
            func isNamed(_ id: String) -> Bool { contents.range(of: Data(id.utf8)) != nil }
            copies = copies.filter(isNamed)
            mac.state.withLock { $0.held = $0.held.filter(isNamed) }
        }
        return true
    }

    private static func rootPage(of table: String, in folder: URL) throws -> Int {
        var database: OpaquePointer?, statement: OpaquePointer?
        defer { sqlite3_finalize(statement); sqlite3_close(database) }
        guard sqlite3_open_v2(folder.appendingPathComponent("history.sqlite").path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(database, "SELECT rootpage FROM sqlite_master WHERE name = '\(table)'", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { throw CocoaError(.fileReadUnknown) }
        return Int(sqlite3_column_int(statement, 0))
    }

    /// The folder as a quit or a crash leaves it.
    private func copyFolder() async throws {
        setLocks(on: false)
        launches += 1
        let next = root.appendingPathComponent("launch-\(launches)", isDirectory: true)
        try FileManager.default.copyItem(at: directory, to: next)
        crashedInto = next
    }

    private func reopen() async throws {
        guard let next = crashedInto else { return }
        crashedInto = nil
        mac.state.withLock { $0.speechWaits = false }
        pipeline.cancel()
        directory = next
        let onDisk = try contents()
        // What was only in memory is lost with it, unless quitting saved it.
        for index in items.indices {
            switch items[index].place {
            case .kept: items[index].mayBeMissing = true
            case .unsaved: if onDisk.range(of: Data(items[index].marker.utf8)) == nil { items[index].mayBeMissing = true }
            default: break
            }
        }
        // Reset has deleted the database, damaged or not.
        if !FileManager.default.fileExists(atPath: next.appendingPathComponent("history.sqlite").path) { openedEmpty = true; damaged = [] }
        container = Self.open(next, suite: suite, mac: mac)
        await prepare()
        guard cleanup.pendingScope == nil || pipeline.isMaintainingData else { throw fail(.onlyConfirmed, "An unfinished cleanup does not hold back other work") }
    }

    // MARK: - Checks

    private func settle() async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while pipeline.state.isBusy || pipeline.isFinishingDelivery || pipeline.isSavingHistory {
            guard ContinuousClock.now < deadline else { throw fail(.usableAgain, "The dictation does not end: \(pipeline.state)") }
            try await Task.sleep(for: .microseconds(500), tolerance: .zero)
        }
    }

    /// Every byte in the data folder, and the names of its files.
    private func contents() throws -> Data {
        var all = Data()
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else { return all }
        for case let file as URL in files {
            all.append(Data((file.lastPathComponent + "\n").utf8))
            guard file.pathExtension != "wav" else { continue }
            do {
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
                all.append(try Data(contentsOf: file))
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                // Half of a save that has ended since: look again for the finished file.
                return try self.contents()
            }
        }
        return all
    }

    /// Once in 1,000 orders the settings were still there right after Reset. This tells a reader that was
    /// too early from settings that Reset really left: read again, then later and from the file itself.
    private func lookAgain(_ settings: UserDefaults) -> String {
        func read(_ settings: UserDefaults) -> String {
            "choice \(settings.bool(forKey: Self.settingsKey)), reset mark \(settings.bool(forKey: "glyvox.legacyDefaultsImported"))"
        }
        func file() -> String {
            NSDictionary(contentsOfFile: TestScratch.domain(suite) + ".plist").map { "\($0.allKeys)" } ?? "none"
        }
        let again = read(settings), before = file()
        Thread.sleep(forTimeInterval: 0.2)
        return "; read again: \(again), file \(before); 0.2 s later: \(read(TestScratch.defaultsOnDisk(suite))), file \(file())"
    }

    private func check() throws {
        let contents = try contents()
        let unsaved = pipeline.unsavedHistory.map(\.record.finalText)
        // Nothing may be deleted for a cleanup that has not begun.
        let begun = cleanup.pendingScope ?? cleanup.stopped?.scope
        for index in items.indices {
            let item = items[index]
            let isThere: Bool = switch item.place {
            case .folder: contents.range(of: Data(item.marker.utf8)) != nil
            case .audio: FileManager.default.fileExists(atPath: directory.appendingPathComponent("Recordings/" + item.marker).path)
            case .kept(let id): pipeline.pendingRecordings.contains { $0.id == id }
            case .unsaved: unsaved.contains(item.marker) || contents.range(of: Data(item.marker.utf8)) != nil
            }
            if item.isGone {
                guard !isThere, contents.range(of: Data(item.marker.utf8)) == nil else { throw fail(.doneMeansGone, "“\(item.marker)” is still there") }
            } else if !isThere, !item.mayBeMissing {
                // A cleanup under way, or stopped, may have deleted it; from then on it may be missing.
                guard let begun, item.removedBy.contains(begun) else {
                    // Words still being recognized are nowhere yet.
                    if case .unsaved = item.place, releaseAfter != nil || pipeline.pendingRecordings.contains(where: { $0.issue == item.marker }) { continue }
                    throw fail(.onlyConfirmed, "“\(item.marker)” is missing")
                }
                items[index].mayBeMissing = true
            }
        }
        try checkProviders(contents)
        let outside = mac.state.withLock { $0 }
        if let found = outside.unexplainedLeftover {
            throw fail(.doneMeansGone, "Settings were still there right after clearing, though nothing kept them: \(found)")
        }
        if outside.expectedRepeats > 0 { reached.insert(.settingsRepeated) }
        if cleanup.error == CleanupError.settingsStay.localizedDescription {
            reached.insert(.settingsStayed)
            guard cleanup.pendingScope == .reset, cleanup.finishedScope == nil, !cleanup.completedSteps.contains("settings") else {
                throw fail(.doneMeansGone, "Settings stayed, and Reset went on")
            }
        }
        let settings = TestScratch.defaultsOnDisk(suite)
        let choice = settings.bool(forKey: Self.settingsKey)
        if cleanup.finishedScope == .reset {
            resetBegan = true
            // Opened again after the files went, Glyvox has made itself a new, empty database.
            let left = try FileManager.default.contentsOfDirectory(atPath: directory.path)
                .filter { $0 != ".glyvox-data.lock" && !(openedEmpty && $0.hasPrefix("history.sqlite")) }
            guard left.isEmpty else { throw fail(.doneMeansGone, "Reset left \(left)") }
            guard outside.keys.isEmpty, !outside.hasCaches, !outside.loginItem, outside.permissionResets > 0, !choice else {
                throw fail(.doneMeansGone, "Reset left \(outside.keys), caches \(outside.hasCaches), login \(outside.loginItem), choice \(choice)\(choice ? lookAgain(settings) : "")")
            }
        } else if begun != .reset, !resetBegan {
            guard outside.keys.count == 2, outside.hasCaches, outside.loginItem, outside.permissionResets == 0, choice else {
                throw fail(.onlyConfirmed, "Without a reset: \(outside.keys), caches \(outside.hasCaches), login \(outside.loginItem), choice \(choice)")
            }
        } else { resetBegan = true }
        if cleanup.blocksWork, !cleanup.isRunning, !cleanup.needsReopening {
            guard cleanup.canStop, pipeline.isMaintainingData else { throw fail(.explained, "Nothing leads out of the unfinished cleanup") }
            guard FileManager.default.fileExists(atPath: directory.appendingPathComponent("cleanup.json").path) else {
                throw fail(.usableAgain, "Locked for a cleanup that deleted nothing and left no record")
            }
        }
        if case .some = cleanup.refusedScope, cleanup.error == nil { throw fail(.explained, "No reason") }
    }

    private func checkProviders(_ contents: Data) throws {
        let isOver = cleanup.finishedScope != nil || cleanup.stopped != nil
        func unnamed(_ ids: Set<String>) -> Set<String> { ids.filter { contents.range(of: Data($0.utf8)) == nil } }
        let held = unnamed(mac.state.withLock { $0.held }), left = unnamed(copies)
        guard held.isEmpty || cleanup.notes.sonioxMayKeepAudio, left.isEmpty || !cleanup.notes.copiesLeft.isEmpty else {
            throw fail(.providerCopies, "A provider still holds \(held) and \(left), and nothing says so")
        }
        if isOver, !held.isEmpty || !left.isEmpty {
            reached.insert(.told)
            mac.state.withLock { $0.held.subtract(held) }
            copies.subtract(left)
        }
    }

    private var openedEmpty = false
    /// Also after its cleanup was stopped or its folder reopened.
    private var resetBegan = false

    /// Once nothing stands in the way, whatever is unfinished can be finished or left, and Reset works.
    func finish() async throws {
        isFinishing = true
        crash = nil
        mac.state.withLock { $0.keychainWorks = true; $0.permissionsWork = true; $0.providerWorks = true; $0.otherCopyRuns = false; $0.settingsStay = 0; $0.speechWaits = false }
        setLocks(on: false); locked = []
        releaseAfter = nil
        try await settle()
        try check()
        if cleanup.pendingScope != nil {
            try await run(.retry)
            if damaged.isEmpty, cleanup.finishedScope == nil { throw fail(.ends, "Retry did not finish") }
        }
        if !cleanup.needsReopening, cleanup.blocksWork {
            try await run(.stop)
            guard cleanup.needsReopening || !cleanup.blocksWork else { throw fail(.ends, "Stop did not end it") }
        }
        if cleanup.needsReopening { try await run(.command); try await run(.quit) }
        guard !cleanup.blocksWork else { throw fail(.usableAgain, "Opened again, Glyvox is still blocked") }
        container.cleanupRequest.cancel(in: container)
        try await run(.ask(.reset, counts: true))
        try await run(.confirm)
        guard cleanup.finishedScope == .reset else { throw fail(.ends, "Reset did not finish") }
        try await run(.saveAgain); try await run(.command); try await run(.quit)
        guard container.history != nil, !cleanup.blocksWork, try container.history?.count() == 0 else { throw fail(.usableAgain, "Not new after Reset") }
    }
}
