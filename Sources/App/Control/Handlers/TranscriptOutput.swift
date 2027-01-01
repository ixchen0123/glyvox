import Foundation
import GlyvoxControl
import GlyvoxCore

/// Turns transcripts into the files and JSON that `transcribe`, `jobs` and
/// `transcripts` hand back, so one transcript reads the same from each of them.
enum TranscriptOutput {
    struct Options: Sendable {
        var formats: [TranscriptExport.Format] = [.txt]
        var timestamps = false
        var original = false

        @MainActor init(_ arguments: ControlArguments) {
            var formats = arguments.strings("format").compactMap(TranscriptExport.Format.init(rawValue:))
            if formats.isEmpty { formats = [.txt] }
            var seen: Set<TranscriptExport.Format> = []
            self.formats = formats.filter { seen.insert($0).inserted }
            timestamps = arguments.flag("timestamps")
            original = arguments.flag("original")
        }

        /// Formats and text that need the times of a timed transcription.
        var needsTiming: Bool { timestamps || formats.contains { $0 == .srt || $0 == .vtt } }
    }

    static func isTimed(_ document: TranscriptDocument) -> Bool { document.configuration.dictation == nil }

    /// One file per format, named `<name>.<format>`.
    static func artifacts(_ document: TranscriptDocument, name: String, options: Options) throws -> [ControlArtifact] {
        guard !options.needsTiming || isTimed(document) else { throw untimed }
        return try options.formats.map { format in
            let text: String
            if format == .txt, !options.timestamps {
                text = plainText(document, original: options.original) + "\n"
            } else {
                let data = try TranscriptExport.data(document, format: format, original: options.original)
                text = String(decoding: data, as: UTF8.self)
            }
            return ControlArtifact(name: "\(name).\(format.rawValue)", text: text)
        }
    }

    static let untimed = ControlError(
        .unsupported, "This transcript has no times. Transcribe the audio again with --timestamps.",
        next: "glyvox transcribe <file> --timestamps")

    /// Speakers are named only where the transcription told them apart.
    static func plainText(_ document: TranscriptDocument, original: Bool) -> String {
        guard isTimed(document), document.configuration.identifySpeakers else { return document.readableText(original: original) }
        return document.textForCopy(original: original)
    }

    /// Speech the model could not finish, in seconds, or nil. The text has a mark there.
    static func gaps(_ document: TranscriptDocument) -> JSONValue? {
        guard let gaps = document.gaps, !gaps.isEmpty else { return nil }
        return .array(gaps.map { ["start": .number($0.start), "end": .number($0.end)] })
    }

    /// SRT has no comments, so the file itself cannot say that speech is missing.
    static func unmarkedGaps(_ document: TranscriptDocument, options: Options) -> String? {
        guard options.formats.contains(.srt), let gaps = document.gaps, !gaps.isEmpty else { return nil }
        return "The SRT file has no mark where speech could not be transcribed: \(gaps.map(\.timeRange).joined(separator: ", "))."
    }

    /// The title as a file name: no folders, hidden names or control characters.
    static func fileName(_ title: String, fallback: String = "transcript") -> String {
        let cleaned = String(title.map { character in
            character == "/" || character == ":" || character == "\\" || character.unicodeScalars.contains { $0.properties.generalCategory == .control }
                ? "-" : character
        }).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return cleaned.isEmpty ? fallback : String(cleaned.prefix(120))
    }
}

/// Errors from the app's stores and pipelines that a command can explain better
/// than `internal`. Nil leaves the router's own mapping.
enum CommandFailure {
    /// The person is changing the same text, and only they may give their changes up (AD-359).
    static let editedTranscript = ControlError(
        .busy, "This transcript has changes in Glyvox that are not saved. Ask the user to open it there and save or discard them, then repeat the command.",
        next: "glyvox status")

