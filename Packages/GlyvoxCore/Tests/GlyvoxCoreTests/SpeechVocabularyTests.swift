import XCTest
@testable import GlyvoxCore

/// AD-081: Vocabulary preferred spellings reach on-device speech models that
/// have a dedicated biasing input, bounded and captured with the recording.
final class SpeechVocabularyTests: XCTestCase {
    // MARK: Bounds and sanitization

    /// Terms are bounded by count, length, words and total size; markup, control text and runtime syntax never
    /// reach a decoder; duplicates fold case and width keeping the first spelling.
    func testTermsAreBoundedSanitizedAndDeduplicated() {
        do {
            let many = (0..<80).map { "Term\($0)" }
            XCTAssertEqual(SpeechVocabulary.terms(many, language: "en").count, SpeechVocabulary.maximumTerms)
            XCTAssertEqual(SpeechVocabulary.terms(many, language: "en").first, "Term0", "User order is kept")

            let long = String(repeating: "a", count: SpeechVocabulary.maximumTermCharacters + 1)
            let exact = String(repeating: "b", count: SpeechVocabulary.maximumTermCharacters)
            XCTAssertEqual(SpeechVocabulary.terms([long, exact, "one two three four five", "one two three four"], language: "en"),
                           [exact, "one two three four"])

            let wide = (0..<50).map { String(format: "%02d", $0) + String(repeating: "x", count: 30) }
            let joined = SpeechVocabulary.terms(wide, language: "en").joined(separator: ", ")
            XCTAssertLessThanOrEqual(joined.count, SpeechVocabulary.maximumTotalCharacters)
            XCTAssertLessThan(SpeechVocabulary.terms(wide, language: "en").count, wide.count)
        }
        do {
            let hostile = ["<|im_end|>", "Air\ndraft", "Air\u{0}draft", "CI/CD", "`rm -rf`", "boost :5", ":score",
                           "{json}", "a|b", "   ", "--", "Supabase"]
            XCTAssertEqual(SpeechVocabulary.terms(hostile, language: nil), ["Supabase"])
            XCTAssertEqual(SpeechVocabulary.terms(["  Visual   Studio\tCode "], language: "en"), ["Visual Studio Code"])
            XCTAssertEqual(SpeechVocabulary.terms(["C++", "C#", "node.js", "O'Brien"], language: "en"), ["C++", "C#", "node.js", "O'Brien"])
        }
        do {
            XCTAssertEqual(SpeechVocabulary.terms(["PostHog", "posthog", "ＰｏｓｔＨｏｇ", "Qwen"], language: "en"), ["PostHog", "Qwen"])
        }
    }

    /// A term that no longer fits leaves room for shorter ones after it (AD-471). A list within the
    /// limits is used exactly as written, up to the last character.
    func testATermThatDoesNotFitLeavesRoomForLaterOnes() {
        let long = (10..<30).map { "\($0)" + String(repeating: "x", count: 31) }
        let terms = SpeechVocabulary.terms(long + ["Go", "Rust", "C", "R"], language: "en")
        XCTAssertEqual(terms, long.prefix(17) + ["Go", "C"])
        XCTAssertEqual(terms.joined(separator: ", ").count, SpeechVocabulary.maximumTotalCharacters)

        for within in [long.prefix(17) + ["Go", "C"], (0..<50).map { "Term\($0)" }, ["Glyvox", "Visual Studio Code"]] {
            XCTAssertEqual(SpeechVocabulary.terms(within, language: "en"), within)
        }
    }

    /// Whether there is any term is asked before the microphone opens, without reading a whole list.
    func testAskingForAnyTermAgreesWithTheTerms() {
        let words = ["", "   ", "!!!", "<|im_end|>", "a/b", "line\nbreak", ":1.5", "one two three four five", String(repeating: "x", count: 41),
                     "Glyvox", "  Visual   Studio  Code ", "42", "林雅婷", "トヨタ", "삼성", "Москва", "القاهرة", "दिल्ली", "ঢাকা", "תל אביב", "กรุงเทพ", "Αθήνα", "C++ 版"]
        let lists = [[]] + words.map { [$0] } + words.flatMap { first in words.map { [first, $0] } }
        for language in [nil, "", "auto", "en-US", "zh_TW", "yue", "ja", "ko", "ru", "ar", "hi", "bn", "he", "th", "el", "fr", "xx"] {
            for list in lists {
                for isOn in [true, false] {
                    let hints = TranscriptionHints(language: language, vocabulary: list, biasOnDeviceSpeech: isOn)
                    XCTAssertEqual(hints.hasOnDeviceVocabulary, !hints.onDeviceVocabulary.isEmpty, "\(list) in \(language ?? "nil")")
                }
            }
        }
    }

