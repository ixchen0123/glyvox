import XCTest
@testable import GlyvoxCore

/// AD-344: the models that replace retiring ones stand beside them. Requests are compared as text
/// against a fake server; the fields come from each provider's API reference, read 2026-12-25.
final class NewCloudSpeechModelTests: XCTestCase {
    private let terms = TranscriptionHints(language: "zh-TW", vocabulary: ["Glyvox", "one two three four five six seven"])

    // MARK: Models from before

    func testEveryEarlierModelStillSendsExactlyTheSameRequests() async throws {
        let before = try CloudRequestBaseline.load()
        let now = try await CloudRequestRecord.beforeNewModels()
        XCTAssertEqual(now.keys.sorted(), before.keys.sorted())
        for (name, request) in before { XCTAssertEqual(now[name], request, name) }
    }

    // MARK: Requests

    func testSonioxV6ChangesOnlyTheNameAndPairsWithItsOwnLiveModel() async throws {
        let before = try CloudRequestBaseline.load()
        for (name, hints) in CloudRequestRecord.hints {
            let file = try await CloudRequestRecord.transcription(.soniox, "stt-async-v6", hints)
            XCTAssertEqual(file.replacingOccurrences(of: "stt-async-v6", with: "stt-async-v5"), before["soniox/stt-async-v5, \(name)"])
            let live = try await CloudRequestRecord.live(.soniox, "stt-async-v6", hints)
            XCTAssertTrue(live.contains("stt-rt-v6") && live.contains("becomes the transcript: true"), live)
            XCTAssertEqual(live.replacingOccurrences(of: "-v6", with: "-v5"), before["soniox/stt-async-v5, \(name), live"])
        }
    }

    func testScribeV3AndGeminiTranscribe1ChangeOnlyTheirNames() async throws {
        let before = try CloudRequestBaseline.load()
        for (kind, new, old, live, oldLive) in [(ASRProviderKind.elevenLabs, "scribe_v3", "scribe_v2", "scribe_v3_live", "scribe_v2_realtime"),
                                                (.gemini, "gemini-transcribe-1", "gemini-3.5-transcribe", "gemini-transcribe-live-1", "gemini-3.5-transcribe-live")] {
            for (name, hints) in CloudRequestRecord.hints {
                let file = try await CloudRequestRecord.transcription(kind, new, hints)
                XCTAssertTrue(file.contains(new), file)
                XCTAssertEqual(file.replacingOccurrences(of: new, with: old), before["\(kind.rawValue)/\(old), \(name)"])
                let stream = try await CloudRequestRecord.live(kind, new, hints)
                XCTAssertTrue(stream.contains(live) && stream.contains("becomes the transcript: false"), stream)
                XCTAssertEqual(stream.replacingOccurrences(of: live, with: oldLive).replacingOccurrences(of: new, with: old),
                               before["\(kind.rawValue)/\(old), \(name), live"])
            }
        }
    }

    func testVoxtral3IsAFixedVersionAndTakesCantonese() async throws {
        let before = try CloudRequestBaseline.load()
        for (name, hints) in CloudRequestRecord.hints {
            let file = try await CloudRequestRecord.transcription(.mistral, "voxtral-mini-transcribe-3-0", hints)
            XCTAssertEqual(file.replacingOccurrences(of: "voxtral-mini-transcribe-3-0", with: "voxtral-mini-latest"),
                           before["mistral/voxtral-mini-latest, \(name)"])
            let live = try await CloudRequestRecord.live(.mistral, "voxtral-mini-transcribe-3-0", hints)
            XCTAssertTrue(live.contains("model=voxtral-mini-transcribe-realtime-3-0") && live.contains("becomes the transcript: false"), live)
        }
        func language(_ model: String, _ code: String) throws -> String? {
            let provider = MistralStreaming(hints: .init(language: code), engineID: "m", batchModel: model)
            let session = try XCTUnwrap(provider.startFrames().first?.jsonObject?["session"] as? [String: Any])
            return session["language"] as? String
        }
        XCTAssertEqual(try language("voxtral-mini-transcribe-3-0", "yue"), "yue")
        XCTAssertNil(try language("voxtral-mini-latest", "yue"))
        // Mistral does not name its 46 real-time languages, so one it is not known to take is left out.
        XCTAssertNil(try language("voxtral-mini-transcribe-3-0", "lb"))
        XCTAssertEqual(try SpeechLanguagePolicy.resolve(ASRConfig(kind: .mistral, model: "voxtral-mini-transcribe-3-0", language: "lb")).language, "lb")
        XCTAssertThrowsError(try SpeechLanguagePolicy.resolve(ASRConfig(kind: .mistral, model: "voxtral-mini-transcribe-3-0", language: "sw")))
    }

