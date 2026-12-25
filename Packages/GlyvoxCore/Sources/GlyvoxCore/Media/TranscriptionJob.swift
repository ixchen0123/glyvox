import Foundation

/// What every file in one job shares. Nothing here changes the app's settings,
/// and prompts, vocabulary and credentials stay out of the saved queue.
public struct TranscriptionJobOptions: Codable, Sendable, Equatable {
    /// What stays in Transcribe after a file finishes.
    public enum Keep: String, Codable, Sendable, CaseIterable { case all, text, none }

    /// The profile chosen when the job was submitted, so switching profiles
    /// meanwhile never splits a batch. Its contents are read as each file starts.
    public var profileID: UUID
    public var speechModel: ProfileSpeechModel?
    public var language: String?
    public var refine: Bool
    public var timestamps: Bool
    public var identifySpeakers: Bool
    public var expectedSpeakerCount: Int?
    public var keep: Keep

    public init(profileID: UUID, speechModel: ProfileSpeechModel? = nil, language: String? = nil, refine: Bool = true,
                timestamps: Bool = false, identifySpeakers: Bool = false, expectedSpeakerCount: Int? = nil, keep: Keep = .all) {
        self.profileID = profileID; self.speechModel = speechModel; self.language = language; self.refine = refine
        self.timestamps = timestamps; self.identifySpeakers = timestamps && identifySpeakers
        self.expectedSpeakerCount = expectedSpeakerCount; self.keep = keep
    }
}

public struct TranscriptionItemError: Codable, Sendable, Equatable {
    /// Stable, unlocalized codes from the command's output contract.
    public enum Code: String, Codable, Sendable {
        case setupRequired = "setup_required"
        case notFound = "not_found"
        case unsupported
        case failed = "internal"
    }
    public let code: Code
    /// In the interface language, for the app's own screens.
    public let message: String
    /// The audio or media problem behind it, for a reader that words it itself.
    public let media: MediaError?

    public init(code: Code, message: String) { self.code = code; self.message = message; media = nil }

    init(_ error: any Error) {
        message = FailureText.reason(error)
        media = error as? MediaError
        switch error {
        case TranscriptionQueueError.profileDeleted, MediaError.unavailable: code = .notFound
        case TranscriptionQueueError.timingUnavailable, MediaError.unsupportedModel, MediaError.invalidAudio, MediaError.incomplete,
             MediaError.multipleTracks, MediaError.tooLong, MediaError.noSpeakerActivity, is SpeechLanguageError: code = .unsupported
        case is RecordingPrerequisiteError, MediaError.missingSpeakerModel, TranscriberError.modelNotDownloaded: code = .setupRequired
        default: code = .failed
        }
    }
}

public struct TranscriptionItem: Codable, Identifiable, Sendable, Equatable {
    public enum State: String, Codable, Sendable, CaseIterable {
        case queued, running, paused, done, failed, cancelled
        public var isFinished: Bool { self == .done || self == .failed || self == .cancelled }
    }
    public let id: String
    /// The file name the user sees, never a path in the app's storage.
    public let name: String
    /// The relative name, without an extension, the sender wants results written as.
    /// Kept so results collected later land where a waiting command would put them.
    public let output: String?
    /// A file in the private staging folder, until the item is done.
    public internal(set) var input: String?
    /// Set when the item transcribes a recording Transcribe already owns, or once the person used
    /// the one it left in another transcript. The queue never deletes such a recording.
    public internal(set) var recordingID: String?
    /// The recording made from `input`. A file that starts over uses it again instead of adding a second one.
    var importedID: String?
    public internal(set) var state: State = .queued
    /// The transcript in Transcribe. Cleared once `keep` removed it.
    public internal(set) var documentID: String?
    /// Speaker identification failed and the caller chose to finish without it.
    public internal(set) var withoutSpeakers = false
    /// The transcript is held by the queue because the job keeps nothing.
    public internal(set) var holdsResult = false
    public internal(set) var error: TranscriptionItemError?
    /// Something to know about a finished file, such as a refinement fallback.
    public internal(set) var notice: String?
    public internal(set) var startedAt: Date?
    public internal(set) var finishedAt: Date?

    var title: String {
        guard recordingID == nil else { return name }
        let title = ((name as NSString).lastPathComponent as NSString).deletingPathExtension
        return title.isEmpty ? name : title
    }
}

public struct TranscriptionJob: Codable, Identifiable, Sendable, Equatable {
    public let id: String
    public let createdAt: Date
    public let options: TranscriptionJobOptions
    public internal(set) var items: [TranscriptionItem]

    public var isFinished: Bool { items.allSatisfy(\.state.isFinished) }
    public var finishedAt: Date? { isFinished ? items.compactMap(\.finishedAt).max() ?? createdAt : nil }
    public func count(_ state: TranscriptionItem.State) -> Int { items.count { $0.state == state } }
}

/// One file's resolved setup: a text-only request, or a timed configuration.
public struct MediaRequest: Sendable {
    public let configuration: MediaConfiguration
    public let dictation: MediaDictationRequest?
    public init(configuration: MediaConfiguration, dictation: MediaDictationRequest? = nil) {
        self.configuration = configuration; self.dictation = dictation
    }
}

public enum TranscriptionQueueError: LocalizedError, Equatable {
    case profileDeleted, timingUnavailable, invalidInput, notFound, unfinished, unavailable, copyRemains
    public var errorDescription: String? {
        switch self {
        case .profileDeleted: String(localized: "This job's profile was deleted. Add the file again with another profile.", bundle: .module)
        case .timingUnavailable: String(localized: "Timestamps need a model on this Mac or Soniox.", bundle: .module)
        case .copyRemains: String(localized: "A finished file’s saved copy could not be removed. You can delete it in Transcribe.", bundle: .module)
        case .invalidInput, .notFound, .unavailable: MediaError.unavailable.localizedDescription
        case .unfinished: MediaError.busy.localizedDescription
        }
    }
}

extension MediaConfiguration {
    /// The timed configuration for a dictation speech setup. Timing exists for
    /// every local model and Soniox; other providers are refused, never replaced.
    public init(timing asr: ASRConfig, identifySpeakers: Bool, expectedSpeakerCount: Int? = nil) throws {
        self.init(engine: asr.kind == .soniox ? .soniox : .local, language: asr.language, identifySpeakers: identifySpeakers)
        self.expectedSpeakerCount = expectedSpeakerCount
        chineseScript = asr.chineseScript
        switch asr.kind {
        case .soniox: sonioxModel = asr.speechModelID
        case .whisperKit:
            guard let model = LocalModel.allCases.first(where: { Self.whisperVariant(for: $0)?.rawValue == asr.whisperModel }) else {
                throw MediaError.unsupportedModel
            }
            selectLocalModel(model)
        case .qwen3: selectLocalModel(asr.qwen3Model.contains("0.6B") ? .qwenSmall : .qwenLarge)
        case .transcribeCpp: selectLocalModel(.gguf); ggufModel = asr.model
        case .fluidAudio: selectLocalModel(.coreML); coreMLModel = asr.model
        case .apple: localModel = .apple; appleLocale = asr.effectiveAppleLocale; language = ""
        default:
            guard let model = LocalModel.allCases.first(where: { $0.kind == asr.kind }) else {
                throw TranscriptionQueueError.timingUnavailable
            }
            selectLocalModel(model)
        }
        // An unlisted variant would otherwise be replaced by a different model.
        guard self.asr.engineID == asr.engineID else { throw MediaError.unsupportedModel }
    }
}
