import CryptoKit
import Foundation
@testable import GlyvoxCore
import Synchronization
import XCTest

/// One thing a person, the network, a model or macOS does. `ModelSequenceTests` runs them in
/// random orders; a failure prints them as code.
enum ModelStep: Equatable, Sendable, CustomStringConvertible {
    enum Model: Int, CaseIterable, Sendable { case qwen, cohere, whisper, turbo, parakeet }
    enum Network: String, CaseIterable, Sendable { case works, waits, offline, drops }

    case choose(Model)
    case bindProfile(Model?)
    case switchProfile
    case download(Model), downloadChosen, cancel(Model), delete(Model)
    case network(Network)
    /// While the others wait for the network, this one's files come through.
    case arrive(Model)
    case load, unload, loadFromCommand(Model)
    case loadAnswers(works: Bool)
    /// Native code that keeps loading after it was told to stop.
    case stubborn(Bool)
    case dictate, transcribe(Model), speechAnswers
    /// The transcription queue asks an online service, whatever else happens here (AD-423).
    case askOnline, onlineAnswers
    case wait(minutes: Double)
    case idleCheck, memoryPressure
    case resetData, relaunch
    /// Parakeet as it was installed before its files changed, and its newer files (AD-402).
    case installOlder, update

    /// Every kind of step, by its name in code.
    static let names = ["choose", "bindProfile", "switchProfile", "download", "downloadChosen", "cancel", "delete", "network", "arrive",
                        "load", "unload", "loadFromCommand", "loadAnswers", "stubborn", "dictate", "transcribe", "speechAnswers",
                        "askOnline", "onlineAnswers", "wait", "idleCheck", "memoryPressure", "resetData", "relaunch", "installOlder", "update"]
    var name: String { String(description.dropFirst().prefix { $0 != "(" }) }

    var description: String {
        switch self {
        case .choose(let model): ".choose(.\(model))"
        case .bindProfile(let model): model.map { ".bindProfile(.\($0))" } ?? ".bindProfile(nil)"
        case .switchProfile: ".switchProfile"
        case .download(let model): ".download(.\(model))"
        case .downloadChosen: ".downloadChosen"
        case .cancel(let model): ".cancel(.\(model))"
        case .delete(let model): ".delete(.\(model))"
        case .network(let network): ".network(.\(network))"
        case .arrive(let model): ".arrive(.\(model))"
        case .load: ".load"
        case .unload: ".unload"
        case .loadFromCommand(let model): ".loadFromCommand(.\(model))"
        case .loadAnswers(let works): ".loadAnswers(works: \(works))"
        case .stubborn(let on): ".stubborn(\(on))"
        case .dictate: ".dictate"
        case .transcribe(let model): ".transcribe(.\(model))"
        case .speechAnswers: ".speechAnswers"
        case .askOnline: ".askOnline"
        case .onlineAnswers: ".onlineAnswers"
        case .wait(let minutes): ".wait(minutes: \(minutes))"
        case .idleCheck: ".idleCheck"
        case .memoryPressure: ".memoryPressure"
        case .resetData: ".resetData"
        case .relaunch: ".relaunch"
        case .installOlder: ".installOlder"
        case .update: ".update"
        }
    }
}

struct ModelViolation: Error, CustomStringConvertible {
    enum Rule: String, CaseIterable {
        case filesInUseStay = "The files of a model that loads, waits or transcribes are never deleted or replaced"
        case versionsStayApart = "An installed model has all of its older files or all of its newer ones"
        case unfinishedIsNeverUsed = "An unfinished download never counts as a usable model"
        case installedStays = "An installed model goes only when a person deletes it"
        case choiceStays = "A late download or load never replaces a newer choice"
        case workEnds = "Nothing stays loading or downloading forever"
        case failuresAreTrue = "A failure says why, and goes once the reason is gone"
        case retryWorks = "Trying again works once the cause is gone"
        case oneModel = "At most one speech model is in memory"
        case dictationKeepsModel = "The model of a running dictation stays loaded"
        case onlineLeavesModels = "A request to an online service leaves the model in memory alone"
        case statusIsTrue = "The state shown is the state in memory"
        case noStrayFiles = "Every file belongs to an installed model or a download that can continue"
        case downloadsContinue = "A download continues with the bytes it already has"
    }
    let rule: Rule
    let detail: String
    var description: String { "\(rule.rawValue): \(detail)" }
}

/// Continuations a step answers later. A waiter leaves on cancellation unless it is stubborn.
final class ModelGate: Sendable {
    private struct Waiter { let id: UUID; let continuation: CheckedContinuation<Bool, any Error> }
    private let state = Mutex<(waiters: [Waiter], cancelled: Set<UUID>)>(([], []))
    var count: Int { state.withLock { $0.waiters.count } }

