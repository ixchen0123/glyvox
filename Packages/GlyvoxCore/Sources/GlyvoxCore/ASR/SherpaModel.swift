import Foundation

#if !os(macOS)
/// iOS builds no sherpa-onnx recognizer yet (Vendor/ has macOS slices only).
/// This namespace keeps the shared model catalogue and constants available.
public enum SherpaTranscriber {
    public static func anticipate(_ hints: TranscriptionHints) {}
}
#endif

extension SherpaTranscriber {
    /// Final transcription decodes windows of at most this length, cut at silence;
    /// live text that becomes the transcript commits at the same cuts (AD-123).
    public static let chunkSeconds: Double = 30

    public enum Model: String, Sendable, CaseIterable {
        /// The 2025-09-09 sherpa-onnx archive, converted from ASLP-lab WSYue-ASR
        /// `sensevoice_small_yue`, a Cantonese fine-tune (shown as "SenseVoice
        /// Cantonese"). Through 0.11.0 it was the only SenseVoice, so its ID keeps
        /// existing selections, profile bindings and history engine IDs exact.
        case senseVoice
        /// The original multilingual SenseVoiceSmall (FunAudioLLM, sherpa-onnx int8
        /// 2024-07-17), shown as "SenseVoice" (AD-083 follow-up).
        case senseVoiceMultilingual
        case fireRed
        case parakeet
        case orukeet
        /// Third Intelligence Haas-ja v1.0, a Japanese NeMo transducer (sherpa-onnx int8).
        case haasJa

        /// Both SenseVoice artifacts share the decoder, language tokens and text normalization.
        public var isSenseVoice: Bool { self == .senseVoice || self == .senseVoiceMultilingual }

        /// Folder name under LocalModels.sherpaRoot, after the release archive the files come from.
        public var folderName: String {
            switch self {
            case .senseVoice: return "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09"
            case .senseVoiceMultilingual: return "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
            case .fireRed: return "sherpa-onnx-fire-red-asr2-zh_en-int8-2026-02-26"
            case .orukeet: return "sherpa-onnx-orukeet-v0.1.0-int8"
            case .haasJa: return "sherpa-onnx-nemo-haas-ja-v1.0-int8"
            case .parakeet: return "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"
            }
        }

        /// An archive at an immutable revision, checked by size and SHA-256 before unpacking.
        struct Archive: Sendable {
            let url: URL
            let bytes: Int64
            let sha256: String
        }

        /// Every source is an immutable revision. The k2-fsa `asr-models` GitHub release
        /// replaces its assets in place, so nothing downloads from there (AD-234).
        enum Source: Sendable {
            case files(PinnedHubArtifact)
            case archive(Archive)
        }

        var source: Source {
            switch self {
            case .senseVoice: return .files(.senseVoice)
            case .senseVoiceMultilingual: return .files(.senseVoiceMultilingual)
            case .fireRed: return .files(.fireRed)
            case .parakeet: return .files(.parakeet)
            case .haasJa: return .files(.haasJa)
            // Its publisher offers only the archive.
            case .orukeet: return .archive(Archive(
                url: URL(string: "https://huggingface.co/oruk/orukeet/resolve/55a984d46f68323301837194ce647c702f55facc/onnx/\(folderName).tar.bz2")!,
                bytes: 486_807_585,
                sha256: "f9191f30178cc9122ce2f023bf9fefafc822028307b0efa4caff645ba3fe8d0a"))
            }
        }

        /// Exact bytes a complete download transfers.
        var downloadBytes: Int64 {
            switch source {
            case .files(let artifact): return artifact.bytes
            case .archive(let archive): return archive.bytes
            }
        }

        public var sizeLabel: String { ByteCountFormatter.string(fromByteCount: downloadBytes, countStyle: .decimal) }

        /// ONNX files the model needs, matched by prefix inside its folder.
        var onnxPrefixes: [String] {
            switch self {
            case .senseVoice, .senseVoiceMultilingual: return ["model"]
            case .fireRed: return ["encoder", "decoder"]
            case .parakeet, .orukeet, .haasJa: return ["encoder", "decoder", "joiner"]
            }
        }

        /// NeMo transducers accept per-stream hotwords through sherpa-onnx's
        /// modified beam search (context graph). SenseVoice (CTC) and
        /// FireRedASR2 (AED) have no biasing input in the offline C API.
        public var supportsHotwords: Bool { self == .parakeet || self == .orukeet }

        func onnxFilename(for prefix: String, in names: [String]) -> String? {
            if self == .parakeet || self == .orukeet || self == .haasJa {
                let filename = "\(prefix).int8.onnx"
                return names.contains(filename) ? filename : nil
            }
            return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".onnx") }.sorted().first
        }
    }
}