    static func error(for error: any Error) -> ControlError? {
        switch error {
        case let error as TranscriptionQueueError:
            switch error {
            case .profileDeleted: ControlError(.notFound, "The profile was deleted.", next: "glyvox profiles list")
            case .timingUnavailable:
                ControlError(.unsupported, "This speech model gives no times. Choose a model on this Mac or Soniox.", next: "glyvox models list")
            case .invalidInput: ControlError(.invalidArgument, "Glyvox could not read the file it was sent.")
            case .notFound: ControlError(.notFound, "The result is no longer in Glyvox.", next: "glyvox jobs list")
            case .unfinished: ControlError(.busy, "The job is still running. Cancel it first.", next: "glyvox jobs cancel <job>")
            case .copyRemains:
                ControlError(.busy, "The provider still holds a copy of this job's audio, and the job's transcript names it. Delete that transcript first.",
                             next: "glyvox transcripts list")
            // A cleanup began after this command passed the router's check.
            case .unavailable: ControlError(.busy, "Glyvox is cleaning up its data. Finish it in the Glyvox window, then try again.",
                                            next: "Settings")
            }
        case let error as MediaError:
            switch error {
            case .busy: ControlError(.busy, "Glyvox is busy with other work. Try again when it finishes.", next: "glyvox status")
            case .conflict: ControlError(.busy, "The transcript changed meanwhile. Read it again and repeat the command.")
            case .unavailable: ControlError(.notFound, "The transcript or its audio is no longer in Glyvox.", next: "glyvox transcripts list")
            case .missingSpeakerModel:
                ControlError(.setupRequired, "The speaker model is not downloaded. Download it in Transcribe.", next: "glyvox doctor")
            case .unsupportedModel:
                ControlError(.unsupported, "This transcription uses a model Glyvox no longer supports. Transcribe the recording again.",
                             next: "glyvox models list")
            case .invalidAudio: ControlError(.unsupported, "This file has no audio Glyvox can read. Use WAV, M4A, MP3, MP4 or MOV.")
            case .incomplete: ControlError(.unsupported, "Part of this file is missing. Get a new copy of it and try again.")
            case .multipleTracks: ControlError(.unsupported, "This file has several audio tracks. Export the one you want as its own file.")
            case .tooLong: ControlError(.unsupported, "Files can be up to two hours long. Split this one first.")
            case .noSpeakerActivity:
                ControlError(.unsupported, "No speech was found to tell speakers apart.", next: "glyvox jobs retry <job> --without-speakers")
            case .insufficientMemory:
                ControlError(.internal, "There is not enough free memory to tell speakers apart. Close other apps and retry, or go on without speakers.",
                             next: "glyvox jobs retry <job> --without-speakers")
            case .emptySummary:
                ControlError(.internal, "The refinement provider returned an empty summary. Try again or choose another template.")
            case .summaryIncludesReasoning:
                ControlError(.internal, "The summary included the model's reasoning, so it was not saved. Try again or choose another provider.")
            case .summaryTimedOut:
                ControlError(.internal, "The refinement model took too long to write the summary. Try again or choose a faster model.",
                             next: "glyvox refinement test")
            case .summaryModelTimedOut:
                ControlError(.internal, "The refinement model took too long to load. Try again or choose another model.",
                             next: "glyvox refinement test")
            case .summaryTooLong:
                ControlError(.unsupported, "Part of the transcript is too long for Apple Intelligence. Choose another refinement provider.",
                             next: "glyvox refinement providers")
            case .summaryDeclined:
                ControlError(.unsupported, "Apple Intelligence declined to summarize this transcript. Choose another refinement provider.",
                             next: "glyvox refinement providers")
            case .summaryIncomplete:
                ControlError(.internal, "The refinement model stopped before the summary was finished. Try again or choose another model.")
            case .summaryOffline:
                ControlError(.internal, "This Mac is offline. Connect to the internet, then try again.")
            }
        case let error as DictationCommandError:
            switch error {
            case .notRecording: ControlError(.notFound, "No dictation is in progress. An earlier one may have finished by itself.", next: "glyvox dictate last")
            case .noSpeech(kept: false): ControlError(.notFound, "No speech was heard, so there is no text.")
            case .noSpeech(kept: true):
                ControlError(.notFound, "No speech was recognized, so there is no text. The recording is kept.",
                             next: "glyvox dictate recordings retry")
            case .busy: busyDictating
            case .stopped:
                ControlError(.busy, "A dictation, a recording or other work came first, so this stopped without a text. "
                    + "Wait until activity is idle, then run it once more.", next: "glyvox status")
            // `busy` would tell an agent to try again.
            case .stoppedAfterSending:
                ControlError(.internal, "A dictation, a recording or other work came first, so this stopped without a text. "
                    + "The online service may already have the audio and could charge for it again, so ask the user before running it again.")
            }
        case is SpeechLanguageError: ControlError(.unsupported, error.localizedDescription, next: "glyvox models list")
        default: nil
        }
    }

