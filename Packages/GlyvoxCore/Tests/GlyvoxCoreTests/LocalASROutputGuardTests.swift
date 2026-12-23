import XCTest
@testable import GlyvoxCore

/// AD-082: synthetic engine outputs for the local speech output guards.
final class LocalASROutputGuardTests: XCTestCase {
    private let qwen = ASRConfig(kind: .qwen3)
    private let whisper = ASRConfig(kind: .whisperKit)
    private let zhEnUser = LocalASROutputGuard.Policy(expectedLanguages: ["en", "zh"])
    /// Two seconds of a 440 Hz tone at -14 dBFS: audible, not silent.
    private let audible = (0..<32_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 16_000) * 0.2) }

    func testDecodeBudgetScalesAndRepeatsAreNeverCutByTheirTextAlone() async throws {
        // The Qwen token budget scales with chunk duration.
        do {
            XCTAssertEqual(LocalASRDecodeBudget.qwenMaxTokens(sampleCount: 0), 48)
            XCTAssertEqual(LocalASRDecodeBudget.qwenMaxTokens(sampleCount: 16_000), 64)
            // The 3.2 s clip that looped to 1,024 tokens now stops near 100.
            XCTAssertEqual(LocalASRDecodeBudget.qwenMaxTokens(sampleCount: 51_200), 100)
            XCTAssertEqual(LocalASRDecodeBudget.qwenMaxTokens(sampleCount: 25 * 16_000), 448)
            XCTAssertEqual(LocalASRDecodeBudget.qwenMaxTokens(sampleCount: 600 * 16_000), 1024)
            // Fast measured speech (about 9 tokens/s plus the language prefix) keeps headroom.
            for seconds in [2.5, 5.0, 15.0, 25.0] {
                XCTAssertGreaterThan(Double(LocalASRDecodeBudget.qwenMaxTokens(sampleCount: Int(seconds * 16_000))), seconds * 9 + 6 + 20)
            }
        }

        // A long repeat is found and can be cut to the copies that were heard.
        do {
            func repeats(_ text: String) -> Int? { TranscriptRepetition.loop(in: TranscriptRepetition.units(text))?.repeats }
            let looped = "是爸爸在" + String(repeating: "克里", count: 60)
            XCTAssertEqual(repeats(looped), 60)
            XCTAssertEqual(TranscriptRepetition.keeping(1, in: looped), "是爸爸在克里")
            XCTAssertEqual(TranscriptRepetition.keeping(3, in: looped), "是爸爸在克里克里克里")
            XCTAssertEqual(TranscriptRepetition.keeping(60, in: looped), looped)
            let words = "we need to " + Array(repeating: "push the button", count: 9).joined(separator: " ") + " now"
            XCTAssertEqual(TranscriptRepetition.keeping(1, in: words), "we need to push the button now")
            XCTAssertEqual(TranscriptRepetition.keeping(2, in: "I am sorry, " + String(repeating: "I am sorry, ", count: 5) + "bye"),
                           "I am sorry, I am sorry, bye")
        }

        // Ordinary emphasis is not even checked.
        do {
            for text in ["對對對，我知道", "哈哈哈哈哈哈", "no no no no, not that one", "一個一個慢慢來", "謝謝謝謝",
                         "我覺得我覺得這個可以", "very very very good", "記得把 Docker Image Push 到 Registry。",
                         "cancel cancel cancel cancel cancel cancel cancel"] {
                XCTAssertNil(TranscriptRepetition.loop(in: TranscriptRepetition.units(text)), text)
            }
        }

        // AD-271: the guard has only the text, which cannot show what was said, so it cuts nothing.
        do {
            let said = "對不起，對不起，對不起，對不起，我遲到了。"
            let engine = ScriptedSpeech(id: "sherpa:senseVoiceMultilingual", outputs: ["zh": said])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(language: "zh"),
                                                                  config: qwen, policy: zhEnUser)
            XCTAssertEqual(result.text, said)
            XCTAssertEqual(result.adjustments, [])
        }
    }

    func testScriptsExpectedLanguagesAndHallucinationPhrasesCoverEveryLanguage() {
        // The script profile flags languages outside the user's languages.
        do {
            let expected: Set<String> = ["en", "zh"]
            XCTAssertTrue(ScriptProfile("Забавно, що вони так добре використовують свої власні слова.").isImplausible(expected: expected))
            XCTAssertTrue(ScriptProfile("これは日本語の文章です").isImplausible(expected: expected))
            XCTAssertTrue(ScriptProfile("안녕하세요 반갑습니다").isImplausible(expected: expected))
            XCTAssertFalse(ScriptProfile("我等一下把 PR merge 到 main branch").isImplausible(expected: expected))
            XCTAssertFalse(ScriptProfile("Please merge the pull request.").isImplausible(expected: expected))
            XCTAssertFalse(ScriptProfile("これは日本語の文章です").isImplausible(expected: ["en", "ja"]))
            XCTAssertFalse(ScriptProfile("Привет").isImplausible(expected: ["ru", "en"]))
            XCTAssertFalse(ScriptProfile("12345 !!!").isImplausible(expected: expected))
        }

        // Expected languages follow the system preference and always include English.
        do {
            XCTAssertEqual(LocalASROutputGuard.expectedLanguages(preferred: ["en-TW", "zh-Hant-TW"]), ["en", "zh"])
            XCTAssertEqual(LocalASROutputGuard.expectedLanguages(preferred: ["zh-Hant-TW"]), ["zh", "en"])
            XCTAssertEqual(LocalASROutputGuard.expectedLanguages(preferred: ["zh-Hant-HK", "ja-JP"]), ["yue", "zh", "ja", "en"])
            XCTAssertEqual(LocalASROutputGuard.expectedLanguages(preferred: ["not a locale!"]), ["en"])
        }

        // Every non-Latin language has the script its translation would lack (AD-098).
        do {
            let expected: [String: WritingScript] = [
                "zh": .han, "yue": .han, "ja": .kana, "ko": .hangul, "ru": .cyrillic, "uk": .cyrillic, "bg": .cyrillic,
                "ar": .arabic, "fa": .arabic, "ur": .arabic, "he": .hebrew, "el": .greek, "th": .thai, "hi": .devanagari,
                "mr": .devanagari, "bn": .bengali, "ta": .tamil, "te": .telugu, "pa": .gurmukhi, "ka": .georgian,
            ]
            for (language, script) in expected {
                XCTAssertEqual(LocalASROutputGuard.nonLatinScript(of: language), script, language)
            }
            for language in ["en", "fr", "es", "id", "vi", "tr", "sr"] {
                XCTAssertNil(LocalASROutputGuard.nonLatinScript(of: language), "\(language) is written in Latin letters")
            }
        }

        // Script plausibility follows every system language.
        do {
            XCTAssertFalse(ScriptProfile("Сегодня мы выпускаем новую версию").isImplausible(expected: ["ru", "en"]))
            XCTAssertTrue(ScriptProfile("आज हम नया संस्करण जारी कर रहे हैं").isImplausible(expected: ["ru", "en"]))
            XCTAssertFalse(ScriptProfile("आज हम नया संस्करण जारी कर रहे हैं").isImplausible(expected: ["hi", "en"]))
            XCTAssertTrue(ScriptProfile("اليوم نطلق النسخة الجديدة").isImplausible(expected: ["hi", "en"]))
            XCTAssertTrue(ScriptProfile("Сегодня мы выпускаем новую версию").isImplausible(expected: ["ar", "en"]))
            XCTAssertFalse(ScriptProfile("שלום לכולם").isImplausible(expected: ["he", "en"]))
            XCTAssertFalse(ScriptProfile("ਅੱਜ ਅਸੀਂ ਨਵਾਂ ਸੰਸਕਰਣ ਜਾਰੀ ਕਰ ਰਹੇ ਹਾਂ").isImplausible(expected: ["pa", "en"]))
            XCTAssertTrue(ScriptProfile("ਅੱਜ ਅਸੀਂ ਨਵਾਂ ਸੰਸਕਰਣ ਜਾਰੀ ਕਰ ਰਹੇ ਹਾਂ").isImplausible(expected: ["hi", "en"]))
        }

        // Hallucination phrases cover the major languages.
        do {
            for language in ["en", "zh", "es", "fr", "pt", "ru", "ar", "hi", "id", "ja", "ko", "de"] {
                XCTAssertFalse(KnownHallucination.phrasesByLanguage[language, default: []].isEmpty, language)
            }
            for phrase in ["ترجمة نانسي قنقر", "Субтитры сделал DimaTorzok", "Sous-titrage Société Radio-Canada",
                           "देखने के लिए धन्यवाद।", "Terima kasih telah menonton!", "MBC 뉴스 이덕영입니다.",
                           "Untertitel im Auftrag des ZDF für funk, 2017", "¡Suscríbete al canal!", "시청해 주셔서 감사합니다"] {
                XCTAssertTrue(KnownHallucination.matches(phrase), phrase)
            }
            for speech in ["شكرا، سأرسل التقرير غدا", "Terima kasih, laporannya saya kirim besok.", "धन्यवाद, मैं कल रिपोर्ट भेजूँगा।"] {
                XCTAssertFalse(KnownHallucination.matches(speech), speech)
            }
        }
    }

    func testImplausibleAutoScriptIsDecodedAgainOnlyInAFittingUserLanguage() async throws {
        // An Auto result in an unexpected script is decoded again with the user's language.
        do {
            let engine = ScriptedSpeech(id: "qwen3-asr:test", outputs: [
                nil: "Забавно, що вони так добре використовують свої власні слова.",
                "zh": "現在把這斯克里亞的push到這邊去。",
            ])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: qwen, policy: zhEnUser)
            XCTAssertEqual(result.text, "現在把這斯克里亞的push到這邊去。")
            XCTAssertEqual(result.adjustments, [.languageRetried])
            let requested = await engine.requestedLanguages
            XCTAssertEqual(requested, [nil, "zh"], "English is the user's first language but would drop Chinese; zh is preferred")
        }

        // A language retry keeps the original when it is not more plausible.
        do {
            let engine = ScriptedSpeech(id: "qwen3-asr:test", outputs: [nil: "Привет, как дела", "zh": "Привет"])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: qwen, policy: zhEnUser)
            XCTAssertEqual(result.text, "Привет, как дела")
            XCTAssertEqual(result.adjustments, [])
        }

        // An explicit language and expected scripts are never retried.
        do {
            let cyrillic = ScriptedSpeech(id: "qwen3-asr:test", outputs: ["zh": "Привет"])
            _ = try await LocalASROutputGuard.transcribe(engine: cyrillic, samples: audible, hints: .init(language: "zh"),
                                                         config: ASRConfig(kind: .qwen3, language: "zh"), policy: zhEnUser)
            let explicitRequests = await cyrillic.requestedLanguages
            XCTAssertEqual(explicitRequests, ["zh"], "A user-selected language is never overridden")

            let mixed = ScriptedSpeech(id: "qwen3-asr:test", outputs: [nil: "我等一下把 PR merge 到 main branch"])
            let result = try await LocalASROutputGuard.transcribe(engine: mixed, samples: audible, hints: .init(),
                                                                  config: qwen, policy: zhEnUser)
            let mixedRequests = await mixed.requestedLanguages
            XCTAssertEqual(mixedRequests, [nil])
            XCTAssertEqual(result.adjustments, [])
        }

        // Engines without language control are not retried.
        do {
            // FireRedASR2 ignores the language setting, so a retry could not change anything.
            let engine = ScriptedSpeech(id: "sherpa-onnx:fireRed", outputs: [nil: "Привет, как дела у тебя"])
            _ = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                         config: ASRConfig(kind: .fireRed), policy: zhEnUser)
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil])
        }

        // Without a language probe the first non-English language is used.
        do {
            let engine = ScriptedSpeech(id: "qwen3-asr:test", outputs: [
                nil: "اليوم نطلق النسخة الجديدة من التطبيق", "ru": "Сегодня мы выпускаем новую версию приложения.",
            ])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: qwen, policy: .init(expectedLanguages: ["en", "ru"]))
            XCTAssertEqual(result.text, "Сегодня мы выпускаем новую версию приложения.")
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil, "ru"])
        }

        // An implausible script is decoded in the most probable of the user's languages.
        do {
            // A Japanese-first user who also speaks Mandarin: Cyrillic output of Mandarin speech.
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "Сегодня мы выпускаем новую версию", "ja": "今日は新しいバージョンを出します", "zh": "今天我們發布新版本",
            ], probabilities: ["ru": 0.5, "zh": 0.4, "ja": 0.05, "en": 0.02])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: .init(expectedLanguages: ["ja", "zh", "en"]))
            XCTAssertEqual(result.text, "今天我們發布新版本")
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil, "zh"])
        }

        // An implausible script of English speech is not translated into the user's language.
        do {
            // English speech written in Arabic script for a Russian user: forcing ru would translate it.
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "بليز ميرج ذا بول ريكويست", "ru": "Пожалуйста, объедините запрос.", "en": "Please merge the pull request.",
            ], probabilities: ["ar": 0.6, "en": 0.35, "ru": 0.01])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: .init(expectedLanguages: ["ru", "en"]))
            XCTAssertEqual(result.text, "Please merge the pull request.")
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil, "en"])
        }
    }

    func testProbableTranslationIsDecodedAgainOnlyAboveTheLanguagesThreshold() async throws {
        // A probable translation is decoded again in the spoken language.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "So Candy Crush is a kill time, very good.",
                "zh": "所以candy crush就是一個kill time，很好。",
            ], probabilities: ["en": 0.55, "zh": 0.43])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: zhEnUser)
            XCTAssertEqual(result.text, "所以candy crush就是一個kill time，很好。")
            XCTAssertEqual(result.adjustments, [.languageRetried])
        }

        // English speech is kept when Chinese is unlikely.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "Please merge the pull request after the tests pass.", "zh": "請在測試通過後合併拉取請求。",
            ], probabilities: ["en": 0.97, "zh": 0.02])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: zhEnUser)
            XCTAssertEqual(result.text, "Please merge the pull request after the tests pass.")
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil], "No second decode without audio evidence of Chinese")
        }

        // A translation retry without Chinese keeps the original.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "Actually, I love swimming.", "zh": "Actually, I love swimming.",
            ], probabilities: ["en": 0.6, "zh": 0.35])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: zhEnUser)
            XCTAssertEqual(result.text, "Actually, I love swimming.")
            XCTAssertEqual(result.adjustments, [])
        }

        // A probable English translation of Russian is decoded again in Russian.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "Today we release the new version of the app.",
                "ru": "Сегодня мы выпускаем новую версию приложения.",
            ], probabilities: ["en": 0.52, "ru": 0.46])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: .init(expectedLanguages: ["ru", "en"]))
            XCTAssertEqual(result.text, "Сегодня мы выпускаем новую версию приложения.")
            XCTAssertEqual(result.adjustments, [.languageRetried])
        }

        // English speech of a Hindi user is kept when Hindi is unlikely.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "Please merge the pull request after the tests pass.", "hi": "कृपया परीक्षण के बाद पुल अनुरोध मर्ज करें।",
            ], probabilities: ["en": 0.96, "hi": 0.03])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: .init(expectedLanguages: ["hi", "en"]))
            XCTAssertEqual(result.text, "Please merge the pull request after the tests pass.")
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil])
        }

        // A per-language translation threshold overrides the default.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [
                nil: "Please merge the pull request.", "hi": "कृपया पुल अनुरोध मर्ज करें।",
            ], probabilities: ["en": 0.8, "hi": 0.2])
            let strict = LocalASROutputGuard.Policy(expectedLanguages: ["hi", "en"], translationProbabilities: ["hi": 0.5])
            XCTAssertEqual(strict.translationThreshold(for: "hi"), 0.5)
            XCTAssertEqual(strict.translationThreshold(for: "zh"), 0.1)
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: whisper, policy: strict)
            XCTAssertEqual(result.adjustments, [])
            let requests = await engine.requestedLanguages
            XCTAssertEqual(requests, [nil])
        }
    }

    func testEmptyResultOnAudibleAudioGetsOneRelaxedRetryButQuietOrHallucinatedStayEmpty() async throws {
        // An empty result on audible audio gets one relaxed retry.
        do {
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [nil: ""], relaxed: "基本上都是一些business related的project。")
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(language: "zh"),
                                                                  config: ASRConfig(kind: .whisperKit, language: "zh"), policy: zhEnUser)
            XCTAssertEqual(result.text, "基本上都是一些business related的project。")
            XCTAssertEqual(result.adjustments, [.emptyRetried])
            let relaxedCalls = await engine.relaxedCalls
            XCTAssertEqual(relaxedCalls, 1)
        }

        // Quiet audio and hallucinated retries stay empty.
        do {
            let quiet = [Float](repeating: 0.001, count: 32_000)
            let engine = ScriptedSpeech(id: "whisperkit:test", outputs: [nil: ""], relaxed: "Thank you.")
            let silentResult = try await LocalASROutputGuard.transcribe(engine: engine, samples: quiet, hints: .init(language: "zh"),
                                                                        config: ASRConfig(kind: .whisperKit, language: "zh"), policy: zhEnUser)
            XCTAssertTrue(silentResult.isEmpty)
            let quietCalls = await engine.relaxedCalls
            XCTAssertEqual(quietCalls, 0, "Room noise never triggers a relaxed decode")

            let hallucinated = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(language: "zh"),
                                                                        config: ASRConfig(kind: .whisperKit, language: "zh"), policy: zhEnUser)
            XCTAssertTrue(hallucinated.isEmpty)
            XCTAssertEqual(hallucinated.adjustments, [])
        }
    }

    func testSlowFailingCloudAndCancelledDecodesKeepTheirResultOrPropagate() async throws {
        // Retries are skipped when the first decode was slow, and failures keep the first result.
        do {
            let slow = ScriptedSpeech(id: "whisperkit:test", outputs: [nil: ""], relaxed: "late text", latencyMs: 30_000)
            let slowResult = try await LocalASROutputGuard.transcribe(engine: slow, samples: audible, hints: .init(language: "zh"),
                                                                      config: ASRConfig(kind: .whisperKit, language: "zh"), policy: zhEnUser)
            XCTAssertTrue(slowResult.isEmpty)
            let slowCalls = await slow.relaxedCalls
            XCTAssertEqual(slowCalls, 0)

            let failing = ScriptedSpeech(id: "qwen3-asr:test", outputs: [nil: "Привет, как дела"], failExplicit: true)
            let kept = try await LocalASROutputGuard.transcribe(engine: failing, samples: audible, hints: .init(),
                                                                config: qwen, policy: zhEnUser)
            XCTAssertEqual(kept.text, "Привет, как дела")
        }

        // Cloud engines pass through untouched.
        do {
            let engine = ScriptedSpeech(id: "openai:test", outputs: [nil: "是爸爸在" + String(repeating: "克里", count: 40)])
            let result = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(),
                                                                  config: ASRConfig(kind: .openAI, model: "gpt-transcribe"), policy: zhEnUser)
            XCTAssertEqual(result.adjustments, [])
            XCTAssertTrue(result.text.hasSuffix("克里克里"))
        }

        // Cancellation during a retry propagates.
        do {
            let engine = ScriptedSpeech(id: "qwen3-asr:test", outputs: [nil: "Привет, как дела"], cancelExplicit: true)
            do {
                _ = try await LocalASROutputGuard.transcribe(engine: engine, samples: audible, hints: .init(), config: qwen, policy: zhEnUser)
                XCTFail("Cancellation must not be swallowed by the best-effort retry")
            } catch is CancellationError {}
        }
    }
}