    func testAssemblyAISTT37SendsOnlyFieldsItTakes() throws {
        let engine = AssemblyAITranscriber(model: "assemblyai-stt-3-7", apiKey: "key")
        func payload(_ hints: TranscriptionHints) throws -> NSDictionary { try engine.payload(audioURL: "a", hints: hints) as NSDictionary }
        XCTAssertEqual(try payload(.init()), ["audio_url": "a", "speech_models": ["assemblyai-stt-3-7"], "disfluencies": false, "language_detection": true])
        XCTAssertEqual(try payload(terms), ["audio_url": "a", "speech_models": ["assemblyai-stt-3-7"], "disfluencies": false,
                                            "language_codes": ["en", "zh"], "keyterms_prompt": ["Glyvox"]])
        XCTAssertEqual(try payload(.init(language: "en"))["language_codes"] as? [String], ["en"])
        XCTAssertEqual(try payload(.init(language: "yue"))["language_codes"] as? [String], ["en", "yue"])
        // AssemblyAI would send a language this model lacks to another one.
        XCTAssertThrowsError(try payload(.init(language: "pl")))
    }

    /// The field alone raises the price, so it is never there without terms.
    func testVocabularySettingKeepsTheTermsAndTheirPriceOutOfSTT37Only() throws {
        var off = terms
        off.biasOnDeviceSpeech = false
        let long = TranscriptionHints(vocabulary: ["one two three four five six seven"])
        for hints in [off, long, .init()] {
            XCTAssertNil(try AssemblyAITranscriber(model: "assemblyai-stt-3-7", apiKey: "key").payload(audioURL: "", hints: hints)["keyterms_prompt"])
            XCTAssertFalse(AssemblyAIStreaming(batchModel: "assemblyai-stt-3-7", hints: hints, engineID: "a").queryItems.contains { $0.name == "keyterms_prompt" })
        }
        // The setting has never applied to the other online models.
        XCTAssertEqual(try AssemblyAITranscriber(apiKey: "key").payload(audioURL: "", hints: off)["keyterms_prompt"] as? [String], ["Glyvox"])
        XCTAssertEqual(try GeminiTranscriber(model: "gemini-transcribe-1", apiKey: "key").payload(fileURI: "", hints: off) as NSDictionary,
                       try GeminiTranscriber(model: "gemini-transcribe-1", apiKey: "key").payload(fileURI: "", hints: terms) as NSDictionary)
    }

    func testAssemblyAISTT37LiveTextIsTheNoteTakingModelAndOnlyShown() async throws {
        func items(_ hints: TranscriptionHints) throws -> [String: String] {
            let config = ASRConfig(kind: .assemblyAI, model: "assemblyai-stt-3-7", language: hints.language ?? "")
            let provider = try XCTUnwrap(CloudStreaming.provider(for: config, hints: hints) as? AssemblyAIStreaming)
            XCTAssertFalse(provider.matchesBatchModel)
            return Dictionary(uniqueKeysWithValues: provider.queryItems.map { ($0.name, $0.value ?? "") })
        }
        let base = ["speech_model": "assemblyai-stt-3-7-realtime", "encoding": "pcm_s16le", "sample_rate": "16000", "language_detection": "true"]
        XCTAssertEqual(try items(.init()), base)
        XCTAssertEqual(try items(terms), base.merging(["language_codes": #"["zh"]"#, "keyterms_prompt": #"["Glyvox"]"#]) { $1 })
    }
}