    func wait(stubborn: Bool) async throws -> Bool {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isCancelled = state.withLock { state in
                    if !stubborn, state.cancelled.contains(id) { return true }
                    state.waiters.append(Waiter(id: id, continuation: continuation))
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            guard !stubborn else { return }
            let waiter = state.withLock { state -> Waiter? in
                state.cancelled.insert(id)
                return state.waiters.firstIndex { $0.id == id }.map { state.waiters.remove(at: $0) }
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Answers the one that waited longest.
    func answer(_ value: Bool) {
        let waiter = state.withLock { $0.waiters.isEmpty ? nil : $0.waiters.removeFirst() }
        waiter?.continuation.resume(returning: value)
    }
}

/// Stands for one copy of a model in memory, with the files it reads.
final class ModelSequenceEngine: Transcriber {
    enum Phase: Equatable { case empty, loading, ready }
    let id: String
    let config: ASRConfig
    private let loads: ModelGate, speech: ModelGate
    private let isStubborn: @Sendable () -> Bool, pause: @Sendable () -> Duration?
    let phase = Mutex(Phase.empty)
    /// The folder this copy was loaded from. Newer files come in a folder of their own.
    let folder = Mutex<Int?>(nil)
    let isTranscribing = Atomic(false)

    init(_ config: ASRConfig, loads: ModelGate, speech: ModelGate, isStubborn: @escaping @Sendable () -> Bool,
         pause: @escaping @Sendable () -> Duration?) {
        id = config.engineID
        (self.config, self.loads, self.speech, self.isStubborn, self.pause) = (config, loads, speech, isStubborn, pause)
    }

    var current: Phase { phase.withLock { $0 } }
    func isReady() async -> Bool {
        if let pause = pause() { try? await Task.sleep(for: pause, tolerance: .zero) }
        return current == .ready
    }

    func prepare() async throws {
        guard current != .ready else { return }
        // Every real engine asks this before it opens a file.
        guard LocalModels.isInstalled(config) else { throw TranscriberError.modelNotDownloaded }
        folder.withLock { $0 = Self.folderNumber(of: config) }
        phase.withLock { $0 = .loading }
        do {
            guard try await loads.wait(stubborn: isStubborn()) else { throw TranscriberError.invalidResponse }
            phase.withLock { $0 = .ready }
        } catch {
            phase.withLock { $0 = .empty }
            throw error
        }
    }

    func unload() async { phase.withLock { $0 = .empty } }

    static func folderNumber(of config: ASRConfig) -> Int? {
        LocalModels.folder(for: config).flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.systemFileNumber] as? Int }
    }

    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        guard current == .ready else { throw TranscriberError.modelNotDownloaded }
        isTranscribing.store(true, ordering: .sequentiallyConsistent)
        defer { isTranscribing.store(false, ordering: .sequentiallyConsistent) }
        _ = try await speech.wait(stubborn: false)
        return Transcript(text: "Please add this line to our notes.", engine: id, latencyMs: 0)
    }
}

/// Stands for an online service, which needs no memory here.
struct ModelSequenceService: Transcriber {
    let id: String, answers: ModelGate
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        _ = try await answers.wait(stubborn: false)
        return Transcript(text: "Please add this line to our notes.", engine: id, latencyMs: 0)
    }
}

/// Every engine the factory made, and whether loads ignore cancellation.
final class ModelSequenceMemory: Sendable {
    let engines = Mutex<[ModelSequenceEngine]>([])
    let isStubborn = Atomic(false)
    /// How long a model takes to say whether it is loaded, as on a busy Mac.
    let pauses = Mutex<[String: Duration]>([:])
}

/// Every pinned file with a few bytes made from its real digest, served without a network.
final class ModelSequenceServer: Sendable {
    let network = Mutex(ModelStep.Network.works)
    /// Files that arrive although the network waits.
    let passing = Mutex<Set<URL>>([])
    private let held = Atomic(0)
    private let restarted = Mutex<[String]>([])
    /// Transfers that wait for the network.
    var waiting: Int { held.load(ordering: .sequentiallyConsistent) }
    /// Files asked for from the start although some of their bytes were on disk.
    func takeRestarts() -> [String] { restarted.withLock { files in defer { files = [] }; return files } }

    static func bytes(of digest: String) -> Data { Data((digest + digest).utf8) }

    static func small(_ file: ModelDownloadTransfer.File) -> ModelDownloadTransfer.File {
        let data = bytes(of: file.sha256)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        // The digest of the real file names the bytes to send.
        let url = file.url.appending(queryItems: [URLQueryItem(name: "digest", value: file.sha256)])
        return .init(url: url, destination: file.destination, size: Int64(data.count), sha256: digest)
    }

    func fetch(_ request: URLRequest, _ receiver: ModelDownloadTransfer.Receiver) async throws {
        guard let url = request.url, let digest = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value else {
            throw URLError(.badURL)
        }
        let data = Self.bytes(of: digest)
        let range = request.value(forHTTPHeaderField: "Range")
        let pinned = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if range == nil, PartialFile.savedBytes(of: pinned, size: Int64(data.count), in: LocalModels.partialsFolder) > 0 {
            restarted.withLock { $0.append(url.lastPathComponent) }
        }
        held.add(1, ordering: .sequentiallyConsistent)
        defer { held.subtract(1, ordering: .sequentiallyConsistent) }
        while network.withLock({ $0 }) == .waits, !passing.withLock({ $0.contains(url) }) { try await Task.sleep(for: .microseconds(200), tolerance: .zero) }
        let network = network.withLock { $0 }
        if network == .offline { throw URLError(.notConnectedToInternet) }
        let start = range.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) } ?? 0
        let rest = data.dropFirst(start)
        var headers = ["Content-Length": String(rest.count)]
        if start > 0 { headers["Content-Range"] = "bytes \(start)-\(data.count - 1)/\(data.count)" }
        guard let response = HTTPURLResponse(url: url, statusCode: start > 0 ? 206 : 200, httpVersion: nil, headerFields: headers) else {
            throw URLError(.badURL)
        }
        try receiver.begin(response)
        guard network == .drops else { return try receiver.append(Data(rest)) }
        // Something new arrives each time, but the file never ends.
        if rest.count > 8 { try receiver.append(Data(rest.prefix(8))) }
        throw URLError(.networkConnectionLost)
    }
}

/// A clock that moves only when a step says so.
final class ModelSequenceClock: Sendable {
    private struct Sleeper { let id: UUID; let deadline: Double; let continuation: CheckedContinuation<Void, any Error> }
    private let state = Mutex<(now: Double, sleepers: [Sleeper], cancelled: Set<UUID>)>((0, [], []))
    private let origin = Date()
    var date: Date { origin.addingTimeInterval(state.withLock { $0.now }) }
    var seconds: Double { state.withLock { $0.now } }

