import AppKit
import GlyvoxControl
@testable import GlyvoxCore
import Synchronization
import XCTest

/// One thing that happens during guided setup or practice. The description is the Swift that repeats it.
struct SetupStep: Equatable, Sendable, CustomStringConvertible {
    enum Kind: String, CaseIterable, Sendable {
        // The setup window
        case advance, back, jumpBack, setUpLater, closeWindow, openApp, replay, openPage, toggleLogin
        // Speech
        case pickLocal, pickCloud, setLanguage, chooseInModels, downloadInModels, commandModel, commandCloud
        case downloadArrives, downloadFails, sourceOutOfReach, cancelDownload, retryDownload, useAlternative
        // Practice and dictation
        case focusEditor, startDictation, finishDictation, failDictation, cancelDictation, retryRecording
        // The user's own choices, made anywhere
        case menuRefinement, commandRefinement, commandOutput, switchProfile, bindSpeech, sendToCopy
        // The last step
        case useAppleIntelligence, tryTool, toolAnswers, toolFails, cancelTool, turnOffRefinement
        // The Mac
        case grantAccess, revokeAccess, cleanUpHistory, reset, quit, crash, openAtLogin
        // What an earlier version left behind
        case earlierSettings, earlierPracticeCrash
    }
    enum Item: Int, CaseIterable, Sendable { case first, second, third }

    var kind: Kind
    var item = Item.first

    static func step(_ kind: Kind, _ item: Item = .first) -> SetupStep { SetupStep(kind: kind, item: item) }
    var description: String { ".step(.\(kind.rawValue), .\(item))" }
}

struct SetupViolation: Error {
    enum Rule: String {
        case choicesStay = "Refinement, output, profile and speech model stay what the user chose"
        case choicesAreSaved = "What the user chose is what the next launch reads"
        case practiceIsRaw = "Practice delivers raw words, and only while Try It is open"
        case setupIsUsed = "Other dictations use the user's own setup"
        case onlyPracticeCompletes = "Only a delivered dictation completes setup"
        case wordsStay = "No words are lost"
        case oneWindow = "Guided setup or the main window, never both"
        case opensWhenNeeded = "Setup opens at launch while it is unfinished or something new is missing, and only then"
        case saysWhy = "Try It names a language that the chosen model lacks, and Models does after Set Up Later"
        case shortcutsPause = "Shortcuts pause only for key practice and until the chosen model is ready"
        case nothingAfterReset = "Nothing is saved after a reset"
        case stepsEnd = "Every step ends"
    }
    let rule: Rule
    let detail: String
}

/// Everything outside the app that a background task asks.
final class SetupMac: Sendable {
    enum Transfer { case arrives, fails(ModelDownloader.DownloadError) }
    struct State {
        var transfers: [String: Transfer] = [:]
        var words = ""
        var speechFails = false
        /// The engine that heard the last dictation, and what refined it.
        var heardBy: String?
        var refinedBy: LLMProviderKind?
        /// Nil while the subscription tool is still thinking.
        var toolAnswers: Bool?
    }
    struct Refusal: Error {}
    let state = Mutex(State())

    func transfer(_ config: ASRConfig) async throws {
        while true {
            switch state.withLock({ $0.transfers.removeValue(forKey: config.engineID) }) {
            case .arrives: return try Self.install(config)
            case .fails(let error): throw error
            case nil: try await Task.sleep(for: .microseconds(300), tolerance: .zero)
            }
        }
    }

    /// Files that count as an installed model. The large one is sparse and takes no space.
    static func install(_ config: ASRConfig) throws {
        guard let folder = LocalModels.folder(for: config) else { throw Refusal() }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        switch config.kind {
        case .senseVoiceMultilingual, .parakeet:
            let names = config.kind == .parakeet ? ["tokens.txt", "encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx"]
                : ["tokens.txt", "model.int8.onnx"]
            for name in names { try Data("fixture".utf8).write(to: folder.appendingPathComponent(name)) }
        case .transcribeCpp:
            guard let entry = GGUFModelCatalog.model(config.model), let file = LocalModels.ggufFile(for: config.model) else { throw Refusal() }
            FileManager.default.createFile(atPath: file.path, contents: nil)
            let handle = try FileHandle(forWritingTo: file)
            try handle.truncate(atOffset: UInt64(entry.bytes))
            try handle.close()
        default: throw Refusal()
        }
        guard LocalModels.isInstalled(config) else { throw Refusal() }
    }

    struct Speech: Transcriber {
        let id: String
        let mac: SetupMac
        func prepare() async throws {}
        func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
            let (words, fails) = mac.state.withLock { $0.heardBy = id; return ($0.words, $0.speechFails) }
            if fails { throw Refusal() }
            return Transcript(text: words, engine: id, latencyMs: 1)
        }
    }
    struct Refinement: Refiner {
        let kind: LLMProviderKind
        let mac: SetupMac
        var id: String { kind.rawValue }
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            mac.state.withLock { $0.refinedBy = kind }
            return RefineResult(text: request.transcript, engine: id, latencyMs: 1, promptVersion: "fixture")
        }
    }
    /// The tool setup tries before it saves the choice.
    struct Tool: Refiner {
        let id = "tool"
        let mac: SetupMac
        func refine(_ request: RefineRequest) async throws -> RefineResult {
            while true {
                if let answers = mac.state.withLock({ $0.toolAnswers }) {
                    guard answers else { throw Refusal() }
                    return RefineResult(text: request.transcript, engine: id, latencyMs: 1, promptVersion: "fixture")
                }
                try await Task.sleep(for: .microseconds(300), tolerance: .zero)
            }
        }
    }
    /// Unchecked: only the pipeline touches it, on the main actor.
    final class Recorder: AudioRecording, @unchecked Sendable {
        var isRecording = false
        var levelHandler: (@Sendable (Float) -> Void)?
        var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
        func start(microphone: MicrophonePreference) throws { isRecording = true }
        func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.1, count: 48_000) }
        func cancel() { isRecording = false }
    }
}

