import Foundation

/// A file/meeting transcript is a document, never an inserted dictation or a typing statistic.
public struct TranscriptDocument: Codable, Identifiable, Sendable, Equatable {
    public enum Stage: String, Codable, Sendable {
        case ready, transcribing, identifyingSpeakers, completed, paused, failed
        public var title: String {
            switch self {
            case .ready: return String(localized: "Ready to transcribe", bundle: .module)
            case .transcribing: return String(localized: "Transcribing", bundle: .module)
            case .identifyingSpeakers: return String(localized: "Identifying speakers", bundle: .module)
            case .completed: return String(localized: "Completed", bundle: .module)
            case .paused: return String(localized: "Paused", bundle: .module)
            case .failed: return String(localized: "Needs attention", bundle: .module)
            }
        }
    }
    public let id: String
    public let createdAt: Date
    public var recordingID: String?
    public var title: String
    public var configuration: MediaConfiguration
    public var stage: Stage = .ready
    public var completedSeconds: Double = 0
    public var transcriptionComplete = false
    public var diarizationComplete = false
    /// Saved before segment decoding; resumed jobs retain their speaker identities.
    public var speakerIntervals: [SpeakerInterval]?
    public var words: [TranscriptWord] = []
    public var turns: [TranscriptTurn] = []
    /// The turn whose words are saved and whose refinement has not ended (AD-413). Resume refines
    /// those words and never sends their audio again. A refinement that failed has ended: its words
    /// stay as recognized. Only Text only transcripts have one, and an earlier version keeps the words.
    public var unrefinedTurn: Int? { didSet { if unrefinedTurn != oldValue { refinedPart = nil } } }
    /// The beginning of that turn, refined already (AD-440). It goes with the mark above.
    public var refinedPart: RefinedPart?
    /// What refinement made of the turns it has ended for, so that the finished transcript can say
    /// whether all or some of it is as recognized. Nil before the first, and without refinement.
    public var refinementOutcome: RefinementOutcome?
    /// What the model could not finish. nil without any, and in documents saved before 0.36.0.
    public var gaps: [TranscriptGap]?
    /// The ones among `gaps` that the imported file itself lacks (AD-397). No model can fill them.
    public var missingFromFile: [TranscriptGap]?
    public var speakerNames: [String: String] = [:]
    public var summary: String?
    /// The template that produced `summary`; nil for summaries made before templates.
    public var summaryTemplate: MeetingSummaryTemplate?
    public var issue: String?
    public var remoteFileID: String?
    public var remoteJobID: String?
    public var revision = 0
    /// Fields a newer version saved that this one does not know, written back as they were (AD-413).
    private(set) var newerFields: [String: RawJSON] = [:]

    public init(recordingID: String, title: String, configuration: MediaConfiguration, createdAt: Date = Date()) {
        id = UUID().uuidString
        self.createdAt = createdAt
        self.recordingID = recordingID
        self.title = title
        self.configuration = configuration
    }
    /// Why it is not finished, or that it misses something, while nothing works on it. Saved with
    /// it, so the reason outlives the app that failed (AD-351).
    public var notice: String? {
        switch stage {
        // Its app was closed before it could save a reason.
        case .transcribing, .identifyingSpeakers: Self.pausedNotice
        case .ready, .completed, .paused, .failed: issue ?? gapNotice
        }
    }
    static var pausedNotice: String { String(localized: "Paused. Resume to continue from the last saved stage.", bundle: .module) }

    /// Keep overlapping speakers available for manual reassignment even when
    /// their voice never owned the primary transcript of an interval.
    public var editableSpeakerIDs: [String] {
        var ids = Set(turns.compactMap(\.speaker)).union(speakerNames.keys)
        if configuration.identifySpeakers {
            for interval in speakerIntervals ?? [] where interval.end > max(0, interval.start) {
                ids.insert(interval.speaker)
            }
        }
        ids.remove(SpeakerInterval.unassigned)
        ids.remove("")
        return ids.sorted()
    }