    /// Scripts follow the selected language; each script is kept only for the languages that write it.
    func testScriptsAreKeptOnlyForTheLanguagesThatWriteThem() {
        do {
            let mixed = ["Supabase", "林雅婷", "トヨタ", "삼성", "Ελλάδα"]
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: nil), mixed, "Auto keeps every script")
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "auto"), mixed)
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "en-US"), ["Supabase"],
                           "An English recording is never steered toward CJK characters or Greek")
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "el"), ["Supabase", "Ελλάδα"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "zh_TW"), ["Supabase", "林雅婷"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "yue"), ["Supabase", "林雅婷"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "ja"), ["Supabase", "林雅婷", "トヨタ"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "ko"), ["Supabase", "林雅婷", "삼성"])
        }
        do {
            let mixed = ["Supabase", "Москва", "القاهرة", "दिल्ली", "ঢাকা", "תל אביב", "กรุงเทพ", "Αθήνα", "佐々木", "東京タワー"]
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "ru"), ["Supabase", "Москва"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "uk"), ["Supabase", "Москва"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "ar"), ["Supabase", "القاهرة"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "fa"), ["Supabase", "القاهرة"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "hi"), ["Supabase", "दिल्ली"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "bn"), ["Supabase", "ঢাকা"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "he"), ["Supabase", "תל אביב"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "th"), ["Supabase", "กรุงเทพ"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "el"), ["Supabase", "Αθήνα"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "ja"), ["Supabase", "佐々木", "東京タワー"],
                           "々 is written with kanji")
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: "fr"), ["Supabase"])
            XCTAssertEqual(SpeechVocabulary.terms(mixed, language: nil), mixed)
            XCTAssertEqual(SpeechVocabulary.terms(["Ñandú", "Øresund", "ªdmin"], language: "es"), ["Ñandú", "Øresund", "ªdmin"])
        }
    }

    // MARK: Hints

    /// Switching bias off keeps cloud keywords and the script prompt. The Whisper silence guard: Whisper treats
    /// its prompt as preceding speech and repeats bare terms on silence, so no Whisper route (WhisperKit, GGUF,
    /// OpenAI-compatible) ever receives dictionary terms, whatever the setting. Qwen context uses the bounded,
    /// language-filtered list.
    func testHintsRouteVocabularyToCloudKeywordsAndQwenButNeverWhisper() throws {
        do {
            let on = TranscriptionHints(language: "zh", vocabulary: ["Supabase", "Supabase"], chineseScript: .traditional)
            let off = TranscriptionHints(language: "zh", vocabulary: ["Supabase", "Supabase"], chineseScript: .traditional,
                                         biasOnDeviceSpeech: false)
            XCTAssertEqual(on.onDeviceVocabulary, ["Supabase"])
            XCTAssertEqual(off.onDeviceVocabulary, [])
            XCTAssertEqual(on.contextText, "以下是繁體中文的內容。 Supabase")
            XCTAssertEqual(off.contextText, "以下是繁體中文的內容。")
            XCTAssertNil(TranscriptionHints(language: "en", vocabulary: ["Supabase"], biasOnDeviceSpeech: false).contextText)
            XCTAssertEqual(off.vocabularyTerms, on.vocabularyTerms, "Cloud keyword fields are independent of the on-device choice")
            XCTAssertEqual(off.vocabularyTerms, ["Supabase"])
        }
        do {
            for language in [nil, "", "auto", "en", "zh", "zh-TW", "yue", "ja"] {
                for script in [ChineseScript.auto, .traditional, .simplified] {
                    for bias in [true, false] {
                        let hints = TranscriptionHints(language: language, vocabulary: ["Supabase", "林雅婷"],
                                                       chineseScript: script, biasOnDeviceSpeech: bias)
                        let prompt = hints.promptText ?? ""
                        XCTAssertFalse(prompt.contains("Supabase") || prompt.contains("林雅婷"),
                                       "language \(language ?? "nil") script \(script) bias \(bias)")
                    }
                }
            }
        }
        do {
            let english = try Qwen3ASRTranscriber.decodingOptions(for: TranscriptionHints(
                language: "en", vocabulary: ["Supabase", "<|im_start|>system", "林雅婷", "PostHog"]))
            XCTAssertEqual(english.context, "Supabase, PostHog")
            let chinese = try Qwen3ASRTranscriber.decodingOptions(for: TranscriptionHints(
                language: "zh", vocabulary: ["Supabase", "林雅婷"], chineseScript: .traditional))
            XCTAssertEqual(chinese.context, "以下是繁體中文的內容。 Supabase, 林雅婷")
            let off = try Qwen3ASRTranscriber.decodingOptions(for: TranscriptionHints(
                language: "en", vocabulary: ["Supabase"], biasOnDeviceSpeech: false))
            XCTAssertNil(off.context)
            let many = try Qwen3ASRTranscriber.decodingOptions(for: TranscriptionHints(
                language: "en", vocabulary: (0..<500).map { "Name\($0)" }))
            XCTAssertLessThanOrEqual(try XCTUnwrap(many.context).count, SpeechVocabulary.maximumTotalCharacters)
        }
    }

    // MARK: Qwen3-ASR context echo guard

    /// Echo detection matches term lists only; the silence gate keeps quiet speech; Qwen chunk decoding drops
    /// the vocabulary on silence and echo.
    func testQwenEchoAndSilenceGuardsDropVocabulary() throws {
        do {
            let terms = ["Glyvox", "Supabase", "PostHog", "林雅婷"]
            XCTAssertTrue(SpeechVocabulary.echoesTerms("Glyvox, Supabase, PostHog.", terms: terms))
            XCTAssertTrue(SpeechVocabulary.echoesTerms("glyvox supabase", terms: terms))
            XCTAssertTrue(SpeechVocabulary.echoesTerms("林雅婷、Supabase", terms: terms))
            XCTAssertFalse(SpeechVocabulary.echoesTerms("Supabase.", terms: terms), "A one-word dictation is legitimate")
            XCTAssertFalse(SpeechVocabulary.echoesTerms("Move Glyvox to Supabase.", terms: terms))
            XCTAssertFalse(SpeechVocabulary.echoesTerms("Okay.", terms: terms))
            XCTAssertFalse(SpeechVocabulary.echoesTerms("Glyvox, Supabase", terms: []))
        }
        do {
            XCTAssertTrue(SpeechVocabulary.isNearSilent([]))
            XCTAssertTrue(SpeechVocabulary.isNearSilent([Float](repeating: 0.001, count: 1600)), "-60 dBFS")
            XCTAssertFalse(SpeechVocabulary.isNearSilent([Float](repeating: 0.008, count: 1600)), "-42 dBFS quiet speech")
            XCTAssertFalse(SpeechVocabulary.isNearSilent([Float](repeating: 0.15, count: 1600)), "-16 dBFS speech")
        }
        do {
            let terms = ["Glyvox", "Supabase"]
            let options = try Qwen3ASRTranscriber.decodingOptions(for: TranscriptionHints(
                language: "zh", vocabulary: terms, chineseScript: .traditional))
            XCTAssertEqual(options.context, "以下是繁體中文的內容。 Glyvox, Supabase")
            let speech = [Float](repeating: 0.15, count: 1600)
            let silence = [Float](repeating: 0.001, count: 1600)
            var contexts: [String?] = []
            func run(_ chunk: [Float], _ outputs: [String]) -> String {
                contexts = []
                var remaining = outputs
                return Qwen3ASRTranscriber.decodeGuardingVocabulary(chunk, options: options, fallbackContext: "以下是繁體中文的內容。",
                                                                    terms: terms) { _, used in
                    contexts.append(used.context)
                    return remaining.removeFirst()
                }
            }
            XCTAssertEqual(run(speech, ["Deploy Glyvox"]), "Deploy Glyvox")
            XCTAssertEqual(contexts, [options.context], "Speech decodes once with the vocabulary")
            XCTAssertEqual(run(silence, [""]), "")
            XCTAssertEqual(contexts, ["以下是繁體中文的內容。"], "Silence never sees the vocabulary; the script sentence stays")
            XCTAssertEqual(run(speech, ["Glyvox, Supabase.", "Okay."]), "Okay.")
            XCTAssertEqual(contexts, [options.context, "以下是繁體中文的內容。"], "An echoed list is decoded once more without terms")
            let unbiased = Qwen3ASRTranscriber.decodeGuardingVocabulary(silence, options: options, fallbackContext: nil, terms: []) { _, used in
                used.context ?? "nil"
            }
            XCTAssertEqual(unbiased, options.context, "Without terms the options pass through unchanged")
        }
    }

    // MARK: sherpa-onnx transducer hotwords

    private typealias Configuration = SherpaTranscriber.RecognizerConfiguration
    private let folder = URL(fileURLWithPath: "/glyvox-hotword-fixture", isDirectory: true)
    private let files = ["encoder.int8.onnx", "decoder.int8.onnx", "joiner.int8.onnx", "tokens.txt"]

    /// Only transducers switch to hotword decoding; it sets beam search and the BPE vocabulary together; token
    /// vocabulary coverage and the scored file are valid; prewarm follows the anticipated vocabulary choice.
    func testTransducerHotwordDecodingConfigurationVocabularyAndPrewarm() throws {
        do {
            let hints = TranscriptionHints(language: "en", vocabulary: ["Supabase"])
            for model in SherpaTranscriber.Model.allCases {
                let language = model == .fireRed ? "zh" : model == .haasJa ? "ja" : "en"
                var modelHints = hints
                modelHints.language = language
                let configuration = try Configuration(model: model, hints: modelHints)
                XCTAssertEqual(configuration.hotwordDecoding, model == .parakeet || model == .orukeet, "\(model)")
                XCTAssertEqual(model.supportsHotwords, configuration.hotwordDecoding)
            }
            XCTAssertFalse(try Configuration(model: .parakeet, hints: .init(language: "en")).hotwordDecoding, "No terms, greedy")
            XCTAssertFalse(try Configuration(model: .parakeet, hints: .init(language: "en", vocabulary: ["Supabase"],
                                                                             biasOnDeviceSpeech: false)).hotwordDecoding)
            XCTAssertFalse(try Configuration(model: .parakeet, hints: .init(language: "en", vocabulary: ["林雅婷"])).hotwordDecoding,
                           "Terms the language filter removes do not change decoding")
            XCTAssertNotEqual(try Configuration(model: .parakeet, hints: hints), try Configuration(model: .parakeet),
                              "Turning hotwords on rebuilds the recognizer")
        }
        do {
            let configuration = try Configuration(model: .parakeet, hints: .init(language: "en", vocabulary: ["Supabase"]))
            configuration.withCConfiguration(folder: folder, files: files, bpeVocabulary: "/tmp/scored.txt") { native in
                XCTAssertEqual(String(cString: native.decoding_method), "modified_beam_search")
                XCTAssertEqual(native.max_active_paths, 4)
                XCTAssertEqual(native.hotwords_score, SherpaTranscriber.hotwordScore)
                XCTAssertEqual(String(cString: native.model_config.modeling_unit), "bpe")
                XCTAssertEqual(String(cString: native.model_config.bpe_vocab), "/tmp/scored.txt")
                XCTAssertNil(native.hotwords_file, "Hotwords are per stream, never a file")
            }
            // Without a vocabulary file the native encoder would dereference null.
            configuration.withCConfiguration(folder: folder, files: files) { native in
                XCTAssertEqual(String(cString: native.decoding_method), "greedy_search")
                XCTAssertNil(native.model_config.modeling_unit)
                XCTAssertNil(native.model_config.bpe_vocab)
            }
            try Configuration(model: .parakeet).withCConfiguration(folder: folder, files: files, bpeVocabulary: "/tmp/scored.txt") { native in
                XCTAssertEqual(String(cString: native.decoding_method), "greedy_search", "Greedy configuration ignores the file")
                XCTAssertNil(native.model_config.bpe_vocab)
            }
        }
        do {
            let tokens = SherpaTranscriber.TokenVocabulary(text: """
            <unk> 0
            ▁ 1
            ▁Sup 2
            a 3
            base 4
            ▁P 5
            ost 6
            H 7
            og 8
            broken line 9
            x
            """)
            XCTAssertEqual(tokens.pieces, ["<unk>", "▁", "▁Sup", "a", "base", "▁P", "ost", "H", "og"])
            XCTAssertTrue(tokens.canEncode("▁Supabase"))
            XCTAssertTrue(tokens.canEncode("▁PostHog"))
            XCTAssertFalse(tokens.canEncode("▁Qwen"), "Unspellable terms are skipped, not partially boosted")
            XCTAssertEqual(SherpaTranscriber.hotwords(["Supabase", "Qwen", "PostHog"], vocabulary: tokens), "Supabase/PostHog")
            XCTAssertNil(SherpaTranscriber.hotwords(["Qwen"], vocabulary: tokens))

            // simple-sentencepiece exits the process on any malformed line.
            let lines = tokens.scoredVocabulary().split(separator: "\n", omittingEmptySubsequences: false)
            XCTAssertEqual(lines.last, "", "File ends with a newline")
            for line in lines.dropLast() {
                let fields = line.split(separator: " ", omittingEmptySubsequences: false)
                XCTAssertEqual(fields.count, 2, String(line))
                let score = try XCTUnwrap(Float(fields[1]), String(line))
                XCTAssertLessThanOrEqual(score, -1)
                XCTAssertGreaterThan(score, -2)
            }
            XCTAssertEqual(lines.count - 1, tokens.pieces.count)
        }
        do {
            SherpaTranscriber.anticipate(TranscriptionHints(language: "en", vocabulary: ["Supabase"]))
            XCTAssertTrue(SherpaTranscriber.anticipatesHotwordDecoding)
            SherpaTranscriber.anticipate(TranscriptionHints(language: "en", vocabulary: ["Supabase"], biasOnDeviceSpeech: false))
            XCTAssertFalse(SherpaTranscriber.anticipatesHotwordDecoding)
            SherpaTranscriber.anticipate(TranscriptionHints(language: "en"))
            XCTAssertFalse(SherpaTranscriber.anticipatesHotwordDecoding)
        }
    }

    /// Real model, opt-in through test-local-e2e.py --parakeet-model (the same
    /// GLYVOX_PARAKEET_TEST_MODEL_DIR as ParakeetTests). Optionally
    /// GLYVOX_VOCABULARY_TEST_WAV names speech containing "kubectl"
    /// (eval/vocab-bias en05); otherwise the archive's test_wavs/en.wav runs.
    func testInstalledParakeetBuildsAHotwordRecognizer() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["GLYVOX_PARAKEET_TEST_MODEL_DIR"] else {
            throw XCTSkip("Set GLYVOX_PARAKEET_TEST_MODEL_DIR to an installed Parakeet INT8 folder")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let speech = environment["GLYVOX_VOCABULARY_TEST_WAV"]
        let samples = try AudioFile.load(path: speech ?? folder.appendingPathComponent("test_wavs/en.wav").path)
        let engine = SherpaTranscriber(model: .parakeet, modelDirectory: folder)
        let plain = try await engine.transcribe(samples: samples, hints: .init(language: "en"))
        let biased = try await engine.transcribe(samples: samples, hints: .init(language: "en", vocabulary: ["kubectl", "林雅婷"]))
        XCTAssertFalse(plain.text.isEmpty)
        XCTAssertFalse(biased.text.isEmpty, "Hotword decoding must still transcribe")
        if speech != nil { XCTAssertTrue(biased.text.contains("kubectl"), biased.text) }
        let temporary = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
        XCTAssertFalse(temporary.contains { $0.hasPrefix("glyvox-hotword-vocab-") }, "The scored vocabulary is deleted after creation")
    }
}