    static let busyDictating = ControlError(
        .busy, "Glyvox is dictating or busy with other work. Try again when it finishes.", next: "glyvox status")
    static let noHistory = ControlError(.internal, "Glyvox could not open its history.", next: "glyvox doctor")
}

extension ControlContext {
    var history: HistoryStore {
        get throws {
            guard let history = container.history else { throw CommandFailure.noHistory }
            return history
        }
    }

    var queue: TranscriptionQueue {
        get throws {
            guard let queue = container.mediaQueue else { throw CommandFailure.noHistory }
            return queue
        }
    }

    /// Database and file work for a command, away from the interface.
    func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(operation: work).value
    }

    /// The profile, model, language and refinement a run uses. Every choice is
    /// resolved now, so switching profiles later changes nothing.
    func jobOptions(timestamps: Bool = false, speakers: Bool = false, keep: TranscriptionJobOptions.Keep = .all) throws -> TranscriptionJobOptions {
        let profile = try arguments.string("profile").map { try ProfileHandlers.find($0, in: container) } ?? container.profiles.activeProfile
        let model = try arguments.string("model").map { ProfileSpeechModel(config: try SpeechModelResolver(container).resolve($0).config) }
        var language: String?
        if let code = arguments.string("language") {
            do { language = try SpeechLanguagePolicy.canonicalLanguage(ControlMatch.key(code) == "auto" ? "" : code) ?? "" } catch {
                throw ControlError.invalid("“\(code)” is not a speech language code. Use a code such as en, zh or ja, or auto.")
            }
        }
        if speakers, !container.experiments[.speakerIdentification] {
            throw ControlError(.unsupported, "Telling speakers apart is an experimental feature that is off.",
                               next: "glyvox experiments set \(ExperimentalFeature.speakerIdentification.rawValue) on")
        }
        let speakerCount = arguments.int("speaker-count")
        if speakerCount != nil, !speakers { throw ControlError.invalid("--speaker-count needs --speakers.") }
        if timestamps, arguments.bool("refine") == true {
            throw ControlError.invalid("Timed transcripts are never refined. Leave out --refine, or the times.")
        }
        if arguments.bool("refine") == true, !profile.usesLLM {
            throw ControlError.invalid("The profile “\(profile.displayName)” keeps the exact words. Choose a profile that refines.",
                                       next: "glyvox profiles list")
        }
        // A profile asked for by name would silently lose what it is for.
        let expectsRefinement = arguments.bool("refine") ?? (arguments.has("profile") && profile.usesLLM)
        if expectsRefinement, !timestamps, container.settings.llm.kind == .none {
            throw ControlError(.setupRequired, "The profile “\(profile.displayName)” refines its text, but no refinement provider is chosen. Choose one, or add --no-refine.",
                               next: "glyvox refinement providers")
        }
        if expectsRefinement, !timestamps, container.settings.llm.needsModel { throw RefinementRun.missingModel(container.settings.llm) }
        return TranscriptionJobOptions(profileID: profile.id, speechModel: model, language: language,
                                       refine: arguments.bool("refine") ?? profile.usesLLM,
                                       timestamps: timestamps, identifySpeakers: speakers,
                                       expectedSpeakerCount: speakerCount, keep: keep)
    }

    /// Why this run's text stays as recognized although its profile refines, or nil.
    /// Commands print it and return it as `notice`.
    func refinementNotice(for options: TranscriptionJobOptions) -> String? {
        guard options.refine, container.profiles.profiles.first(where: { $0.id == options.profileID })?.usesLLM == true else { return nil }
        let isOff = container.settings.llm.kind == .none
        if options.timestamps {
            return isOff && !arguments.has("profile") ? nil
                : "Transcripts with times or speakers keep the recognized words, so refinement is not applied."
        }
        return isOff ? "Refinement is off, so the text is as recognized. To choose a provider, see glyvox refinement providers." : nil
    }
}