    public var originalText: String {
        if configuration.dictation != nil { return turns.map(\.originalText).joined(separator: "\n") }
        return words.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public var text: String { turns.isEmpty ? originalText : turns.map(\.text).joined(separator: "\n") }
    /// The name a person gave this speaker, else the label.
    public func speakerName(_ id: String?, labels: SpeakerLabel = .localized) -> String {
        guard let id else { return labels.unknown }
        return givenSpeakerName(id) ?? labels.speaker(id)
    }
    /// Nil while the speaker only has a label. Add Speaker used to save the label itself, in the
    /// language of that day, so a saved label counts as no name in any language (AD-321).
    public func givenSpeakerName(_ id: String) -> String? {
        guard let name = speakerNames[id] else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || SpeakerLabel.isLabel(trimmed, for: id) ? nil : name
    }
    var givenSpeakerNames: [String: String] { speakerNames.filter { givenSpeakerName($0.key) != nil } }
    /// Resolve names once for the turns in this version, excluding unused roster entries.
    /// Keep the actual speaker ID stable across pages, subtitle cues and summary requests.
    struct OutputSpeakerLabels {
        private let names: [String: String]
        private let hasSpeakers: Bool
        let hasDuplicates: Bool

        private let labels: SpeakerLabel

        init(_ document: TranscriptDocument, original: Bool = false, labels: SpeakerLabel = .localized) {
            self.labels = labels
            let ids = Set(document.turns.lazy.map { original ? $0.originalSpeaker : $0.speaker })
            hasSpeakers = ids.contains { $0 != nil }
            let groups = Dictionary(grouping: ids) { id in
                let name = document.speakerName(id, labels: labels).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return SpeakerNameLibrary.key(name)
            }
            var resolved: [String: String] = [:]
            for group in groups.values {
                for case let id? in group {
                    let name = document.speakerName(id, labels: labels)
                    resolved[id] = group.count > 1 ? "\(labels.speaker(id)) · \(name)" : name
                }
            }
            names = resolved
            hasDuplicates = groups.values.contains { $0.count > 1 }
        }

        subscript(_ id: String?) -> String {
            id.flatMap { names[$0] } ?? labels.unknown
        }

        /// Empty when nobody was told apart, where every line would read "Unknown speaker".
        func prefix(_ id: String?) -> String { hasSpeakers ? self[id] + ": " : "" }
    }

    public func textForCopy(original: Bool) -> String {
        guard configuration.dictation == nil, !turns.isEmpty else { return readableText(original: original) }
        let labels = OutputSpeakerLabels(self, original: original)
        // Original copy historically returns the raw words without paragraph formatting.
        if original && !labels.hasDuplicates && !hasGaps { return originalText }
        return passages.map { passage in
            guard case .turn(let index) = passage else {
                if case .gap(let gap) = passage { return gap.mark }
                return ""
            }
            let turn = turns[index]
            let id = original ? turn.originalSpeaker : turn.speaker
            return labels.prefix(id) + (original ? turn.originalText : turn.text)
        }.joined(separator: "\n\n")
    }

    public static var unknownSpeakerName: String { SpeakerLabel.localized.unknown }
    /// What the interface calls a speaker nobody named.
    public static func defaultSpeakerName(_ id: String) -> String { SpeakerLabel.localized.speaker(id) }
    /// One name per speaker ID: every passage assigned to that ID shows it, in
    /// both transcript versions, because turns store the ID rather than the name.
    public mutating func setSpeakerName(_ name: String, for id: String) {
        speakerNames[id] = name
    }
    /// Names worth suggesting in later meetings: typed, single-line and not a default label.
    public var rememberableSpeakerNames: [String] {
        var seen: Set<String> = []
        return speakerNames.keys.sorted().compactMap { id in
            guard let name = SpeakerNameLibrary.rememberableName(speakerNames[id] ?? ""),
                  seen.insert(SpeakerNameLibrary.key(name)).inserted else { return nil }
            return name
        }
    }
    /// Recent names not already given to another speaker in this document.
    public func speakerNameSuggestions(_ recent: [String], for id: String) -> [String] {
        let taken = Set(speakerNames.filter { $0.key != id }.compactMap { SpeakerNameLibrary.rememberableName($0.value) }.map(SpeakerNameLibrary.key))
        return recent.filter { !taken.contains(SpeakerNameLibrary.key($0)) }
    }
    public mutating func rebuildTurns() {
        var none = TranscriptVocabulary()
        rebuildTurns(vocabulary: &none)
    }
    /// Groups the words again, writes each turn in the Chinese script this transcription
    /// captured, then applies Vocabulary, as dictation does. A whole turn changes at once, as its
    /// edited text; words, times and the original text stay as recognized. This replaces every
    /// edited text, so only a running transcription calls it, before anybody can edit.
    mutating func rebuildTurns(vocabulary: inout TranscriptVocabulary) {
        turns = TranscriptTurn.group(words, gaps: gaps ?? [])
        let script = turnScript
        for index in turns.indices {
            let original = turns[index].originalText
            let text = vocabulary.apply(to: original, script: script)
            if text != original { turns[index].editedText = text }
        }
    }
    /// Nil leaves the turns in the script they were recognized in.
    private var turnScript: ChineseScript? {
        configuration.chineseScript == nil ? nil : script(for: configuration.asr)
    }
    private func script(for speech: ASRConfig) -> ChineseScript? {
        let script = speech.effectiveChineseScript
        return script == .auto || speech.detectsLanguage && isMostlyJapanese ? nil : script
    }
    /// The script of a summary (AD-405): the transcript's own, so that one document never mixes two
    /// settings. `current` is for transcripts from before the script was saved. Nil leaves the
    /// summary as the model wrote it.
    func summaryScript(current: ChineseScript?) -> ChineseScript? {
        if let dictation = configuration.dictation {
            // Already the one that applied to its speech language.
            return dictation.chineseScript == .auto || isMostlyJapanese ? nil : dictation.chineseScript
        }
        guard let chosen = configuration.chineseScript ?? current else { return nil }
        var speech = configuration.asr
        speech.chineseScript = chosen
        return script(for: speech)
    }
    /// A short reply can be all kanji, which no longer tells Japanese from Chinese.
    /// When the language was detected, the rest of the recording decides.
    private var isMostlyJapanese: Bool {
        let written = turns.map(\.originalText).filter(ChineseScriptConverter.containsHan)
        let japanese = written.filter(ChineseScriptConverter.containsKana).reduce(0) { $0 + $1.count }
        return japanese * 2 > written.reduce(0) { $0 + $1.count }
    }
    /// A provider returns its whole text at once, and it is saved together with `transcriptionComplete`,
    /// so only deleting its copy is left (AD-353). A local transcript may still miss its speakers.
    var hasWholeProviderText: Bool { configuration.engine == .soniox && configuration.dictation == nil && transcriptionComplete }
}

/// By hand only to keep `newerFields`. A new field needs its key and a line in both directions, and is
/// optional when decoding; `testEveryFieldOfATranscriptIsSaved` fails without them.
extension TranscriptDocument {
    enum CodingKeys: String, CodingKey, CaseIterable {
        case id, createdAt, recordingID, title, configuration, stage, completedSeconds, transcriptionComplete, diarizationComplete,
             speakerIntervals, words, turns, unrefinedTurn, refinedPart, refinementOutcome, gaps, missingFromFile, speakerNames, summary, summaryTemplate, issue,
             remoteFileID, remoteJobID, revision
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        recordingID = try c.decodeIfPresent(String.self, forKey: .recordingID)
        title = try c.decode(String.self, forKey: .title)
        configuration = try c.decode(MediaConfiguration.self, forKey: .configuration)
        stage = try c.decode(Stage.self, forKey: .stage)
        completedSeconds = try c.decode(Double.self, forKey: .completedSeconds)
        transcriptionComplete = try c.decode(Bool.self, forKey: .transcriptionComplete)
        diarizationComplete = try c.decode(Bool.self, forKey: .diarizationComplete)
        speakerIntervals = try c.decodeIfPresent([SpeakerInterval].self, forKey: .speakerIntervals)
        words = try c.decode([TranscriptWord].self, forKey: .words)
        turns = try c.decode([TranscriptTurn].self, forKey: .turns)
        unrefinedTurn = try c.decodeIfPresent(Int.self, forKey: .unrefinedTurn)
        refinedPart = try c.decodeIfPresent(RefinedPart.self, forKey: .refinedPart)
        refinementOutcome = try c.decodeIfPresent(RefinementOutcome.self, forKey: .refinementOutcome)
        gaps = try c.decodeIfPresent([TranscriptGap].self, forKey: .gaps)
        missingFromFile = try c.decodeIfPresent([TranscriptGap].self, forKey: .missingFromFile)
        speakerNames = try c.decode([String: String].self, forKey: .speakerNames)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        summaryTemplate = try c.decodeIfPresent(MeetingSummaryTemplate.self, forKey: .summaryTemplate)
        issue = try c.decodeIfPresent(String.self, forKey: .issue)
        remoteFileID = try c.decodeIfPresent(String.self, forKey: .remoteFileID)
        remoteJobID = try c.decodeIfPresent(String.self, forKey: .remoteJobID)
        revision = try c.decode(Int.self, forKey: .revision)
        let all = try decoder.container(keyedBy: RawJSON.Key.self)
        for key in all.allKeys where CodingKeys(rawValue: key.stringValue) == nil {
            newerFields[key.stringValue] = try all.decode(RawJSON.self, forKey: key)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encodeIfPresent(recordingID, forKey: .recordingID)
        try c.encode(title, forKey: .title)
        try c.encode(configuration, forKey: .configuration)
        try c.encode(stage, forKey: .stage)
        try c.encode(completedSeconds, forKey: .completedSeconds)
        try c.encode(transcriptionComplete, forKey: .transcriptionComplete)
        try c.encode(diarizationComplete, forKey: .diarizationComplete)
        try c.encodeIfPresent(speakerIntervals, forKey: .speakerIntervals)
        try c.encode(words, forKey: .words)
        try c.encode(turns, forKey: .turns)
        try c.encodeIfPresent(unrefinedTurn, forKey: .unrefinedTurn)
        try c.encodeIfPresent(refinedPart, forKey: .refinedPart)
        try c.encodeIfPresent(refinementOutcome, forKey: .refinementOutcome)
        try c.encodeIfPresent(gaps, forKey: .gaps)
        try c.encodeIfPresent(missingFromFile, forKey: .missingFromFile)
        try c.encode(speakerNames, forKey: .speakerNames)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encodeIfPresent(summaryTemplate, forKey: .summaryTemplate)
        try c.encodeIfPresent(issue, forKey: .issue)
        try c.encodeIfPresent(remoteFileID, forKey: .remoteFileID)
        try c.encodeIfPresent(remoteJobID, forKey: .remoteJobID)
        try c.encode(revision, forKey: .revision)
        guard !newerFields.isEmpty else { return }
        var all = encoder.container(keyedBy: RawJSON.Key.self)
        for (name, value) in newerFields { try all.encode(value, forKey: RawJSON.Key(name)) }
    }
}

public struct MediaConfiguration: Codable, Sendable, Equatable {
    public enum Engine: String, Codable, Sendable, CaseIterable { case local, soniox }
    public enum LocalModel: String, Codable, CaseIterable, Sendable {
        case whisperTurbo, whisperLargeV3, whisperTurboCompressed, qwenLarge, qwenSmall, cohere, senseVoiceMultilingual, senseVoice, fireRed, parakeet, apple, orukeet, haasJa, gguf, coreML, whisperDistilLargeV3, whisperDistilCompressed, whisperDistilTurbo, whisperDistilTurboCompressed
        public var title: String {
            switch self {
            case .whisperTurbo: return WhisperModelVariant.turbo.title
            case .whisperLargeV3: return WhisperModelVariant.largeV3.title
            case .whisperTurboCompressed: return WhisperModelVariant.turboCompressed.title
            case .qwenLarge: return "Qwen3-ASR 1.7B"
            case .qwenSmall: return "Qwen3-ASR 0.6B"
            case .cohere: return "Cohere Transcribe 2B"
            case .senseVoiceMultilingual: return "SenseVoice Small"
            // The raw value predates the multilingual artifact; saved documents keep it.
            case .senseVoice: return "SenseVoice Cantonese"
            case .fireRed: return "FireRedASR2"
            case .parakeet: return "Parakeet TDT v3"
            case .whisperDistilLargeV3: return WhisperModelVariant.distilLargeV3.title
            case .whisperDistilCompressed: return WhisperModelVariant.distilLargeV3Compressed.title
            case .whisperDistilTurbo: return WhisperModelVariant.distilTurbo.title
            case .whisperDistilTurboCompressed: return WhisperModelVariant.distilTurboCompressed.title
            case .orukeet: return "Orukeet"
            case .haasJa: return "Haas-ja"
            case .coreML: return String(localized: "Core ML speech model", bundle: .module)
            case .gguf: return String(localized: "GGUF speech model", bundle: .module)
            case .apple: return "Apple Speech"
            }
        }
        public var kind: ASRProviderKind {
            switch self {
            case .whisperTurbo, .whisperLargeV3, .whisperTurboCompressed, .whisperDistilLargeV3, .whisperDistilCompressed, .whisperDistilTurbo, .whisperDistilTurboCompressed: return .whisperKit
            case .qwenLarge, .qwenSmall: return .qwen3
            case .cohere: return .cohere
            case .senseVoice: return .senseVoice
            case .senseVoiceMultilingual: return .senseVoiceMultilingual
            case .fireRed: return .fireRed
            case .parakeet: return .parakeet
            case .orukeet: return .orukeet
            case .haasJa: return .haasJa
            case .coreML: return .fluidAudio
            case .gguf: return .transcribeCpp
            case .apple: return .apple
            }
        }
    }
    public static func whisperVariant(for model: LocalModel) -> WhisperModelVariant? {
        switch model {
        case .whisperTurbo: return .turbo
        case .whisperLargeV3: return .largeV3
        case .whisperTurboCompressed: return .turboCompressed
        case .whisperDistilLargeV3: return .distilLargeV3
        case .whisperDistilCompressed: return .distilLargeV3Compressed
        case .whisperDistilTurbo: return .distilTurbo
        case .whisperDistilTurboCompressed: return .distilTurboCompressed
        default: return nil
        }
    }
    public var engine: Engine
    public var whisperModel: String
    public var language: String
    public var identifySpeakers: Bool
    /// A per-recording hint, never inferred from the meeting title or persisted as a global default.
    public var expectedSpeakerCount: Int?
    public static let speakerCountRange = 1...12
    public var localSpeakerCount: Int? {
        guard identifySpeakers, engine == .local, dictation == nil, let count = expectedSpeakerCount,
              Self.speakerCountRange.contains(count) else { return nil }
        return count
    }
    // Optional additions keep existing document payloads decodable without rewriting them.
    public var dictation: MediaDictationSelection?
    public var localModel: LocalModel?
    public var coreMLModel: String?
    public var ggufModel: String?
    public var appleLocale: String?
    /// The Soniox model that transcribes the file. nil in documents and choices saved before
    /// there were two (AD-344), which used v5. Blank until one is chosen, which `validate` refuses.
    public var sonioxModel: String?
    /// Captured when a timed transcription starts and kept on resume. nil in older
    /// documents, whose text stays as recognized.
    public var chineseScript: ChineseScript?
    public var selectedLocalModel: LocalModel { localModel ?? .whisperTurbo }
    public var usesSegmentTiming: Bool { dictation == nil && engine == .local && selectedLocalModel.kind != .whisperKit }
    public init(engine: Engine = .local, whisperModel: String? = nil, language: String = "", identifySpeakers: Bool = true,
                localModel: LocalModel? = nil, appleLocale: String? = nil, ggufModel: String? = nil, coreMLModel: String? = nil) {
        self.engine = engine; self.whisperModel = whisperModel ?? Self.whisperVariant(for: localModel ?? .whisperTurbo)?.rawValue ?? Self.supportedWhisperModel
        self.language = language; self.identifySpeakers = identifySpeakers
        self.localModel = localModel; self.appleLocale = appleLocale; self.ggufModel = ggufModel; self.coreMLModel = coreMLModel
    }
    public static let supportedWhisperModel = "large-v3-v20240930_turbo"
    public mutating func selectLocalModel(_ model: LocalModel) {
        if model == .apple && selectedLocalModel != .apple {
            appleLocale = ASRConfig(kind: .apple, appleLocale: appleLocale ?? ASRConfig.systemAppleLocale(),
                                    language: language).effectiveAppleLocale
            language = ""
        }
        localModel = model
        if let variant = Self.whisperVariant(for: model) { whisperModel = variant.rawValue }
    }
    public struct ModelChoice: Identifiable, Sendable {
        public let id: String
        public let title: String
    }
    /// Retired: kept for saved documents and settings only (AD-083 follow-up).
    public static let retiredModels: Set<LocalModel> = [.senseVoice]
    public static var modelChoices: [ModelChoice] { modelChoices(keeping: nil) }
    /// Every offered choice, plus a retired one when it is the current selection.
    public static func modelChoices(keeping selectedID: String?) -> [ModelChoice] {
        LocalModel.allCases.filter { $0 != .gguf && $0 != .coreML && (!retiredModels.contains($0) || $0.rawValue == selectedID) }
            .map { .init(id: $0.rawValue, title: $0.title) }
            + CoreMLSpeechModelCatalog.models.map { .init(id: "coreml:\($0.id)", title: "\($0.title) · Core ML") }
            + GGUFModelCatalog.models.map { .init(id: "gguf:\($0.id)", title: "\($0.title) · GGUF") }
    }
    /// Soniox's models, with the one this configuration uses when it is not among them.
    public var sonioxChoices: [ModelChoice] {
        var models = SpeechModelInfo.offered(for: .soniox)
        if engine == .soniox, let used = asr.selectedSpeechModel, !models.contains(where: { $0.id == used.id }) { models.append(used) }
        return models.map { .init(id: "soniox:\($0.id)", title: $0.title) }
    }
    public var selectedModelID: String {
        if engine == .soniox { return "soniox:\(asr.model)" }
        if selectedLocalModel == .coreML { return "coreml:\(coreMLModel ?? "")" }
        return selectedLocalModel == .gguf ? "gguf:\(ggufModel ?? "")" : selectedLocalModel.rawValue
    }
    public var selectedModelTitle: String {
        if let dictation { return dictation.model }
        if engine == .soniox { return asr.selectedSpeechModel?.title ?? "Soniox" }
        if selectedLocalModel == .coreML { return CoreMLSpeechModelCatalog.model(coreMLModel ?? "")?.title ?? String(localized: "Unavailable speech model", bundle: .module) }
        if selectedLocalModel == .gguf { return GGUFModelCatalog.model(ggufModel ?? "")?.title ?? String(localized: "Unavailable speech model", bundle: .module) }
        return selectedLocalModel.title
    }
    public mutating func selectModelChoice(_ id: String) {
        if id.hasPrefix("soniox:") {
            engine = .soniox
            sonioxModel = String(id.dropFirst(7))
        } else if id.hasPrefix("coreml:") {
            selectLocalModel(.coreML)
            coreMLModel = String(id.dropFirst(7))
        } else if id.hasPrefix("gguf:") {
            selectLocalModel(.gguf)
            ggufModel = String(id.dropFirst(5))
        } else if let model = LocalModel(rawValue: id), model != .gguf, model != .coreML {
            selectLocalModel(model)
        }
    }
    public func validate() throws {
        if engine == .local, selectedLocalModel == .coreML,
           CoreMLSpeechModelCatalog.model(coreMLModel ?? "") == nil { throw MediaError.unsupportedModel }
        if engine == .local, selectedLocalModel == .gguf,
           GGUFModelCatalog.model(ggufModel ?? "") == nil { throw MediaError.unsupportedModel }
        if engine == .local && selectedLocalModel.kind == .whisperKit,
           whisperModel != Self.whisperVariant(for: selectedLocalModel)?.rawValue { throw MediaError.unsupportedModel }
        if asr.needsModel { throw RecordingPrerequisiteError(RecordingPrerequisites.missingSpeechModel, kind: .modelMissing) }
        _ = try SpeechLanguagePolicy.resolve(asr)
    }
    public var asr: ASRConfig {
        if engine == .soniox {
            return ASRConfig(kind: .soniox, model: sonioxModel ?? ASRConfig.soleModelsBefore[.soniox]!, language: language,
                             chineseScript: chineseScript ?? .traditional)
        }
        return ASRConfig(kind: selectedLocalModel.kind, whisperModel: whisperModel,
                  qwen3Model: selectedLocalModel == .qwenSmall ? "aufklarer/Qwen3-ASR-0.6B-MLX-4bit" : "aufklarer/Qwen3-ASR-1.7B-MLX-5bit",
                  appleLocale: appleLocale ?? "zh-TW", model: selectedLocalModel == .gguf ? ggufModel ?? "" : selectedLocalModel == .coreML ? coreMLModel ?? "" : "", language: language,
                  chineseScript: chineseScript ?? .traditional)
    }
    /// Bounded v1 file contract. Diarization clusters the whole session; independent chunks must not reuse speaker IDs.
    public static let maximumDuration: Double = 2 * 60 * 60
}

public struct TranscriptWord: Codable, Sendable, Equatable {
    public enum Timing: String, Codable, Sendable { case segment }
    /// nil retains the native word timing of older documents and Whisper/Soniox.
    public var timing: Timing?
    public var start: Double
    public var end: Double
    public var text: String
    public var speaker: String?
    public var overlapping: Bool
    /// Quiet stretches inside a `.segment` window, in recording time. Subtitle
    /// export estimates times around them. nil in documents saved before they were
    /// measured and for native word timing; empty when the window has none.
    public var pauses: [TranscriptPause]?
    public init(start: Double, end: Double, text: String, speaker: String? = nil, overlapping: Bool = false, timing: Timing? = nil,
                pauses: [TranscriptPause]? = nil) {
        self.start = start; self.end = end; self.text = text; self.speaker = speaker; self.overlapping = overlapping
        self.timing = timing; self.pauses = pauses
    }
}

public struct TranscriptTurn: Codable, Identifiable, Sendable, Equatable {
    public var id: Int
    public var start: Double
    public var end: Double
    public var speaker: String?
    public var originalText: String
    public var originalSpeaker: String?
    public var editedText: String?
    public var overlapping: Bool
    public var text: String { editedText ?? originalText }