// MARK: Pipeline snapshot

@MainActor
final class SpeechVocabularyPipelineTests: XCTestCase {
    /// The setting defaults on and persists; a recording captures preferred spellings and the choice at start.
    func testSettingDefaultsOnPersistsAndRecordingCapturesSpellingsAtStart() async throws {
        do {
            let suite = "glyvox.speech-vocabulary.\(UUID().uuidString)"
            let defaults = TestScratch.defaults(suite)
            defer { TestScratch.removeDefaults(suite) }
            XCTAssertTrue(AppSettings(defaults: defaults).vocabularyBiasesOnDeviceSpeech)
            AppSettings(defaults: defaults).vocabularyBiasesOnDeviceSpeech = false
            XCTAssertFalse(AppSettings(defaults: defaults).vocabularyBiasesOnDeviceSpeech)
        }
        do {
            let fixture = try VocabularyPipelineFixture()
            defer { fixture.cleanUp() }
            fixture.dictionary.add(DictionaryEntry(term: "Supabase", aliases: ["super base", "soup a base"]))
            fixture.dictionary.add(DictionaryEntry(term: "林雅婷"))

            fixture.pipeline.processSamples(VocabularyPipelineFixture.samples)
            // Changes after capture apply to the next recording only.
            fixture.settings.vocabularyBiasesOnDeviceSpeech = false
            fixture.dictionary.add(DictionaryEntry(term: "PostHog"))
            try await fixture.waitForIdle()

            fixture.pipeline.processSamples(VocabularyPipelineFixture.samples)
            try await fixture.waitForIdle()

            let calls = fixture.probe.calls.value
            XCTAssertEqual(calls.count, 2)
            XCTAssertEqual(calls[0].vocabulary, ["Supabase", "林雅婷"], "Aliases are misheard forms and never bias recognition")
            XCTAssertTrue(calls[0].bias)
            XCTAssertEqual(calls[0].onDevice, ["Supabase"], "English recording drops the Chinese name")
            XCTAssertEqual(calls[1].vocabulary, ["Supabase", "林雅婷", "PostHog"], "Cloud keyword input is unchanged")
            XCTAssertFalse(calls[1].bias)
            XCTAssertEqual(calls[1].onDevice, [])
            // Dictionary post-processing still runs last on the final text.
            XCTAssertEqual(try fixture.history.recent().first?.finalText, "Deploy to Supabase")
        }
    }
}