/// Another app with one text field, and a clipboard of its own.
@MainActor
private final class SetupEditor {
    static let bundleID = "com.example.editor"
    let clipboard = NSPasteboard.withUniqueName()
    private let field = AXUIElementCreateApplication(404)
    private var value = ""
    private(set) var pasted: [String] = []

    var copied: String? { clipboard.string(forType: .string) }

    func inserter() -> TextInserter {
        let inserter = TextInserter(environment: .init(
            frontmostApplication: { .init(processID: 404, bundleID: Self.bundleID) }, application: { .init(processID: $0, bundleID: Self.bundleID) },
            activate: { _ in true }, isTrusted: { true }, applicationFocus: { _ in self.field }, systemFocus: { self.field },
            focusedWindow: { _ in nil }, processID: { _ in 404 },
            readAttribute: { _, attribute in
                switch attribute as String {
                case kAXSelectedTextRangeAttribute:
                    var range = CFRange(location: (self.value as NSString).length, length: 0)
                    return (.success, AXValueCreate(.cfRange, &range))
                case kAXValueAttribute: return (.success, self.value as CFString)
                case kAXRoleAttribute: return (.success, kAXTextAreaRole as CFString)
                default: return (.attributeUnsupported, nil)
                }
            }, enableWebAccessibility: { _ in false },
            postPaste: {
                guard let text = self.copied else { return false }
                self.pasted.append(text)
                self.value += text
                return true
            }, pasteboard: clipboard))
        // The clipboard comes back at once instead of a second later.
        inserter.clock.sleep = { _ in try? await Task.sleep(for: .microseconds(200), tolerance: .zero) }
        return inserter
    }
}

/// The real app container and the buttons of guided setup, with a fake microphone, speech,
/// refinement, downloads, permissions, login item, windows and clipboard.
@MainActor
final class SetupSequenceWorld {
    /// Short situations that a step alone does not show, counted for the report.
    enum Situation: String, CaseIterable {
        case practised = "practice delivered", copiedInstead = "practice editor gone, words copied", leftWhileRecording = "setup left while recording"
        case crashedInPractice = "crash in practice", changedInPractice = "own choice changed in practice"
        case arrivedInSetup = "chosen model arrived in setup", arrivedAfterwards = "model arrived after Set Up Later"
        case arrivedInModels = "model chosen in Models arrived", waitedLonger = "earlier download ended before the one chosen last"
        case overtaken = "model arrived after a newer choice", wrongLanguage = "model arrived for a language it lacks"
        case languageFits = "waiting model used after the language changed"
        case toolSaved = "tool answered and saved", toolOvertaken = "tool answered after a newer choice"
        case refused = "dictation refused", openedForMissing = "setup opened for something missing", resetDone = "reset done", cleanupRefused = "cleanup refused"
    }
    /// Whether launch opens setup by itself.
    private enum Answer: Equatable { case unfinished, unanswered, answered(skippedMissing: Bool) }
    /// What the user chose, kept apart from the code under test.
    private struct Expected {
        var asr = ASRConfig.systemDefault(preferredLanguages: SystemLanguages.preferred)
        var llm = LLMConfig()
        var output = TextOutputDestination.cursor
        var profile = RefinementProfile.cleanID
        var bound: Set<UUID> = [], copying: Set<UUID> = []
        /// Chosen in setup, not arrived yet.
        var pending: ASRConfig?
        /// Chosen in Models, still downloading, and the speech language used then. Never beside `pending`.
        var awaited: (entry: ModelEntry, language: String)?
        var answer = Answer.unfinished
        var isComplete = false
        var opensAtLogin = false
    }
    private struct Running {
        /// Try It was open, and its editor had the caret.
        var practises: Bool, intoEditor: Bool
        var engine: String, refines: LLMProviderKind?, copies: Bool
    }

    private(set) var done: [SetupStep.Kind: Int] = [:]
    private(set) var reached: [Situation: Int] = [:]
    private var container: AppContainer
    private let root: URL
    private var directory: URL
    private let suite = "setup-sequence-\(UUID().uuidString)"
    private let mac = SetupMac(), others = CleanupMac(), app = SetupEditor()
    private let previousModels = ProcessInfo.processInfo.environment["GLYVOX_E2E_MODEL_ROOT"]
    private var flow = OnboardingFlow()
    private var trial = OnboardingRefinementTrial()
    private var trialBegan: (kind: LLMProviderKind, llm: LLMConfig)?
    private var windows: Set<String> = []
    private var hasAccess = false
    private var isFocused = false
    /// What Try It's editor received.
    private var editor: [String] = []
    private var expected = Expected()
    private var running: Running?
    /// A dictation reached its destination during this visit to Try It.
    private var delivered = false
    private var kept = 0, number = 0, launches = 0
    /// The speech setup the window last saw.
    private var seenSpeech: ASRConfig?
    private var isReset = false
    /// Models whose running download began in Models, by engine ID.
    private var fromModels: Set<String> = []