    func sleep(_ seconds: Double) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let isCancelled = state.withLock { state in
                    if state.cancelled.contains(id) { return true }
                    state.sleepers.append(Sleeper(id: id, deadline: state.now + seconds, continuation: continuation))
                    return false
                }
                if isCancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = state.withLock { state -> Sleeper? in
                state.cancelled.insert(id)
                return state.sleepers.firstIndex { $0.id == id }.map { state.sleepers.remove(at: $0) }
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(_ seconds: Double) {
        let due = state.withLock { state -> [Sleeper] in
            state.now += seconds
            let due = state.sleepers.filter { $0.deadline <= state.now }
            state.sleepers.removeAll { $0.deadline <= state.now }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }
}

/// The app's own settings, profiles, downloads, model files and engine factory, over a
/// disposable models folder, tiny files and fake engines.
@MainActor
final class ModelSequenceWorld {
    typealias Model = ModelStep.Model
    enum Situation: String, CaseIterable {
        case downloadFinished, downloadFailed, downloadCancelled, downloadContinued, twoDownloads
        case switchedByDownload, newerChoiceKept, earlierDownloadFirst, loadStopping, chosenWhileStopping, loadTimedOut
        case deleted, deletedFromMemory, deletionRefused, dictated, transcribedWithAnother, dictatedBesideOnline
        case finishedWhileBusy, unloadedIdle, unloadedUnderPressure, reset, relaunchedUnfinished
        case updated, updateStopped, updateWaited
    }

    private static let entries: [Model: ModelEntry] = {
        let ids: [Model: String] = [.qwen: "qwen3:1.7b", .cohere: "cohere", .parakeet: "sherpa:parakeet"]
        return Dictionary(uniqueKeysWithValues: Model.allCases.map { model in
            let entry = ModelCatalogue.entries.first { entry in
                if let id = ids[model] { return entry.id == id }
                let config = entry.config(from: ASRConfig())
                return config.kind == .whisperKit && config.whisperModel == (model == .whisper ? "large-v3" : "large-v3-v20240930_626MB")
            }
            return (model, entry!)
        })
    }()

    let root = TestScratch.directory.appendingPathComponent("model-sequence-\(UUID().uuidString)", isDirectory: true)
    let server = ModelSequenceServer(), clock = ModelSequenceClock()
    let loads = ModelGate(), speech = ModelGate(), online = ModelGate()
    private(set) var reached: Set<Situation> = []
    /// How often each kind of step did something.
    private(set) var acted: [String: Int] = [:]
    private let memory = ModelSequenceMemory()
    private var isolated: IsolatedContainer!
    private var container: AppContainer { isolated.container }
    private var previousRoot: String?

    /// What each rule compares with.
    private var installed: Set<Model> = []
    private var choice: Model?
    /// The download asked for last, for as long as nothing was chosen after it. Only this one may
    /// replace `choice`, whichever of several ends first (AD-347).
    private var awaited: Model?
    /// Downloads that were asked for in Models and have not arrived.
    private var asked: Set<Model> = []
    /// Deleted since their last download.
    private var removed: Set<Model> = []
    /// Parakeet's older files are installed.
    private var hasOlder = false
    private var work: Task<Void, Never>?
    private var workModel: Model?
    private var workIsDictation = false
    private var workIsPrepared = false
    private var downloadsTogether = false
    private var background: [Task<Void, Never>] = []

    init() {
        previousRoot = ProcessInfo.processInfo.environment["GLYVOX_E2E_MODEL_ROOT"]
        setenv("GLYVOX_E2E_MODEL_ROOT", root.path, 1)
        PinnedHubArtifact.testFile.withLock { $0 = { ModelSequenceServer.small($0) } }
        open(choosing: Self.entries[.qwen]!.config(from: ASRConfig(language: "en")))
        choice = .qwen
    }

    private func makeDownloader() -> ModelDownloader {
        let server = server, clock = clock
        // Dropped connections are tried again at once; only the limit on a silent server waits.
        let answerSeconds = 1_000.0
        return ModelDownloader { partials in
            .init(partials: partials, fetch: { try await server.fetch($0, $1) }, responseSeconds: answerSeconds,
                  sleep: { if $0 == answerSeconds { try await clock.sleep(.infinity) } }, freeSpace: { _ in nil })
        }
    }

    private func open(choosing config: ASRConfig) {
        let clock = clock, loads = loads, speech = speech, online = online, memory = memory
        let downloader = makeDownloader()
        let store = ModelDownloadStore(download: { try await downloader.download($0, progress: $1) },
                                       downloadBackup: { try await downloader.download($0, fromBackup: true, progress: $1) },
                                       downloadNewer: { try await downloader.downloadNewerFiles($0, exchange: $1, progress: $2) },
                                       now: { clock.seconds }, sleep: { _ in try await clock.sleep(.infinity) })
        isolated = IsolatedContainer(downloads: store, modelDownloader: downloader) { status in
            EngineFactory(status: status, credentialReader: { _ in nil }, transcriberBuilder: { config in
                guard config.kind.isLocal else { return ModelSequenceService(id: config.engineID, answers: online) }
                let engine = ModelSequenceEngine(config, loads: loads, speech: speech,
                                                 isStubborn: { memory.isStubborn.load(ordering: .sequentiallyConsistent) },
                                                 pause: { memory.pauses.withLock { $0[config.engineID] } })
                memory.engines.withLock { $0.append(engine) }
                return engine
            }, now: { clock.date }, sleep: { try await clock.sleep($0) })
        }
        container.settings.asr = config
        container.models.start()
    }

    /// The factory asks a model whether it is loaded before it says that it loads. Nothing shows
    /// in that time, so a wait that only looks for changes ends too early (AD-348).
    func delay(_ model: Model, by pause: Duration) {
        memory.pauses.withLock { $0[config(model).engineID] = pause }
    }

    func close() {
        server.network.withLock { $0 = .offline }
        container.downloads.cancelAll()
        work?.cancel()
        for _ in 0..<(loads.count + speech.count + online.count) { loads.answer(false); speech.answer(false); online.answer(false) }
        clock.advance(1_000_000)
        isolated.tearDown()
        PinnedHubArtifact.testFile.withLock { $0 = nil }
        if let previousRoot { setenv("GLYVOX_E2E_MODEL_ROOT", previousRoot, 1) } else { unsetenv("GLYVOX_E2E_MODEL_ROOT") }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Reading the app

    private func config(_ model: Model) -> ASRConfig { Self.entries[model]!.config(from: container.settings.asr) }
    private func model(of config: ASRConfig) -> Model? { Model.allCases.first { self.config($0).engineID == config.engineID } }
    private func job(_ model: Model) -> ModelDownloadStore.Job? { container.downloads.jobs[config(model).engineID] }
    private func isInstalled(_ model: Model) -> Bool { LocalModels.isInstalled(config(model)) }
    private func state(_ model: Model) -> EngineLoadState { container.engineStatus.state(for: config(model).engineID) }
    private var speechModel: Model? { model(of: container.speechConfig) }
    private var isBusy: Bool { container.pipeline.isBusy }
    private var running: Int { container.downloads.jobs.values.count { $0.progress != nil } }
    private var live: [ModelSequenceEngine] { memory.engines.withLock { $0.filter { $0.current != .empty } } }

    // MARK: - Steps

    func run(_ step: ModelStep) async throws {
        try await act(step)
        try await settle()
        try check()
    }

    /// Counts a step only when something was there for it to act on.
    private func act(_ step: ModelStep) async throws {
        switch step {
        case .choose(let model):
            guard isInstalled(model) else { return }
            choose(model)
        case .bindProfile(let model):
            var profile = container.profiles.activeProfile
            if let model, !isInstalled(model) { return }
            profile.speechModel = model.map { ProfileSpeechModel(config: config($0)) }
            container.profiles.update(profile)
        case .switchProfile:
            let others = container.profiles.profiles.filter { $0.id != container.profiles.activeProfile.id }
            container.profiles.setActive(others[0].id)
        case .download(let model):
            guard !isInstalled(model), job(model)?.progress == nil else { return }
            askFor(model)
        case .downloadChosen:
            guard let model = speechModel, !isInstalled(model), job(model)?.progress == nil else { return }
            noteDownload(model)
            // Asking for the default model again keeps it. A profile's own model says nothing about it.
            if !bindsSpeech { awaited = nil }
            container.downloadSpeechModel()
        case .cancel(let model):
            guard job(model)?.progress != nil else { return }
            reached.insert(.downloadCancelled)
            container.downloads.cancel(config(model))
        case .delete(let model):
            guard try await delete(model) else { return }
        case .network(let network): server.network.withLock { $0 = network }
        case .arrive(let model):
            guard job(model)?.progress != nil, server.network.withLock({ $0 }) == .waits else { return }
            let files = Set(try ModelDownloader.files(for: config(model)).map(\.url))
            server.passing.withLock { $0 = files }
            defer { server.passing.withLock { $0 = [] } }
            try await settle()
        case .load: container.models.loadSpeechModel()
        case .unload: container.models.unloadSpeechModels()
        case .loadFromCommand(let model):
            guard isInstalled(model), !container.models.dictationBusy else { return }
            let factory = container.factory, config = config(model)
            background.append(Task { try? await factory.prepare(config) })
        case .loadAnswers(let works):
            guard loads.count > 0 else { return }
            loads.answer(works)
        case .stubborn(let on): memory.isStubborn.store(on, ordering: .sequentiallyConsistent)
        case .dictate:
            guard let model = speechModel, !isBusy, isInstalled(model) else { return }
            start(model, dictation: true)
        case .transcribe(let model):
            guard !isBusy, isInstalled(model) else { return }
            start(model, dictation: false)
        case .speechAnswers:
            guard speech.count > 0 else { return }
            speech.answer(true)
        case .askOnline:
            // One section at a time, as in the queue.
            guard online.count == 0 else { return }
            let before = live.map(\.id), factory = container.factory
            background.append(Task {
                _ = try? await factory.transcribe([0.1, 0.2, 0.1], hints: TranscriptionHints(language: "en"), config: ASRConfig(kind: .groq, language: "en"))
            })
            let started = ContinuousClock.now
            while online.count == 0 {
                try require(ContinuousClock.now - started < .seconds(20), .workEnds, "The online request waits for the models: \(snapshot)")
                try await Task.sleep(for: .microseconds(200), tolerance: .zero)
            }
            try require(live.map(\.id) == before, .onlineLeavesModels, "\(before) became \(live.map(\.id))")
        case .onlineAnswers:
            guard online.count > 0 else { return }
            let before = live.map(\.id)
            online.answer(true)
            try await settle()
            try require(live.map(\.id) == before, .onlineLeavesModels, "\(before) became \(live.map(\.id))")
        case .wait(let minutes): clock.advance(minutes * 60)
        case .idleCheck:
            // The app's watch runs beside everything else, so a step never waits for it.
            let before = live.count, factory = container.factory
            background.append(Task { await factory.unloadIdle() })
            try await settle()
            if live.count < before { reached.insert(.unloadedIdle) }
        case .memoryPressure:
            let before = live.count
            // Models used within 15 seconds stay; the busy check comes first, as in the app.
            let models = container.models
            background.append(Task { _ = await models.respondToMemoryPressure(.critical) })
            try await settle()
            if live.count < before { reached.insert(.unloadedUnderPressure) }
        case .resetData:
            guard !container.downloads.isBusy, !isBusy else { return }
            try await reset()
        case .relaunch: try await relaunch()
        case .installOlder:
            guard try installOlder() else { return }
            // An earlier version left these files, before this copy opened. One that has already
            // looked for them and said so opens again, since nothing outside the app adds a model.
            if case .failed = state(.parakeet) { try await relaunch() }
        case .update:
            guard isOlder, job(.parakeet)?.progress == nil else { return }
            noteDownload(.parakeet)
            container.downloadNewerFiles(of: config(.parakeet), checkingEvery: .milliseconds(1))
        }
        acted[step.name, default: 0] += 1
    }

    private var isOlder: Bool { ModelFileUpdate(of: config(.parakeet)) != nil }

    /// Only where nothing of the model is on disk, as before its files changed.
    private func installOlder() throws -> Bool {
        let config = config(.parakeet), folder = LocalModels.folder(for: config)!
        guard job(.parakeet)?.progress == nil, !FileManager.default.fileExists(atPath: folder.path),
              ModelDownloader.savedFraction(of: config) == nil else { return false }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in try ModelDownloader.files(for: config) { try Self.olderBytes.write(to: file.destination) }
        // Its size alone tells the older encoder. Nothing is written, so it takes no space.
        let encoder = try FileHandle(forWritingTo: folder.appendingPathComponent("encoder.int8.onnx"))
        try encoder.truncate(atOffset: 652_184_281)
        try encoder.close()
        removed.remove(.parakeet)
        return true
    }

    private static let olderBytes = Data("older".utf8)

    private func olderFilesAreWhole() throws -> Bool {
        try ModelDownloader.files(for: config(.parakeet)).allSatisfy { file in
            file.name == "encoder.int8.onnx" || (try? Data(contentsOf: file.destination)) == Self.olderBytes
        }
    }

    private func choose(_ model: Model) {
        // Models and the command line offer only installed models.
        guard isInstalled(model) else { return }
        if container.engineStatus.hasPendingLoad(for: config(model).engineID), speechModel != model { reached.insert(.chosenWhileStopping) }
        container.settings.chooseSpeech(config(model))
        (choice, awaited) = (model, nil)
    }

    private var bindsSpeech: Bool { container.profiles.activeProfile.speechModel != nil }

    /// The download button in Models. While the active profile brings its own model it chooses nothing.
    private func askFor(_ model: Model) {
        noteDownload(model)
        asked.insert(model)
        if !bindsSpeech { awaited = model }
        container.downloadAndUse(Self.entries[model]!)
    }

    private func noteDownload(_ model: Model) {
        removed.remove(model)
        if container.downloads.isBusy { reached.insert(.twoDownloads); downloadsTogether = true }
        if ModelDownloader.savedFraction(of: config(model)) != nil { reached.insert(.downloadContinued) }
    }

    @discardableResult
    private func delete(_ model: Model) async throws -> Bool {
        let config = config(model), wasLoaded = state(model) == .ready
        let hadFiles = isInstalled(model) || ModelDownloader.savedFraction(of: config) != nil
        // The rules decide again what must have stayed.
        let isNeeded = isInstalled(model) && (model == choice || container.speechConfig.engineID == config.engineID)
        do {
            let container = container
            try await finishing("Deleting \(model)") { try await container.deleteSpeechModel(config) }
        } catch is SpeechModelDeletionBlock {
            reached.insert(.deletionRefused)
            return false
        }
        if isNeeded { throw ModelViolation(rule: .filesInUseStay, detail: "\(model) was deleted although dictation uses it") }
        installed.remove(model)
        removed.insert(model)
        if hadFiles { reached.insert(wasLoaded ? .deletedFromMemory : .deleted) }
        if state(model) == .ready { throw ModelViolation(rule: .filesInUseStay, detail: "\(model) was deleted and is still in memory") }
        if let folder = LocalModels.folder(for: config), FileManager.default.fileExists(atPath: folder.path) {
            throw ModelViolation(rule: .noStrayFiles, detail: "\(model) left its folder")
        }
        return hadFiles
    }

    /// Dictation and Transcribe as the pipeline runs them: work is busy from the first check to
    /// the end, and only a dictation pins its model.
    private func start(_ model: Model, dictation: Bool) {
        guard !isBusy, isInstalled(model) else { return }
        let container = container, factory = container.factory, config = config(model)
        container.pipeline.isProcessingMedia = true
        container.models.setDictationBusy(true)
        (workModel, workIsDictation, workIsPrepared) = (model, dictation, false)
        if !dictation, model != speechModel { reached.insert(.transcribedWithAnother) }
        work = Task { [weak self] in
            let pin = dictation ? await factory.pinForSession(config.engineID, recordingSeconds: 600) : nil
            do {
                try await factory.prepare(config)
                self?.workIsPrepared = true
                _ = try await factory.transcribe([0.1, 0.2, 0.1], hints: TranscriptionHints(language: "en"), config: config)
                if dictation { self?.reached.insert(.dictated) }
                if dictation, (self?.online.count ?? 0) > 0 { self?.reached.insert(.dictatedBesideOnline) }
            } catch {}
            if let pin { await factory.releaseSessionPin(pin) }
            self?.endWork()
            container.pipeline.isProcessingMedia = false
            container.models.setDictationBusy(false)
        }
    }

    private func endWork() { (work, workModel, workIsPrepared) = (nil, nil, false) }

    /// Remove everything: nothing may start or be loaded while the folder goes.
    private func reset() async throws {
        guard !container.downloads.isBusy, !isBusy else { return }
        let models = container.models, factory = container.factory, commands = background
        let opened = memory.engines.withLock { $0.count }
        background = []
        try await finishing("A reset") {
            // A reset ends these first, before it closes the list of copies.
            await factory.endOnlineRequests()
            try await models.prepareForDataReset()
            for command in commands { await command.value }
        }
        // Whatever waited for a stopped load ends with it (AD-480).
        if let engine = memory.engines.withLock({ $0.dropFirst(opened).first }) {
            throw ModelViolation(rule: .filesInUseStay, detail: "\(engine.id) was opened again during a reset")
        }
        if let engine = live.first { throw ModelViolation(rule: .filesInUseStay, detail: "\(engine.id) is in memory during a reset") }
        try? FileManager.default.removeItem(at: root)
        installed = []
        reached.insert(.reset)
        reopen()
    }

    private func relaunch() async throws {
        if container.downloads.isBusy { reached.insert(.relaunchedUnfinished) }
        container.downloads.cancelAll()
        work?.cancel()
        // No command outlives the app that answers it.
        let commands = background
        background = []
        for command in commands { command.cancel() }
        let models = container.models, factory = container.factory, running = work
        // Quitting frees the same things, but also tells every CLI tool of this process to stop.
        let downloads = container.downloads
        try await finishing("Quitting") {
            await factory.endOnlineRequests()
            await running?.value
            for command in commands { await command.value }
            try await models.prepareForDataReset()
            while downloads.isBusy { try await Task.sleep(for: .microseconds(200), tolerance: .zero) }
        }
        if let engine = live.first { throw ModelViolation(rule: .oneModel, detail: "\(engine.id) is in memory after quitting") }
        reopen()
        ModelDownloader.removeStalePartials()
    }

    private func reopen() {
        let config = container.settings.asr
        isolated.tearDown()
        memory.engines.withLock { $0 = [] }
        endWork()
        (awaited, asked) = (nil, [])
        // The new copy starts with the default profile; its model choice is what was saved.
        open(choosing: config)
    }

    /// Runs something the app waits for. Loads in its way fail, and it may never take forever.
    private func finishing(_ name: String, _ work: @escaping @MainActor () async throws -> Void) async throws {
        var result: Result<Void, any Error>?
        let task = Task { @MainActor in
            do { try await work(); result = .success(()) } catch { result = .failure(error) }
        }
        let started = ContinuousClock.now
        while result == nil {
            if ContinuousClock.now - started > .milliseconds(20) { loads.answer(false) }
            if ContinuousClock.now - started > .seconds(20) {
                task.cancel()
                throw ModelViolation(rule: .workEnds, detail: "\(name) never ends: \(snapshot)")
            }
            try await Task.sleep(for: .microseconds(200), tolerance: .zero)
        }
        try result?.get()
    }

    /// Asks for a model that is already there, as a page or command with an old view of the disk would.
    /// Checking gigabytes again takes seconds, so the cancellation arrives before that ends.
    func cancelASecondDownload(_ model: Model) async throws {
        let config = config(model), downloader = makeDownloader()
        let second = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await downloader.download(config) { _ in }
        }
        _ = await second.result
        try await settle()
        try check()
    }

    /// The command line downloads the speaker model without a job. A reset that did not know would
    /// delete the folder and let the download write into it again.
    func assertResetWaitsForTheSpeakerModel() async throws {
        // As in the app, models lie in the data folder a reset empties.
        setenv("GLYVOX_E2E_MODEL_ROOT", container.dataDirectory.appendingPathComponent("Models").path, 1)
        container.settings.asr = ASRConfig(kind: .openAI, model: "gpt-transcribe", language: "en")
        container.settings.llm = LLMConfig(kind: .none)
        server.network.withLock { $0 = .waits }
        let downloader = container.modelDownloader, folder = LocalSpeakerDiarizer.folder
        let download = Task { try await downloader.downloadSpeakerModel { _ in } }
        try await finishing("Starting the download") { [server] in
            while server.waiting == 0 { try await Task.sleep(for: .microseconds(200), tolerance: .zero) }
        }

        await container.performCleanup(.reset)
        XCTAssertEqual(container.cleanup.error, CleanupError.busy.localizedDescription)
        XCTAssertNil(container.cleanup.pendingScope, "A refused reset deletes nothing and leaves nothing to finish")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))

        server.network.withLock { $0 = .works }
        try await download.value
        XCTAssertTrue(LocalSpeakerDiarizer.isInstalled)
        await container.performCleanup(.reset)
        XCTAssertNil(container.cleanup.error)
        XCTAssertEqual(container.cleanup.finishedScope, .reset)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func assertRealEngineRefusesUnfinishedFiles(_ model: Model, file: StaticString = #filePath, line: UInt = #line) async throws {
        let config = config(model)
        let marker = try XCTUnwrap(LocalModels.folder(for: config)).appendingPathComponent(LocalModels.incompleteMarker)
        try Data().write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        let engine = await EngineFactory(status: EngineStatus(), credentialReader: { _ in nil }).transcriber(for: config)
        do {
            try await engine.prepare()
            XCTFail("\(model) loaded unfinished files", file: file, line: line)
        } catch TranscriberError.modelNotDownloaded {} catch {
            XCTFail("\(model) opened unfinished files: \(error)", file: file, line: line)
        }
    }

    // MARK: - Waiting

    /// Everything that can go on by itself has: a transfer waits for the network, a load or a
    /// decode for its answer.
    private var isSettled: Bool {
        // Newer files that have arrived wait until nothing needs the older ones.
        let complete = container.downloads.jobs.values.count { $0.progress?.phase == .waiting }
        let isNeeded = isBusy || container.engineStatus.hasPendingLoad(for: config(.parakeet).engineID)
            || Model.allCases.contains { state($0) == .loading }
        if complete > 0, !isNeeded { return false }
        if running > complete, server.waiting != running - complete || server.network.withLock({ $0 }) != .waits { return false }
        let isLoading = Model.allCases.contains { container.engineStatus.hasPendingLoad(for: config($0).engineID) }
        if isLoading, loads.count == 0 { return false }
        // The state changes first, and the engine reads its files before it waits for an answer.
        // A state that nothing loads therefore ends as work that never ends.
        let loading = live.filter { $0.current == .loading }
        if loading.count != loads.count { return false }
        let hasUnstarted = Model.allCases.contains { model in
            state(model) == .loading && !loading.contains { $0.id == config(model).engineID }
        }
        if hasUnstarted { return false }
        return work == nil || loads.count > 0 || speech.count > 0
    }

    private var snapshot: String {
        "\(container.engineStatus.states.sorted { $0.key < $1.key }) \(loads.count) \(speech.count) \(online.count) \(server.waiting) \(container.downloads.jobs.mapValues { "\($0.progress?.receivedBytes ?? -1) \($0.error ?? "")" }.sorted { $0.key < $1.key }) \(live.map(\.current)) \(container.settings.asr.engineID)"
    }

    func settle() async throws {
        let started = ContinuousClock.now
        var quiet = 0, last = ""
        while quiet < 4 {
            await Task.yield()
            try await Task.sleep(for: .microseconds(200), tolerance: .zero)
            // A request that is on its way changes nothing here until its model loads, which takes
            // long on a busy Mac. Only the factory knows of it, whoever asked (AD-348).
            let requests = await container.factory.pendingRequests
            let isHeld = speech.count > 0 || Model.allCases.contains { state($0) == .loading }
            let isOnItsWay = requests.inLease > 0 && !isHeld || requests.waiting > 0 && loads.count == 0
            let now = snapshot
            quiet = isSettled && !isOnItsWay && now == last ? quiet + 1 : 0
            last = now
            if ContinuousClock.now - started > .seconds(20) {
                throw ModelViolation(rule: .workEnds, detail: "Still busy: \(now)")
            }
        }
    }

    // MARK: - What must always hold

    private func require(_ condition: Bool, _ rule: ModelViolation.Rule, _ detail: @autoclosure () -> String) throws {
        if !condition { throw ModelViolation(rule: rule, detail: detail()) }
    }

    private func check() throws {
        let live = live, status = container.engineStatus
        for engine in live {
            try require(LocalModels.isInstalled(engine.config), .filesInUseStay, "\(engine.id) is \(engine.current) without its files")
            try require(engine.folder.withLock { $0 } == ModelSequenceEngine.folderNumber(of: engine.config), .filesInUseStay,
                        "\(engine.id) is \(engine.current), but its files were replaced")
        }
        let resident = live.filter { $0.current == .ready }
        try require(resident.count <= 1, .oneModel, resident.map(\.id).joined(separator: ", "))

        for model in Model.allCases {
            let id = config(model).engineID, job = job(model), state = status.state(for: id)
            let now = isInstalled(model)
            if now {
                let isNew = installed.insert(model).inserted
                // `isInstalled` looks at every file each time; its content is read once.
                if isNew, !(model == .parakeet && isOlder) { try require(hasEveryFile(model), .unfinishedIsNeverUsed, "\(model) counts as installed without all its files") }
                if isNew, job != nil {
                    reached.insert(.downloadFinished)
                    if isBusy { reached.insert(.finishedWhileBusy) }
                }
            } else {
                try require(!installed.contains(model), .installedStays, "\(model) is gone, job \(String(describing: job?.error))")
            }
            if let job, job.progress == nil {
                try require(job.error != nil || now || removed.contains(model), .failuresAreTrue, "\(model) stopped downloading without a reason")
                if job.failure != nil { reached.insert(.downloadFailed) }
            }
            try require((state == .ready) == resident.contains { $0.id == id }, .statusIsTrue, "\(model) shows \(state), in memory \(resident.map(\.id))")
            if state == .loading {
                try require(live.contains { $0.id == id && $0.current == .loading }, .statusIsTrue, "\(model) shows loading, but nothing loads it")
            }
            let isStopping = status.hasPendingLoad(for: id) && state != .loading
            if isStopping { reached.insert(.loadStopping) }
            if case .failed(let reason) = state {
                if reason == TranscriberError.modelLoadTimedOut.localizedDescription { reached.insert(.loadTimedOut) }
                try require(reason != TranscriberError.modelLoadStillStopping.localizedDescription || isStopping,
                            .failuresAreTrue, "\(model) says its load is still stopping, but it stopped")
                try require(!now || isBusy || reason != FailureText.speech(TranscriberError.modelNotDownloaded, isLocal: true),
                            .failuresAreTrue, "\(model) says it is not downloaded, but it is")
            }
        }
        if workIsDictation, workIsPrepared, let workModel {
            try require(state(workModel) == .ready, .dictationKeepsModel, "\(workModel) is \(state(workModel)) during its dictation")
        }
        try checkChoice()
        try checkVersions()
        try checkFiles()
        // Two models can share a file; the second download then writes its own copy from the start.
        let restarts = server.takeRestarts()
        try require(restarts.isEmpty || downloadsTogether, .downloadsContinue, restarts.joined(separator: ", "))
        downloadsTogether = running > 1
    }

    private func checkVersions() throws {
        let job = job(.parakeet), isOlder = isOlder
        if isOlder {
            try require(try olderFilesAreWhole(), .versionsStayApart, "Some of the older files are gone")
            if job?.progress?.phase == .waiting { reached.insert(.updateWaited) }
            if job?.isUpdate == true, job?.error != nil { reached.insert(.updateStopped) }
        } else if isInstalled(.parakeet) {
            try require(hasEveryFile(.parakeet), .versionsStayApart, "The files belong to two versions")
            if hasOlder, !removed.contains(.parakeet), job?.isUpdate == true { reached.insert(.updated) }
        }
        hasOlder = isOlder
        try require(container.downloads.unseenFailures.allSatisfy { container.downloads.jobs[$0]?.isUpdate != true },
                    .failuresAreTrue, "A working model is announced as not downloaded")
    }

    private func checkChoice() throws {
        for model in asked where job(model)?.progress == nil {
            asked.remove(model)
            let arrived = isInstalled(model)
            if model == awaited {
                // Without its files it failed or was cancelled, and no earlier download takes its place.
                awaited = nil
                guard arrived, !bindsSpeech else { continue }
                choice = model
                reached.insert(.switchedByDownload)
            } else if arrived, model != choice {
                reached.insert(.newerChoiceKept)
                if let awaited, job(awaited)?.progress != nil { reached.insert(.earlierDownloadFirst) }
            }
        }
        let current = model(of: container.settings.asr)
        try require(current == choice, .choiceStays,
                    "\(String(describing: choice)) was chosen last, but \(String(describing: current)) is used")
    }

    private func files(under folder: URL) -> [String] {
        (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey])?.allObjects as? [URL] ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
    }