    public static func group(_ words: [TranscriptWord], gaps: [TranscriptGap] = []) -> [Self] { groupedWords(words, gaps: gaps).map(\.turn) }

    /// Each turn with the words it was built from. A turn never spans a gap, even a short one.
    static func groupedWords(_ words: [TranscriptWord], gaps: [TranscriptGap] = []) -> [(turn: Self, words: [TranscriptWord])] {
        var turns: [(turn: Self, words: [TranscriptWord])] = []
        for word in words where word.start.isFinite && word.end.isFinite && word.end >= word.start {
            if let last = turns.last?.turn, last.speaker == word.speaker, word.start - last.end < 1.5,
               word.end - last.start < 30, last.overlapping == word.overlapping,
               !gaps.contains(where: { $0.start >= last.start && $0.start < word.start && $0.end > last.end }) {
                turns[turns.count - 1].turn.end = max(last.end, word.end)
                turns[turns.count - 1].turn.originalText += word.text
                turns[turns.count - 1].words.append(word)
            } else {
                turns.append((Self(id: turns.count, start: max(0, word.start), end: max(0, word.end),
                                   speaker: word.speaker, originalText: word.text, originalSpeaker: word.speaker,
                                   overlapping: word.overlapping), [word]))
            }
        }
        return turns
    }
}

public struct SpeakerInterval: Codable, Equatable, Sendable {
    public static let unassigned = "__unassigned__"
    public var start: Double
    public var end: Double
    public var speaker: String
    public init(start: Double, end: Double, speaker: String) { self.start = start; self.end = end; self.speaker = speaker }
}

public enum SpeakerReconciliation {
    /// Maximum word overlap, with unknown gaps and explicit overlap. Never infer people's real names.
    public static func align(_ words: [TranscriptWord], speakers: [SpeakerInterval]) -> [TranscriptWord] {
        let intervals = speakers.filter {
            $0.start.isFinite && $0.end.isFinite && $0.end > $0.start &&
                !$0.speaker.isEmpty && $0.speaker != SpeakerInterval.unassigned
        }.sorted { $0.start < $1.start }
        var cursor = 0
        var previousStart = -Double.infinity
        return words.map { original in
            var word = original
            word.speaker = nil
            word.overlapping = false
            guard word.start.isFinite, word.end.isFinite, word.end > word.start else { return word }
            // Some decoders emit a timestamp correction out of order.
            if word.start < previousStart { cursor = 0 }
            previousStart = word.start
            while cursor < intervals.count && intervals[cursor].end <= word.start { cursor += 1 }
            var weights: [String: Double] = [:]
            var coveredUntil: [String: Double] = [:]
            var index = cursor
            while index < intervals.count, intervals[index].start < word.end {
                let interval = intervals[index]
                let start = max(word.start, interval.start)
                let end = min(word.end, interval.end)
                if end > start {
                    // Count each voice only once per instant, even when model
                    // windows duplicate a region. Sequential voices are not overlap.
                    let boundary = coveredUntil[interval.speaker] ?? start
                    weights[interval.speaker, default: 0] += max(0, end - max(start, boundary))
                    if coveredUntil.contains(where: { $0.key != interval.speaker && $0.value > start }) {
                        word.overlapping = true
                    }
                    coveredUntil[interval.speaker] = max(end, boundary)
                }
                index += 1
            }
            word.speaker = weights.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.first?.key
            word.overlapping = word.overlapping && weights.values.filter { $0 > max(0.04, (word.end - word.start) * 0.25) }.count > 1
            return word
        }
    }
}

public enum MediaError: String, Codable, LocalizedError {
    case invalidAudio, incomplete, multipleTracks, tooLong, unavailable, conflict, busy, missingSpeakerModel, insufficientMemory, unsupportedModel, noSpeakerActivity, emptySummary, summaryIncludesReasoning,
         summaryTimedOut, summaryModelTimedOut, summaryTooLong, summaryIncomplete, summaryOffline, summaryDeclined
    public var errorDescription: String? {
        switch self {
        case .emptySummary: return String(localized: "The refinement provider returned an empty summary. Try again or choose another template.", bundle: .module)
        case .summaryIncludesReasoning: return String(localized: "The summary included the model's reasoning, so it was not saved. Try again or choose another provider.", bundle: .module)
        case .summaryTimedOut: return String(localized: "The model took too long to write the summary. Try again or choose a faster model in Models.", bundle: .module)
        case .summaryModelTimedOut: return String(localized: "The refinement model took too long to load. Try again or choose another model in Models.", bundle: .module)
        case .summaryTooLong: return String(localized: "Part of the transcript is too long for Apple Intelligence. Choose another refinement provider in Models.", bundle: .module)
        case .summaryDeclined: return String(localized: "Apple Intelligence declined to summarize this transcript. Choose another refinement provider in Models.", bundle: .module)
        case .summaryIncomplete: return String(localized: "The model stopped before the summary was finished. Try again or choose another model in Models.", bundle: .module)
        case .summaryOffline: return String(localized: "You’re offline. Connect to the internet, then try again.", bundle: .module)
        case .noSpeakerActivity: return String(localized: "No speech regions were identified. Choose Without Speakers to transcribe the full recording.", bundle: .module)
        case .unsupportedModel: return String(localized: "This saved transcription uses an unsupported model. Start a new transcription with a model listed in Transcribe.", bundle: .module)
        case .invalidAudio: return String(localized: "This file has no decodable audio. Try a WAV, M4A, MP3, MP4 or MOV file.", bundle: .module)
        case .incomplete: return String(localized: "Part of this file is missing. Get a new copy and try again.", bundle: .module)
        case .multipleTracks: return String(localized: "This file contains multiple audio tracks. Export the track you want as a separate audio file, then import it.", bundle: .module)
        case .tooLong: return String(localized: "Media files can be up to two hours long. Split this recording before importing it.", bundle: .module)
        case .unavailable: return String(localized: "The recording or document is no longer available.", bundle: .module)
        case .conflict: return String(localized: "This document changed in another operation. Reopen it to load the latest version.", bundle: .module)
        case .busy: return String(localized: "Finish the current recording or media job first.", bundle: .module)
        case .missingSpeakerModel: return String(localized: "Download the speaker model before identifying speakers.", bundle: .module)
        case .insufficientMemory: return String(localized: "There is not enough available memory to identify speakers in this recording. Close other apps and retry, or choose Without Speakers.", bundle: .module)
        }
    }
}