    init() async throws {
        root = TestScratch.directory.appendingPathComponent("glyvox-setup-sequence-\(UUID().uuidString)", isDirectory: true)
        // Nothing below may ever see real data.
        guard root.standardizedFileURL.path.hasPrefix(TestScratch.directory.standardizedFileURL.path + "/"),
              !root.path.contains("Application Support") else { fatalError("The test folder is not disposable") }
        directory = root.appendingPathComponent("launch-0", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        setenv("GLYVOX_E2E_MODEL_ROOT", root.appendingPathComponent("models").path, 1)
        others.state.withLock { $0.loginItem = false }
        let access = Access()
        self.access = access
        container = Self.open(directory, suite: suite, mac: mac, others: others, app: app, access: access)
        try await launched(opensWindow: true)
    }

    @MainActor private final class Access { var isGranted = false }
    private let access: Access

    private static func open(_ directory: URL, suite: String, mac: SetupMac, others: CleanupMac, app: SetupEditor, access: Access) -> AppContainer {
        let container = AppContainer(settings: AppSettings(defaults: TestScratch.defaults(suite)), dataDirectory: directory,
            permissions: SystemPermissions(checkAccessibility: { access.isGranted ? .full : .none },
                                           checkMicrophone: { access.isGranted ? .authorized : .denied },
                                           promptAccessibility: { XCTFail("App tests never prompt for Accessibility") }),
            loginService: .init(isSystem: false, state: { others.state.withLock { $0.loginItem } ? .on : .off },
                                register: { others.state.withLock { $0.loginItem = true } },
                                unregister: { others.state.withLock { $0.loginItem = false } }, openSettings: {}),
            resetActions: others.actions(settings: suite, inMemory: TestScratch.defaults(suite) is MemoryDefaults),
            dictationBoundary: .init(
                recorder: SetupMac.Recorder(), transcriberBuilder: { SetupMac.Speech(id: $0.engineID, mac: mac) },
                recordingPreflight: { asr, _, _, _, inserts in
                    guard !asr.kind.isLocal || LocalModels.isInstalled(asr), !inserts || access.isGranted else { throw SetupMac.Refusal() }
                },
                requestMicrophoneAccess: { true },
                makeFactory: { status in
                    EngineFactory(status: status, credentialReader: { _ in nil }, transcriberBuilder: { SetupMac.Speech(id: $0.engineID, mac: mac) },
                                  refinerBuilder: { $0.kind == .none ? nil : SetupMac.Refinement(kind: $0.kind, mac: mac) })
                },
                downloads: ModelDownloadStore(download: { config, _ in try await mac.transfer(config) },
                                              downloadBackup: { config, _ in try await mac.transfer(config) }),
                inserter: app.inserter()))
        container.controlKeychain = ControlKeychain(state: { _ in .saved }, read: { _ in nil }, write: { _, _ in false })
        container.microphones.useRenderDevices([
            Microphone(id: 100, uid: "fixture-main", name: "Fixture Main", inputChannelCount: 2),
        ], systemDefaultID: 100)
        container.pipeline.mediaPreflight = { _, _, _ in }
        container.pipeline.frontmostBundleID = { SetupEditor.bundleID }
        container.pipeline.applicationName = { _ in nil }
        // Messages and the grace after a release pass at once; the recording limit does not.
        container.pipeline.clock.sleep = { seconds in try? await Task.sleep(for: seconds < 10 ? .milliseconds(1) : .seconds(seconds)) }
        return container
    }

    func close() {
        trial.reset()
        container.downloads.cancelAll()
        container.pipeline.cancel()
        app.clipboard.releaseGlobally()
        if let previousModels { setenv("GLYVOX_E2E_MODEL_ROOT", previousModels, 1) } else { unsetenv("GLYVOX_E2E_MODEL_ROOT") }
        TestScratch.removeDefaults(suite)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Reading the app

    private var settings: AppSettings { container.settings }
    private var progress: OnboardingProgress { settings.onboarding }
    private var pipeline: DictationPipeline { container.pipeline }
    private var defaults: UserDefaults { TestScratch.defaults(suite) }
    private var showsSetup: Bool { windows.contains(WindowID.setup) }
    /// Try It is on screen.
    private var practises: Bool { showsSetup && progress.step == .practice }
    private var showsRefinement: Bool { showsSetup && progress.step == .done }
    /// What `pending` or the default would be after the files on disk.
    private func isReady(_ config: ASRConfig) -> Bool { !config.kind.isLocal || LocalModels.isInstalled(config) }
    private func understands(_ config: ASRConfig) -> Bool { (try? SpeechLanguagePolicy.resolve(config)) != nil }

    var state: String {
        "step \(progress.step), presented \(progress.isPresented), windows \(windows.sorted()), chose \(expected.asr.engineID) “\(expected.asr.language)”, "
            + "waiting for \(expected.pending?.engineID ?? expected.awaited?.entry.id ?? "nothing"), saved choice \(progress.chosenSpeech?.engineID ?? "none"), "
            + "uses \(settings.asr.engineID) “\(settings.asr.language)”, \(settings.llm.kind), \(settings.outputDestination), "
            + "dictation \(pipeline.state), kept \(pipeline.pendingRecordings.count), said “\(pipeline.lastIssue ?? "nothing")”"
    }
    private func fail(_ rule: SetupViolation.Rule, _ detail: String) -> SetupViolation { .init(rule: rule, detail: detail + "\n  " + state) }
    private func reach(_ situation: Situation) { reached[situation, default: 0] += 1 }

    private static let nano = GGUFModelCatalog.model("cohere-transcribe-2.0-nano")?.config
    private static func local(_ item: SetupStep.Item) -> ModelEntry? {
        switch item {
        case .first: ModelCatalogue.entries.first { entry in nano.map(entry.isSelected) == true }
        case .second: ModelCatalogue.entries.first { $0.id == "sherpa:parakeet" }
        case .third: ModelCatalogue.entries.first { $0.id == "sherpa:senseVoiceMultilingual" }
        }
    }
    private static func cloud(_ item: SetupStep.Item) -> (kind: ASRProviderKind, model: String) {
        let kind: ASRProviderKind = switch item { case .first: .openAI; case .second: .deepgram; case .third: .elevenLabs }
        return (kind, SpeechModelInfo.models(for: kind).first?.id ?? "")
    }
    private static func refinement(_ item: SetupStep.Item) -> LLMProviderKind {
        switch item { case .first: .claudeCode; case .second: .appleIntelligence; case .third: .none }
    }
    private static func language(_ item: SetupStep.Item) -> String {
        switch item { case .first: "en"; case .second: "ja"; case .third: "" }
    }

    // MARK: - Steps

    func run(_ step: SetupStep) async throws {
        if try await perform(step) { done[step.kind, default: 0] += 1 }
        try await follow()
        try check()
    }

    /// What was still going on ends, and the next launch reads the same choices.
    func finish() async throws {
        if running != nil {
            try pipeline.cancelFromAutomation()
            running = nil
            try await settle()
        }
        try await relaunch(quits: true, opensWindow: true)
        try await follow()
        try check()
    }

    private func perform(_ step: SetupStep) async throws -> Bool {
        // After a reset only quitting is left. Nothing opens Glyvox at login then: that went too.
        if isReset, ![.quit, .crash].contains(step.kind) { return false }
        let busy = pipeline.isBusy
        switch step.kind {
        // MARK: The setup window
        case .advance:
            guard showsSetup, !busy else { return false }
            if practises, flow.canContinue(in: container) != delivered {
                throw fail(.onlyPracticeCompletes, "Continue is \(delivered ? "off after" : "on without") a delivered dictation")
            }
            guard flow.canContinue(in: container) else { return false }
            switch progress.step {
            case .speech:
                wait(for: flow.speech.config)
                flow.advance()
                applyPending()
            case .practice:
                flow.advance()
                expected.isComplete = true
                expected.answer = .answered(skippedMissing: false)
            case .done:
                let opensAtLogin = flow.opensAtLogin
                flow.advance()
                expected.pending = nil
                expected.opensAtLogin = opensAtLogin ?? expected.opensAtLogin
            default: flow.advance()
            }
        case .back:
            guard showsSetup, !busy, progress.step != .done, let previous = progress.step.previous else { return false }
            flow.changeStep(previous)
        case .jumpBack:
            let steps = OnboardingProgress.Step.allCases
            guard showsSetup, !busy, progress.step != .done, progress.step.index > step.item.rawValue else { return false }
            flow.changeStep(steps[step.item.rawValue])
        case .setUpLater:
            guard showsSetup, !busy, progress.step != .done else { return false }
            try putOff { container.putOffSetup() }
        case .closeWindow:
            guard let window = windows.first else { return false }
            if window == WindowID.setup, running != nil { reach(.leftWhileRecording) }
            closed(window)
        case .openApp:
            showWindow()
        case .replay:
            guard !busy, windows.contains(WindowID.main), !progress.isPresented else { return false }
            if progress.step == .done { expected.pending = nil }
            progress.present()
            delivered = false
            showWindow()
        case .openPage:
            let wasShown = progress.isPresented
            if wasShown, running != nil { reach(.leftWhileRecording) }
            if wasShown { try putOff { container.selectPage(.models) } } else { container.selectPage(.models) }
            showWindow()
        case .toggleLogin:
            guard showsRefinement else { return false }
            flow.opensAtLogin?.toggle()

        // MARK: Speech
        case .pickLocal:
            guard showsSetup, progress.step == .speech, let entry = Self.local(step.item) else { return false }
            flow.speech.useCloud = false
            flow.speech.localChoice = entry.id
            flow.speech.refreshInstalled()
        case .pickCloud:
            guard showsSetup, progress.step == .speech else { return false }
            let cloud = Self.cloud(step.item)
            flow.speech.useCloud = true
            flow.speech.cloudChoice = cloud.kind
            flow.speech.cloudModel = cloud.model
        case .setLanguage:
            let language = Self.language(step.item)
            guard settings.asr.language != language else { return false }
            settings.asr.language = language
            expected.asr.language = language
            noteOwnChoice()
        case .chooseInModels:
            guard windows.contains(WindowID.main) else { return false }
            var config = settings.asr
            if step.item == .third {
                config.select(Self.cloud(.first).kind)
                config.selectModel(Self.cloud(.first).model)
            } else {
                guard let entry = Self.local(step.item), LocalModels.isInstalled(entry.config(from: config)) else { return false }
                entry.select(&config)
            }
            // Choosing the model in use keeps it, whatever is on its way.
            settings.chooseSpeech(config)
            choose(config)
        case .downloadInModels:
            guard windows.contains(WindowID.main), let entry = Self.local(step.item) else { return false }
            let config = entry.config(from: settings.asr)
            guard !LocalModels.isInstalled(config), container.downloads.jobs[config.engineID]?.progress == nil else { return false }
            // A profile with its own model keeps it: then this is only a download.
            if !bindsSpeech {
                expected.pending = nil
                expected.awaited = (entry: entry, language: expected.asr.language)
            }
            fromModels.insert(config.engineID)
            container.downloadAndUse(entry)
        case .commandModel:
            guard let entry = Self.local(step.item), !entry.isSelected(settings.asr) else { return false }
            guard try await command("models use", ["model": .string(entry.id)]) else { return false }
            choose(entry.config(from: expected.asr))
        case .commandCloud:
            var config = expected.asr
            config.select(Self.cloud(step.item).kind)
            config.selectModel(Self.cloud(step.item).model)
            guard config.engineID != expected.asr.engineID, let id = SpeechModelResolver.chosenID(of: config),
                  try await command("models use", ["model": .string(id)]) else { return false }
            choose(config)
        case .downloadArrives:
            guard let config = transfer(step.item) else { return false }
            let isWanted = expected.pending?.engineID == config.engineID
            let isAwaited = expected.awaited?.entry.config(from: config).engineID == config.engineID
            if isAwaited {
                reach(.arrivedInModels)
            } else if !isWanted {
                reach(progress.isPresented || fromModels.contains(config.engineID) ? .overtaken : .arrivedAfterwards)
                if isDownloading(expected.awaited?.entry.config(from: config) ?? expected.pending) { reach(.waitedLonger) }
            }
            mac.state.withLock { $0.transfers[config.engineID] = .arrives }
            try await transferred(config)
            if isAwaited { useAwaited() }
            if progress.isPresented, isWanted, let pending = expected.pending {
                reach(understands(pending.speaking(like: expected.asr)) ? .arrivedInSetup : .wrongLanguage)
            }
            applyPending()
        case .downloadFails, .sourceOutOfReach:
            guard let config = transfer(step.kind == .downloadFails ? step.item : .first) else { return false }
            let failure: ModelDownloader.DownloadError = switch step.item { case .first: .busy; case .second: .checksumMismatch; case .third: .offline }
            let error = step.kind == .sourceOutOfReach ? .unreachable : failure
            mac.state.withLock { $0.transfers[config.engineID] = .fails(error) }
            try await transferred(config)
            stopAwaiting(config)
        case .cancelDownload:
            guard let config = transfer(step.item) else { return false }
            container.downloads.cancel(config)
            try await transferred(config)
            stopAwaiting(config)
        case .retryDownload:
            // Try It speaks of the model that will be used, the steps before it of the one chosen in setup.
            let inPractice = progress.step == .practice
            guard showsSetup, inPractice || [.permissions, .shortcut].contains(progress.step), inPractice || !flow.speech.useCloud else { return false }
            let wanted = inPractice ? container.onboardingSpeech : flow.speech.localConfig
            guard wanted.kind.isLocal, !LocalModels.isInstalled(wanted), understands(wanted),
                  let job = container.downloads.jobs[wanted.engineID], job.progress == nil, job.canRetry else { return false }
            wait(for: wanted)
            if inPractice { container.downloadInSetup(wanted) } else { flow.startDownload() }
        case .useAlternative:
            guard showsSetup, progress.step == .speech, !flow.speech.useCloud,
                  let offer = ModelDownloadAlternative.offer(insteadOf: flow.speech.localConfig, in: container.downloads, systemLanguage: "en") else { return false }
            wait(for: offer.entry.config(from: expected.asr))
            flow.speech.use(offer, in: container)
            applyPending()

        // MARK: Practice and dictation
        case .focusEditor:
            guard practises, !isFocused else { return false }
            isFocused = true
        case .startDictation:
            guard running == nil, !busy, kept < DictationPipeline.maximumPendingRecordings else { return false }
            try await start()
        case .finishDictation, .failDictation:
            guard let running else { return false }
            self.running = nil
            try await finish(running, fails: step.kind == .failDictation)
        case .cancelDictation:
            guard running != nil else { return false }
            running = nil
            try pipeline.cancelFromAutomation()
            try await settle()
        case .retryRecording:
            guard kept > 0, !busy, understands(practises ? expected.asr : speech) else { return false }
            try await retry()

        // MARK: The user's own choices
        case .menuRefinement:
            let kind = Self.refinement(step.item)
            guard expected.llm.kind != kind else { return false }
            settings.llm.select(kind)
            expected.llm.select(kind)
            noteOwnChoice()
        case .commandRefinement:
            // Never the subscription tools: the command would look for them on this Mac.
            let kind: LLMProviderKind = step.item == .second ? .appleIntelligence : .none
            guard expected.llm.kind != kind, try await command("refinement set", ["provider": .string(kind.rawValue)]) else { return false }
            expected.llm.select(kind)
            noteOwnChoice()
        case .commandOutput:
            let output: TextOutputDestination = expected.output == .cursor ? .script : .cursor
            guard try await command("settings set", ["key": "output.destination", "value": .string(output.rawValue)]) else { return false }
            expected.output = output
            noteOwnChoice()
        case .switchProfile:
            let id = switch step.item { case .first: RefinementProfile.cleanID; case .second: RefinementProfile.conciseID; case .third: RefinementProfile.verbatimID }
            guard expected.profile != id, try await command("profiles use", ["profile": .string(id.uuidString)]) else { return false }
            expected.profile = id
            noteOwnChoice()
        case .bindSpeech, .sendToCopy:
            var profile = container.profiles.activeProfile
            if step.kind == .bindSpeech {
                profile.speechModel = profile.speechModel == nil ? ProfileSpeechModel(config: ASRConfig(kind: .parakeet)) : nil
                expected.bound.formSymmetricDifference([profile.id])
            } else {
                profile.output = profile.output == nil ? .copy : nil
                expected.copying.formSymmetricDifference([profile.id])
            }
            container.profiles.update(profile)
            noteOwnChoice()

        // MARK: The last step
        case .useAppleIntelligence, .turnOffRefinement:
            let kind: LLMProviderKind = step.kind == .useAppleIntelligence ? .appleIntelligence : .none
            guard showsRefinement, expected.llm.kind != kind else { return false }
            trial.reset()
            settings.llm.select(kind)
            expected.llm.select(kind)
        case .tryTool:
            guard showsRefinement, trialBegan == nil else { return false }
            let kind: LLMProviderKind = step.item == .second ? .codex : .claudeCode, mac = mac
            mac.state.withLock { $0.toolAnswers = nil }
            trialBegan = (kind, expected.llm)
            trial.start(kind, in: container, using: RefinementTrial(makeRefiner: { _ in SetupMac.Tool(mac: mac) }, isOffline: { false }, isSignedOut: { _ in false }))
        case .toolAnswers, .toolFails:
            guard let began = trialBegan, case .checking = trial.phase else { return false }
            trialBegan = nil
            mac.state.withLock { $0.toolAnswers = step.kind == .toolAnswers }
            await trial.finished()
            guard step.kind == .toolAnswers else { break }
            // A choice made meanwhile is newer than the press.
            if began.llm == expected.llm { expected.llm.select(began.kind); reach(.toolSaved) } else { reach(.toolOvertaken) }
        case .cancelTool:
            guard trialBegan != nil, case .checking = trial.phase else { return false }
            trialBegan = nil
            trial.cancel()

        // MARK: The Mac
        case .grantAccess, .revokeAccess:
            let grants = step.kind == .grantAccess
            guard access.isGranted != grants else { return false }
            access.isGranted = grants
            container.permissions.refresh()
        case .cleanUpHistory, .reset:
            guard running == nil, !busy, step.kind == .reset || kept == 0 else { return false }
            // Both live on the Settings page, which replaces guided setup.
            if progress.isPresented { try putOff { container.selectPage(.configuration) } } else { container.selectPage(.configuration) }
            showWindow()
            try await clean(step.kind == .reset ? .reset : .history)
        case .quit, .openAtLogin:
            guard running == nil, !busy || isReset else { return false }
            try await relaunch(quits: true, opensWindow: step.kind == .quit)
        case .crash:
            if practises { reach(.crashedInPractice) }
            try await relaunch(quits: false, opensWindow: true)

        // MARK: Earlier versions
        case .earlierSettings:
            // A setup from before guided setup existed: settings, and no answer about setup.
            guard running == nil, !busy, let parakeet = Self.local(.second) else { return false }
            try SetupMac.install(parakeet.config(from: settings.asr))
            if !parakeet.isSelected(settings.asr) {
                parakeet.select(&settings.asr)
                choose(settings.asr)
            }
            settings.llm.select(.claudeCode)
            expected.llm.select(.claudeCode)
            settings.outputDestination = .script
            expected.output = .script
            settings.endOnboardingPractice()
            defaults.removeObject(forKey: "onboarding.progress")
            (expected.pending, expected.awaited, expected.isComplete, expected.answer) = (nil, nil, false, .unanswered)
            try await relaunch(quits: false, opensWindow: true)
        case .earlierPracticeCrash:
            // Up to 0.37.7 practice replaced both settings and kept the user's own beside them.
            struct Kept: Encodable { let llm: LLMConfig, output: TextOutputDestination }
            var off = expected.llm
            off.select(.none)
            let encoder = JSONEncoder()
            defaults.set(try encoder.encode(Kept(llm: expected.llm, output: expected.output)), forKey: "onboarding.restore")
            defaults.set(try encoder.encode(off), forKey: "settings.llm")
            defaults.set(try encoder.encode(TextOutputDestination.cursor), forKey: "settings.outputDestination")
            try await relaunch(quits: false, opensWindow: true)
        }
        return true
    }

    // MARK: - Choices

    private func noteOwnChoice() { if practises { reach(.changedInPractice) } }

    /// A model chosen anywhere is newer than the one setup or Models waits for.
    private func choose(_ config: ASRConfig) {
        expected.asr = config
        (expected.pending, expected.awaited) = (nil, nil)
        noteOwnChoice()
    }

    /// Setup's buttons: this model is the newest choice, also the one in use.
    private func wait(for config: ASRConfig) {
        (expected.pending, expected.awaited) = (config, nil)
        fromModels.remove(config.engineID)
    }

    private var bindsSpeech: Bool { expected.bound.contains(expected.profile) }

    /// The model chosen last in Models has arrived.
    private func useAwaited() {
        guard let (entry, language) = expected.awaited else { return }
        expected.awaited = nil
        let config = entry.config(from: expected.asr)
        guard !bindsSpeech, config.language == language || understands(config) else { return }
        expected.asr = config
    }

    /// Its download ended without the model. An earlier one must not take its place.
    private func stopAwaiting(_ config: ASRConfig) {
        if expected.awaited?.entry.config(from: config).engineID == config.engineID { expected.awaited = nil }
    }

    private func isDownloading(_ config: ASRConfig?) -> Bool { config.map { container.downloads.jobs[$0.engineID]?.progress != nil } == true }

    /// Setup's choice becomes the default as soon as it can be used, while setup is open.
    private func applyPending() {
        guard progress.isPresented, let chosen = expected.pending?.speaking(like: expected.asr), isReady(chosen), understands(chosen) else { return }
        expected.pending = nil
        expected.asr = chosen
    }

    /// The speech setup of a dictation outside practice.
    private var speech: ASRConfig {
        bindsSpeech ? ASRConfig(kind: .parakeet).speaking(like: expected.asr) : expected.asr
    }

    /// Whether something dictation needs is missing, from the user's own choices.
    private var isMissingSomething: Bool {
        (!isReady(speech) && !isReady(expected.asr)) || !access.isGranted
    }

    private func putOff(_ action: () -> Void) throws {
        let waiting = expected.pending?.speaking(like: expected.asr)
        expected.pending = nil
        expected.answer = .answered(skippedMissing: isMissingSomething)
        action()
        if let waiting, !understands(waiting), !container.languageBlockedModels.contains(waiting.engineID) {
            throw fail(.saysWhy, "Models does not explain \(waiting.engineID)")
        }
    }

    private func command(_ id: String, _ arguments: [String: JSONValue]) async throws -> Bool {
        settings.commandLineEnabled = true
        // A saved switch would make a new installation look like an existing one.
        defer { settings.commandLineEnabled = false; defaults.removeObject(forKey: "settings.commandLineEnabled") }
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        let reply = await ControlRouter(container: container, staging: staging)
            .perform(ControlRequest(v: ControlProtocol.version, command: id, args: arguments), cancellation: ControlCancellation()) { _ in }
        if case .result = reply { return true }
        return false
    }

    // MARK: - Downloads

    /// A running download: the wanted one of those there are.
    private func transfer(_ item: SetupStep.Item) -> ASRConfig? {
        let running = SetupStep.Item.allCases.compactMap { Self.local($0)?.config(from: settings.asr) }
            .filter { container.downloads.jobs[$0.engineID]?.progress != nil }
        return running.isEmpty ? nil : running[item.rawValue % running.count]
    }

    private func transferred(_ config: ASRConfig) async throws {
        try await wait("The download does not end") { container.downloads.jobs[config.engineID]?.progress != nil }
        if showsSetup { flow.downloadsChanged() }
    }

    private func wait(_ what: String, while condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(15)
        while condition() {
            guard ContinuousClock.now < deadline else { throw fail(.stepsEnd, what) }
            try await Task.sleep(for: .microseconds(300), tolerance: .zero)
        }
    }

    // MARK: - Dictation

    private func settle() async throws {
        try await wait("The dictation does not end") { pipeline.isBusy || pipeline.isFinishingDelivery || pipeline.isSavingHistory }
    }

    private func start() async throws {
        let refines = container.profiles.activeProfile.usesLLM && expected.llm.kind != .none
        let copies = !practises && expected.copying.contains(expected.profile)
        let next = Running(practises: practises, intoEditor: practises && isFocused, engine: (practises ? expected.asr : speech).engineID,
                           refines: practises || !refines ? nil : expected.llm.kind, copies: copies)
        let asr = practises ? expected.asr : speech
        // The saved script does not exist, so nothing can ever run it.
        let toScript = !practises && !copies && expected.output == .script
        let allowed = isReady(asr) && understands(asr) && !toScript && (access.isGranted || copies)
        do { try await pipeline.startFromAutomation() } catch {
            guard !allowed else { throw fail(practises ? .practiceIsRaw : .setupIsUsed, "The dictation was refused: \(error)") }
        }
        guard pipeline.isRecording == allowed else {
            throw fail(practises ? .practiceIsRaw : .setupIsUsed, "The dictation \(allowed ? "does not record" : "records without its setup")")
        }
        if allowed { running = next } else { reach(.refused); try await settle() }
    }

    private func finish(_ dictation: Running, fails: Bool) async throws {
        number += 1
        let words = "We read the field notes once more before lunch today and left copy \(number) behind"
        mac.state.withLock { ($0.words, $0.speechFails, $0.heardBy, $0.refinedBy) = (words, fails, nil, nil) }
        let pastes = app.pasted.count, texts = editor.count
        try pipeline.stopFromAutomation()
        try await settle()
        let (heard, refined) = mac.state.withLock { ($0.heardBy, $0.refinedBy) }
        let rule: SetupViolation.Rule = dictation.practises ? .practiceIsRaw : .setupIsUsed
        guard heard == dictation.engine else { throw fail(rule, "\(heard ?? "Nothing") heard it, not \(dictation.engine)") }
        if fails {
            kept += 1
            guard app.pasted.count == pastes, editor.count == texts else { throw fail(.wordsStay, "A failed dictation delivered something") }
            return
        }
        guard refined == dictation.refines else {
            throw fail(rule, "\(refined?.rawValue ?? "Nothing") refined it, not \(dictation.refines?.rawValue ?? "nothing")")
        }
        guard try container.history?.recent(limit: 1).first?.finalText == words else { throw fail(.wordsStay, "The words are not in History") }
        if dictation.intoEditor, practises {
            guard editor.count == texts + 1, editor.last == words, app.pasted.count == pastes else { throw fail(rule, "Try It did not get the words") }
            reach(.practised)
            delivered = true
        } else if dictation.intoEditor || dictation.copies {
            // The practice editor went away: another field must not get the words.
            guard editor.count == texts, app.pasted.count == pastes, app.copied == words else { throw fail(.wordsStay, "The words are not on the clipboard") }
            if dictation.intoEditor { reach(.copiedInstead) } else if progress.isPresented, progress.step == .practice { delivered = true }
        } else {
            guard editor.count == texts, app.pasted.dropFirst(pastes) == [words] else { throw fail(rule, "The words were not pasted once") }
            if progress.isPresented, progress.step == .practice { delivered = true }
        }
    }

    /// Practice only copies a recording kept from before.
    private func retry() async throws {
        let wasPractice = practises
        number += 1
        let words = "We listened to the old recording again this morning and it became copy \(number)"
        mac.state.withLock { ($0.words, $0.speechFails, $0.refinedBy) = (words, false, nil) }
        let pastes = app.pasted.count, texts = editor.count
        pipeline.retryRecording()
        try await settle()
        guard pipeline.pendingRecordings.count == kept - 1 else { throw fail(.wordsStay, "The retry failed") }
        kept -= 1
        guard try container.history?.recent(limit: 1).first?.finalText == words else { throw fail(.wordsStay, "The retried words are not in History") }
        guard editor.count == texts else { throw fail(.practiceIsRaw, "A retry wrote into Try It") }
        if wasPractice {
            guard app.pasted.count == pastes, app.copied == words else { throw fail(.practiceIsRaw, "A retry in Try It did more than copy") }
            guard mac.state.withLock({ $0.refinedBy }) == nil else { throw fail(.practiceIsRaw, "A retry in Try It was refined") }
        } else if app.pasted.count > pastes, progress.isPresented, progress.step == .practice { delivered = true }
    }

    // MARK: - Windows

    private func showWindow() {
        container.showOneWindow(open: { opened($0) }, isOpen: { windows.contains($0) }, close: { closed($0) })
    }

    private func opened(_ window: String) {
        guard windows.insert(window).inserted else { return }
        if window == WindowID.setup {
            flow.open(in: container)
            applyPending()
        } else if container.showsSetupWindow { showWindow() }
    }

    private func closed(_ window: String) {
        guard windows.remove(window) != nil else { return }
        if window == WindowID.setup { flow.close() }
    }

    /// What SwiftUI does by itself once something changed.
    private func follow() async throws {
        if showsSetup, !container.showsSetupWindow { showWindow() }
        if showsSetup {
            if seenSpeech != settings.asr {
                seenSpeech = settings.asr
                flow.speechChanged()
                let waited = expected.pending != nil
                applyPending()
                if waited, expected.pending == nil { reach(.languageFits) }
            }
            flow.updateDictationPause()
        }
        if !practises { isFocused = false }
        container.practiceEditor.isAppActive = { true }
        container.practiceEditor.isFocused = isFocused
        container.practiceEditor.insert = practises ? { [weak self] in self?.editor.append($0) } : nil
        if showsRefinement {
            if flow.opensAtLogin == nil { flow.opensAtLogin = container.loginItem.suggestion(firstSetup: progress.isFirstSetup) }
        } else {
            trial.cancel()
            trialBegan = nil
        }
        if progress.step != .practice { delivered = false }
    }

    // MARK: - Launches and cleanups

    private func clean(_ scope: DataCleanupScope) async throws {
        let refuses = container.downloads.isBusy
        await container.performCleanup(scope)
        guard !refuses else {
            guard container.cleanup.finishedScope == nil else { throw fail(.nothingAfterReset, "A cleanup ran during a download") }
            reach(.cleanupRefused)
            return
        }
        guard container.cleanup.finishedScope == scope, container.cleanup.error == nil else {
            throw fail(.stepsEnd, "The cleanup did not finish: \(container.cleanup.error ?? "no reason")")
        }
        guard scope == .reset else { return }
        reach(.resetDone)
        isReset = true
        expected = Expected()
        kept = 0
    }

    /// The old copy ends, and a new one reads what is on disk.
    private func relaunch(quits: Bool, opensWindow: Bool) async throws {
        let old = container
        if quits {
            old.beginShutdown()
            await old.finishShutdown()
        }
        launches += 1
        let next = root.appendingPathComponent("launch-\(launches)", isDirectory: true)
        try copyData(to: next)
        // The old copy no longer exists. Nothing it still does may count.
        trial.reset()
        trialBegan = nil
        old.downloads.cancelAll()
        old.pipeline.cancel()
        try await wait("The old downloads do not end") { old.downloads.isBusy }
        expected.awaited = nil
        fromModels = []
        (windows, running, delivered, kept, isReset, directory) = ([], nil, false, 0, false, next)
        container = Self.open(next, suite: suite, mac: mac, others: others, app: app, access: access)
        try await launched(opensWindow: opensWindow)
    }

    /// The old copy still runs here, unlike after a crash. A file it is just saving goes under a
    /// passing name, which may be gone before it is copied.
    private func copyData(to next: URL) throws {
        for attempt in 1... {
            do { return try FileManager.default.copyItem(at: directory, to: next) } catch CocoaError.fileNoSuchFile where attempt < 5 {
                try FileManager.default.removeItem(at: next)
            }
        }
    }

    private func launched(opensWindow: Bool) async throws {
        await container.mediaQueue?.suspendWork()
        flow = OnboardingFlow(speech: OnboardingSpeechChoice(keyPresent: true))
        trial = OnboardingRefinementTrial()
        // Opened at login, Glyvox shows no window and decides nothing.
        guard opensWindow else { return }
        let missing = isMissingSomething
        if expected.answer == .answered(skippedMissing: true), !missing { expected.answer = .answered(skippedMissing: false) }
        let opens = switch expected.answer {
        case .unfinished: true
        case .unanswered: missing
        case .answered(let skipped): missing && !skipped
        }
        let wasDone = progress.step == .done
        container.prepareLaunchSetup()
        guard progress.isPresented == opens else {
            throw fail(.opensWhenNeeded, "Setup \(opens ? "stays closed" : "opens"), \(missing ? "something" : "nothing") is missing, \(expected.answer)")
        }
        if opens {
            if wasDone { expected.pending = nil }
            if expected.answer != .unfinished { reach(.openedForMissing) }
            // Asked again, and unfinished until answered or completed.
            expected.answer = expected.isComplete ? .answered(skippedMissing: false) : .unfinished
        }
        showWindow()
        guard windows == [opens ? WindowID.setup : WindowID.main] else { throw fail(.oneWindow, "Launch opened \(windows)") }
    }

    // MARK: - Checks

    private func check() throws {
        if windows.count > 1 { throw fail(.oneWindow, "Both windows are open") }
        guard !isReset else {
            let left = ["settings.llm", "settings.asr", "settings.outputDestination", "onboarding.progress", "onboarding.restore"].filter { defaults.object(forKey: $0) != nil }
            guard left.isEmpty else { throw fail(.nothingAfterReset, "Saved again: \(left)") }
            return
        }
        if windows.contains(WindowID.main), progress.isPresented { throw fail(.oneWindow, "The main window is open during setup") }

        // The choices, in Settings and on disk.
        func compare(_ asr: ASRConfig, _ llm: LLMConfig, _ output: TextOutputDestination, _ rule: SetupViolation.Rule) throws {
            if asr.engineID != expected.asr.engineID || asr.language != expected.asr.language {
                throw fail(rule, "The speech model is \(asr.engineID) “\(asr.language)”, not \(expected.asr.engineID) “\(expected.asr.language)”")
            }
            if llm != expected.llm { throw fail(rule, "Refinement is \(llm.kind), not \(expected.llm.kind)") }
            if output != expected.output { throw fail(rule, "Output is \(output), not \(expected.output)") }
        }
        try compare(settings.asr, settings.llm, settings.outputDestination, .choicesStay)
        func saved<T: Decodable>(_ key: String, or fallback: T) throws -> T {
            try defaults.data(forKey: "settings." + key).map { try JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        try compare(saved("asr", or: Expected().asr), saved("llm", or: LLMConfig()), saved("outputDestination", or: .cursor), .choicesAreSaved)
        if container.profiles.activeProfileID != expected.profile { throw fail(.choicesStay, "Another profile is active") }
        for profile in container.profiles.profiles {
            guard (profile.speechModel != nil) == expected.bound.contains(profile.id), (profile.output == .copy) == expected.copying.contains(profile.id) else {
                throw fail(.choicesStay, "\(profile.name) has another speech model or output")
            }
        }
        if others.state.withLock({ $0.loginItem }) != expected.opensAtLogin { throw fail(.choicesStay, "The login item changed") }

        if settings.isOnboardingPractice != practises { throw fail(.practiceIsRaw, "Practice is \(settings.isOnboardingPractice ? "on without" : "off in") Try It") }
        if progress.isComplete != expected.isComplete { throw fail(.onlyPracticeCompletes, "Setup counts as \(progress.isComplete ? "completed" : "not completed")") }
        if practises, !delivered, flow.canContinue(in: container) { throw fail(.onlyPracticeCompletes, "Try It is done without a dictation") }
        if pipeline.pendingRecordings.count != kept { throw fail(.wordsStay, "\(pipeline.pendingRecordings.count) recordings are kept, not \(kept)") }

        if practises, (container.onboardingLanguageIssue == nil) != understands((expected.pending ?? expected.asr).speaking(like: expected.asr)) {
            throw fail(.saysWhy, "Try It says “\(container.onboardingLanguageIssue ?? "nothing")”")
        }
        let waits = expected.pending != nil || !isReady(expected.asr)
        let pauses = showsSetup && (progress.step == .shortcut || progress.step == .practice && waits)
        if container.hotkeys.rehearsing != pauses { throw fail(.shortcutsPause, "Shortcuts are \(pauses ? "on" : "paused")") }
    }
}