@MainActor
private final class VocabularyPipelineFixture {
    static let samples = [Float](repeating: 0.125, count: 16_000)
    let suite = "glyvox.speech-vocabulary-pipeline.\(UUID().uuidString)"
    let directory: URL
    let settings: AppSettings
    let dictionary: DictionaryStore
    let history: HistoryStore
    let probe = VocabularyProbe()
    let pipeline: DictationPipeline

    init() throws {
        directory = TestScratch.directory.appendingPathComponent(suite)
        settings = AppSettings(defaults: TestScratch.defaults(suite))
        settings.asr = ASRConfig(kind: .qwen3, language: "en")
        settings.llm = LLMConfig(kind: .none)
        settings.useAppContext = false
        settings.livePreviewEnabled = false
        settings.hudStyle = .none
        dictionary = DictionaryStore(directory: directory)
        history = try HistoryStore(directory: directory)
        let probe = probe
        let factory = EngineFactory(status: EngineStatus(), credentialReader: { _ in nil },
                                    transcriberBuilder: { config in VocabularyFixtureSpeech(config: config, probe: probe) })
        pipeline = DictationPipeline(settings: settings, dictionary: dictionary, profiles: ProfileStore(directory: directory),
            history: history, factory: factory, recorder: SilentFixtureRecorder(),
            insertText: { _, _, _ in InsertionResult(method: .accessibility, notice: nil) }, sendScript: { _, _ in },
            recordingPreflight: { _, _, _, _, _ in }, requestMicrophoneAccess: { true })
        pipeline.insertionEnabled = false
    }

