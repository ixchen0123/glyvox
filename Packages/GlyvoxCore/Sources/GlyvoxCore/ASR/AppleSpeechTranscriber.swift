import AVFoundation
import Foundation
import Speech

/// macOS 26 SpeechAnalyzer. No download of our own: the system installs the language, when
/// `installsWhenNeeded` allows. Fast, on the Neural Engine, supports zh_TW.
public actor AppleSpeechTranscriber: Transcriber {
    public nonisolated let id: String
    public nonisolated var holdsModel: Bool { false }
    private let localeIdentifier: String

    private let readsConfidence: Bool
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// Stand-ins for the system in tests.
    private let isInstalled: (@Sendable () async -> Bool)?
    private let installer: (@Sendable () async throws -> Void)?
    private let recognizer: (@Sendable ([Float]) async throws -> Transcript)?

    public init(locale: String) {
        self.init(locale: locale, readsConfidence: false)
    }

    /// `readsConfidence: true` adds each run's confidence and audio time to the
    /// `.transcription` preset (AD-190). It stays off in dictation until
    /// eval/asr-confidence measures it on a Mac with the language installed:
    /// that measurement also checks the text is unchanged.
    init(locale: String, readsConfidence: Bool = false,
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep,
         isInstalled: (@Sendable () async -> Bool)? = nil,
         installer: (@Sendable () async throws -> Void)? = nil,
         recognizer: (@Sendable ([Float]) async throws -> Transcript)? = nil) {
        self.localeIdentifier = locale
        self.readsConfidence = readsConfidence
        self.sleep = sleep
        self.isInstalled = isInstalled
        self.installer = installer
        self.recognizer = recognizer
        self.id = "apple-speech:\(locale)"
    }

    /// Whether transcribing may install a missing language by itself. Only on iPhone. On a Mac that
    /// happens when a person chooses or loads the model, before a dictation opens the microphone and
    /// when a kept recording is retried, never right after speaking (AD-407).
    static var installsWhenNeeded: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    public static var isAvailable: Bool {
        if #available(macOS 26, *) { return true }
        return false
    }

    /// Query the OS rather than claiming a static list applies to every Mac.
    public static func supportedLocaleIdentifiers() async -> [String] {
        guard #available(macOS 26, *) else { return [] }
        return await SpeechTranscriber.supportedLocales.map(\.identifier).sorted()
    }

    /// The same list for a button or a command that waits for it: an error when the system does not
    /// answer (AD-407), since an empty list would read as no languages at all.
    public static func answeredLocaleIdentifiers(
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = OperationDeadline.sleep,
        list: @escaping @Sendable () async -> [String] = { await AppleSpeechTranscriber.supportedLocaleIdentifiers() }
    ) async throws -> [String] {
        do {
            return try await OperationDeadline.run(seconds: AppleSpeechDeadline.listing, sleep: sleep, operation: list)
        } catch RefinerError.timeout {
            AppleSpeechDeadline.log.error("language list gave no answer")
            throw TranscriberError.appleSpeechTimedOut
        }
    }

    /// The supported locale for an identifier: the OS equivalent, otherwise a
    /// supported locale of the same language, preferring the requested region and
    /// then the Mac's formatting region (a new setup's fr-BE or en-TW still finds
    /// French or English). Chinese never crosses scripts or into Cantonese here:
    /// its locales name the script the user chose.
    @available(macOS 26, *)
    static func resolvedLocale(for identifier: String,
                               region: String? = Locale.current.region?.identifier) async -> Locale? {
        let requested = Locale(identifier: identifier)
        if let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: requested) { return equivalent }
        guard let language = requested.language.languageCode?.identifier, language != "zh", language != "yue" else { return nil }
        let candidates = await SpeechTranscriber.supportedLocales
            .filter { $0.language.languageCode?.identifier == language }
            .sorted { $0.identifier < $1.identifier }
        // Then the language's own region: English in Taiwan resolves to en-US, not
        // to the alphabetically first English locale.
        let likely = Locale.Language(identifier: language).maximalIdentifier.split(separator: "-").last.map(String.init)
        let preferredRegions = [requested.region?.identifier, region, likely].compactMap { $0 }
        for preferred in preferredRegions {
            if let match = candidates.first(where: { $0.region?.identifier == preferred }) { return match }
        }
        return candidates.first
    }

    /// A check without an answer says nothing about the language, so it does not count as missing:
    /// transcribing asks again, within its own limit, and gives the reason (AD-407).
    public func isReady() async -> Bool { await isReady(within: AppleSpeechDeadline.readiness) }

    public func isReadyToRecord() async -> Bool { await isReady(within: AppleSpeechDeadline.readinessToRecord) }

    private func isReady(within seconds: TimeInterval) async -> Bool {
        // As before, a cancelled caller still gets the real answer.
        await Task { [sleep] in
            do {
                return try await OperationDeadline.run(seconds: seconds, sleep: sleep) {
                    if let isInstalled = self.isInstalled { return await isInstalled() }
                    return await self.languageIsInstalled()
                }
            } catch {
                AppleSpeechDeadline.log.error("readiness check gave no answer")
                return true
            }
        }.value
    }

    private nonisolated func languageIsInstalled() async -> Bool {
        guard #available(macOS 26, *) else { return false }
        guard let locale = await Self.resolvedLocale(for: localeIdentifier) else { return false }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        return await AssetInventory.status(forModules: [transcriber]) == .installed
    }

    /// `detail` is what the system said, which comes last.
    static func languageMissing(_ detail: String? = nil) -> TranscriberError {
        .providerFailure("Apple Speech", FailureText.adding(detail, to: String(localized: "The language for Apple Speech isn't installed. Connect to the internet, then retry to install it.", bundle: .module)))
    }

    public func prepare() async throws {
        do {
            if let installer { try await installer() } else { try await installLanguage() }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), !FailureText.isOwn(error) else { throw error }
            throw Self.languageMissing(FailureText.detail(error))
        }
    }

    private func installLanguage() async throws {
        guard #available(macOS 26, *) else { throw TranscriberError.appleUnavailable }
        let locale = try await supportedLocale()
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
    }

    public func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        try Task.checkCancellation()
        guard !samples.isEmpty else { throw TranscriberError.emptyAudio }
        let recorded = Double(samples.count) / 16_000
        do {
            // Each call has an analyzer of its own, so one that never ends holds up nothing after it.
            return try await OperationDeadline.run(seconds: AppleSpeechDeadline.transcribing(recordedSeconds: recorded), sleep: sleep) {
                if let recognizer = self.recognizer { return try await recognizer(samples) }
                return try await self.recognize(samples)
            }
        } catch RefinerError.timeout {
            AppleSpeechDeadline.log.error("transcription gave no result, audioSeconds=\(recorded, privacy: .public)")
            throw TranscriberError.appleSpeechTimedOut
        }
    }

    private nonisolated func recognize(_ samples: [Float]) async throws -> Transcript {
        guard #available(macOS 26, *) else { throw TranscriberError.appleUnavailable }
        let started = Date()
        let locale = try await supportedLocale()
        // The `.transcription` preset with each run's confidence and audio time
        // added (AD-190). Attributes annotate the same text; they do not change it.
        let preset = SpeechTranscriber.Preset.transcription
        let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: preset.transcriptionOptions,
                                            reportingOptions: preset.reportingOptions,
                                            attributeOptions: readsConfidence ? preset.attributeOptions.union([.transcriptionConfidence, .audioTimeRange])
                                                                : preset.attributeOptions)
        guard await AssetInventory.status(forModules: [transcriber]) == .installed else {
            guard Self.installsWhenNeeded else { throw TranscriberError.modelNotDownloaded }
            throw Self.languageMissing()
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [transcriber])

        guard let sourceFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false),
              let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw TranscriberError.invalidResponse
        }
        sourceBuffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            sourceBuffer.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) ?? sourceFormat
        try Task.checkCancellation()
        let buffer = try Self.convert(sourceBuffer, to: targetFormat)

        let duration = Double(samples.count) / 16_000
        let collector = Task<(String, [WordConfidence.Token], Bool), Error> { [id] in
            var text = ""
            var isCut = false
            var tokens: [WordConfidence.Token] = []
            DecodeProgress.report?(0)
            for try await result in transcriber.results {
                let passage = String(result.text.characters)
                let cut = LocalASRRecovery.withoutImpossibleRepeat(passage, seconds: Self.seconds(of: result), engine: id)
                text += cut ?? passage
                isCut = isCut || cut != nil
                tokens += Self.tokens(of: result.text)
                // The analyzer takes the whole recording at once and finishes it passage by passage.
                if result.range.end.isNumeric, !Task.isCancelled {
                    DecodeProgress.report?(min(1, max(0, result.range.end.seconds / duration)))
                }
            }
            return (text, tokens, isCut)
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(AnalyzerInput(buffer: buffer))
        continuation.finish()
        defer { collector.cancel() }
        let (text, tokens, isCut) = try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                _ = try await analyzer.analyzeSequence(stream)
                // A cancelled input sequence may return normally. Do not wait
                // for final results from an analysis that has already stopped.
                try Task.checkCancellation()
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                try Task.checkCancellation()
                let (result, tokens, isCut) = try await collector.value
                try Task.checkCancellation()
                return (result.trimmingCharacters(in: .whitespacesAndNewlines), tokens, isCut)
            } catch {
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                if Task.isCancelled { throw CancellationError() }
                throw error
            }
        } onCancel: {
            collector.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        var transcript = Transcript(text: text, language: locale.identifier, engine: id, latencyMs: ms,
                                    adjustments: isCut ? [.repetitionTrimmed] : [])
        transcript.cues = WordConfidence.marked(WordConfidence.words(tokens), engine: id)
        return transcript
    }

    /// The audio a result covers, or zero when it does not say.
    @available(macOS 26, *)
    static func seconds(of result: SpeechTranscriber.Result) -> Double {
        result.range.duration.isNumeric ? result.range.duration.seconds : 0
    }

    /// One token per attributed run: SpeechTranscriber gives each recognized
    /// word (each character in unspaced scripts) its confidence and audio range.
    @available(macOS 26, *)
    static func tokens(of text: AttributedString) -> [WordConfidence.Token] {
        text.runs.map { run in
            // A run without audio (the spaces between words) still ends a word.
            guard let range = run.audioTimeRange, range.start.isNumeric, range.end.isNumeric else {
                return .init(text: " ", start: 0, end: 0, probability: nil)
            }
            return .init(text: String(text[run.range].characters), start: range.start.seconds,
                         end: range.end.seconds, probability: run.transcriptionConfidence)
        }
    }

    /// The Apple Speech locale for a selected speech language. A bare language
    /// takes the Mac's formatting region when the language has a locale there:
    /// en-GB, en-IN, pt-PT, es-MX, fr-CA. English uses a region only where it is
    /// a first or official language (the system knows an en_TW locale for
    /// formatting), so English on a Taiwan Mac stays en-US. Other bare languages
    /// pass through and the OS resolves them (`resolvedLocale`).
    static func locale(forLanguage code: String, region: String? = Locale.current.region?.identifier) -> String? {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        let lowered = normalized.lowercased()
        let country = region.map { $0.uppercased() }.flatMap { $0.count == 2 && $0.allSatisfy({ $0.isASCII && $0.isLetter }) ? $0 : nil }
        switch lowered {
        case "", "auto": return nil
        case "zh": return "zh-TW"
        case "ja": return "ja-JP"
        case "ko": return "ko-KR"
        case "en":
            return country.map { englishRegions.contains($0) ? "en-\($0)" : "en-US" } ?? "en-US"
        default:
            // Preserve all other language/locale requests. The OS resolves supported
            // equivalents below; French must never fall back to a saved Chinese locale.
            if lowered.range(of: "^[a-z]{2,3}$", options: .regularExpression) != nil, let country,
               regionalLocales.contains("\(lowered)_\(country)") {
                return "\(lowered)-\(country)"
            }
            return normalized
        }
    }

    /// Regions whose English Apple Speech can have its own locale.
    static let englishRegions: Set<String> = ["US", "GB", "AU", "CA", "IE", "IN", "NZ", "SG", "ZA", "PH"]

    /// CLDR locales (language_REGION) the system knows, such as en_GB and pt_BR.
    private static let regionalLocales = Set(Locale.availableIdentifiers)

    @available(macOS 26, *)
    private nonisolated func supportedLocale() async throws -> Locale {
        guard let locale = await Self.resolvedLocale(for: localeIdentifier) else {
            throw TranscriberError.providerFailure("Apple Speech", String(localized: "\(SpeechLanguagePolicy.localeName(localeIdentifier)) is unavailable on this Mac. Choose a supported locale in Models.", bundle: .module))
        }
        return locale
    }

    private static func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        if buffer.format == format { return buffer }
        guard let converter = AVAudioConverter(from: buffer.format, to: format) else { throw TranscriberError.invalidResponse }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw TranscriberError.invalidResponse }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .endOfStream; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        if let error { throw error }
        return out
    }
}