/// Returns scripted text per requested language; nil keys the Auto request.
private actor ScriptedSpeech: LocalASRGuardSupport {
    nonisolated let id: String
    private let outputs: [String?: String]
    private let probabilities: [String: Double]?
    private let relaxed: String?
    private let latencyMs: Int
    private let failExplicit: Bool
    private let cancelExplicit: Bool
    private(set) var requestedLanguages: [String?] = []
    private(set) var relaxedCalls = 0

    init(id: String, outputs: [String?: String], probabilities: [String: Double]? = nil, relaxed: String? = nil,
         latencyMs: Int = 300, failExplicit: Bool = false, cancelExplicit: Bool = false) {
        self.id = id
        self.outputs = outputs
        self.probabilities = probabilities
        self.relaxed = relaxed
        self.latencyMs = latencyMs
        self.failExplicit = failExplicit
        self.cancelExplicit = cancelExplicit
    }

    func prepare() async throws {}

    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        requestedLanguages.append(hints.language)
        if hints.language != nil, requestedLanguages.count > 1 {
            if cancelExplicit { throw CancellationError() }
            if failExplicit { throw TranscriberError.invalidResponse }
        }
        return Transcript(text: outputs[hints.language] ?? "", language: hints.language, engine: id, latencyMs: latencyMs)
    }

    func transcribeAfterEmptyResult(samples: [Float], hints: TranscriptionHints) async throws -> Transcript {
        relaxedCalls += 1
        return Transcript(text: relaxed ?? "", language: hints.language, engine: id, latencyMs: latencyMs)
    }

    func spokenLanguageProbabilities(samples: [Float]) async throws -> [String: Double]? { probabilities }
}