    private func hasEveryFile(_ model: Model) -> Bool {
        guard let files = try? ModelDownloader.files(for: config(model)), !files.isEmpty else { return false }
        return files.allSatisfy { file in
            (try? Data(contentsOf: file.destination)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() == file.sha256 } == true
        }
    }

    private func checkFiles() throws {
        guard !container.downloads.isBusy else { return }
        // Shared files, such as the Whisper tokenizer, belong to every model that needs them.
        let folders = Model.allCases.filter { FileManager.default.fileExists(atPath: LocalModels.folder(for: config($0))!.path) }
        let whisper = folders.contains(.whisper) || folders.contains(.turbo)
        let tokenizer = files(under: LocalModels.whisperTokenizerFolder)
        try require(whisper || tokenizer.isEmpty, .noStrayFiles, "The Whisper tokenizer stayed without a Whisper model")
        let unfinished = folders.filter { !isInstalled($0) }
        // Newer files that stopped on the way continue later, beside the installed ones.
        let known = Set((unfinished + (isOlder ? [.parakeet] : [])).flatMap { (try? ModelDownloader.files(for: config($0))) ?? [] }.map { $0.sha256 + ".partial" })
        let partials = files(under: LocalModels.partialsFolder).map { URL(fileURLWithPath: $0).lastPathComponent }
        for partial in partials {
            try require(known.contains(partial), .noStrayFiles, "\(partial) belongs to no unfinished download")
        }
    }

