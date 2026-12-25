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

        /// A .tar.bz2 checked by size and SHA-256 before unpacking.
        struct Archive: Sendable {
            let url: URL
            let bytes: Int64
            let sha256: String
            /// Room for the unpacked files. The published archives unpack to at most 1.48 times their size.
            var unpackedBytes: Int64 { bytes * 3 / 2 }
        }

        /// Every main source is an immutable revision. The k2-fsa `asr-models` GitHub release
        /// replaces its assets in place, so it is only `fallbackArchive` (AD-234).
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

        /// The same files in a k2-fsa release archive, tried only when Hugging Face cannot be
        /// reached, as on networks that block it. If upstream replaces one, its size or digest
        /// no longer matches and nothing is installed. Parakeet's was replaced on 2026-12-14.
        var fallbackArchive: Archive? {
            let bytes: Int64, sha256: String
            switch self {
            case .senseVoice:
                (bytes, sha256) = (165_783_878, "7305f7905bfcf77fa0b39388a313f3da35c68d971661a65475b56fb2162c8e63")
            case .senseVoiceMultilingual:
                (bytes, sha256) = (163_002_883, "7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e")
            case .fireRed:
                (bytes, sha256) = (838_589_068, "43015b3f1643a5688b4821e8ed323473d38b798c4ec291471fe00df1bcfc4f1c")
            case .haasJa:
                (bytes, sha256) = (541_464_558, "a5e4c4a05ea49587b4c3b1b269aad3e247f0f19d966f9df3d6813210a0f2edb1")
            case .parakeet, .orukeet: return nil
            }
            return Archive(url: URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/\(folderName).tar.bz2")!,
                           bytes: bytes, sha256: sha256)
        }

        /// The file that shows an installed copy is the one pinned before, by its size alone. Only
        /// where the current files measured better (AD-402): 6.94% to 5.35% word errors over six
        /// languages for Parakeet, whose older encoder dates from 2025-08. No other sherpa-onnx
        /// model was ever pinned to different files.
        var olderFile: (name: String, bytes: Int64)? {
            switch self {
            case .parakeet: return ("encoder.int8.onnx", 652_184_281)
            case .senseVoice, .senseVoiceMultilingual, .fireRed, .orukeet, .haasJa: return nil
            }
        }

        /// Exact bytes a complete download from the main source transfers.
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