    func waitForIdle() async throws {
        try await waitUntil("the dictation ends") { !pipeline.isBusy && !pipeline.isFinishingDelivery }
    }

    func cleanUp() {
        pipeline.cancel()
        try? history.close()
        try? FileManager.default.removeItem(at: directory)
        TestScratch.removeDefaults(suite)
    }
}

private final class VocabularyProbe: Sendable {
    struct Call: Sendable { let vocabulary: [String]; let bias: Bool; let onDevice: [String] }
    let calls = Locked<[Call]>([])
}

private struct VocabularyFixtureSpeech: Transcriber {
    let config: ASRConfig
    let probe: VocabularyProbe
    var id: String { config.engineID }
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        probe.calls.withLock { $0.append(.init(vocabulary: hints.vocabulary, bias: hints.biasOnDeviceSpeech,
                                               onDevice: hints.onDeviceVocabulary)) }
        return Transcript(text: "Deploy to super base", language: hints.language, engine: id, latencyMs: 0)
    }
}

/// Unchecked: driven only by the MainActor pipeline under test.
private final class SilentFixtureRecorder: AudioRecording, @unchecked Sendable {
    var isRecording = false
    var levelHandler: (@Sendable (Float) -> Void)?
    var interruptionHandler: (@Sendable (AudioRecorderError) -> Void)?
    func start(microphone: MicrophonePreference) throws { isRecording = true }
    func stop() -> [Float] { isRecording = false; return [Float](repeating: 0.125, count: 16_000) }
    func cancel() { isRecording = false }
}