    // MARK: - The end

    /// The network works, every answer comes and time passes: nothing may stay stuck, and
    /// trying again must work for every model.
    func finish() async throws {
        server.network.withLock { $0 = .works }
        memory.isStubborn.store(false, ordering: .sequentiallyConsistent)
        try await answerEverything()
        try check()
        for model in Model.allCases {
            if let job = job(model), job.progress != nil { throw ModelViolation(rule: .workEnds, detail: "\(model) is still downloading") }
            if state(model) == .loading || container.engineStatus.hasPendingLoad(for: config(model).engineID) {
                throw ModelViolation(rule: .workEnds, detail: "\(model) is still loading")
            }
        }
        if isOlder {
            try await run(.update)
            try await answerEverything()
            try check()
            guard !isOlder else {
                throw ModelViolation(rule: .retryWorks, detail: "The newer files did not arrive: \(job(.parakeet)?.error ?? "no reason")")
            }
        }
        for model in Model.allCases where !isInstalled(model) {
            askFor(model)
            try await answerEverything()
            try check()
            guard isInstalled(model) else {
                throw ModelViolation(rule: .retryWorks, detail: "\(model) did not download: \(job(model)?.error ?? "no reason")")
            }
        }
        for model in Model.allCases {
            container.profiles.update({ var profile = container.profiles.activeProfile; profile.speechModel = nil; return profile }())
            choose(model)
            try await answerEverything()
            container.models.loadSpeechModel()
            try await answerEverything()
            try check()
            guard state(model) == .ready else { throw ModelViolation(rule: .retryWorks, detail: "\(model) did not load: \(state(model))") }
        }
        // Everything but the chosen model can go, and nothing is left behind.
        for model in Model.allCases where model != choice { try await delete(model); try check() }
        try await settle()
        let expected = Set(try ModelDownloader.files(for: config(choice!)).map { $0.destination.standardizedFileURL.resolvingSymlinksInPath().path }
            + files(under: LocalModels.whisperTokenizerFolder))
        let left = Set(files(under: root))
        if left != expected {
            throw ModelViolation(rule: .noStrayFiles, detail: left.symmetricDifference(expected).map { URL(fileURLWithPath: $0).lastPathComponent }.sorted().joined(separator: ", "))
        }
    }

    private func answerEverything() async throws {
        for _ in 0..<40 {
            try await settle()
            guard loads.count + speech.count + online.count > 0 || container.downloads.isBusy else { return }
            loads.answer(true)
            online.answer(true)
            speech.answer(true)
        }
        throw ModelViolation(rule: .workEnds, detail: "Work never ends: \(snapshot)")
    }
}
