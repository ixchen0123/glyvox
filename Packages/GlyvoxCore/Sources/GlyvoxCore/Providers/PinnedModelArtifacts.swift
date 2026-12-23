import Foundation

/// Models whose files used to come from an address that can change in place: a
/// sherpa-onnx GitHub release asset or a Hub `main` branch (AD-234). Each is now an
/// immutable Hub revision with every file's size and SHA-256, like the generated
/// `local-pinned-models.json`. Moving a revision is deliberate: compare the files,
/// transcribe with them, then update the revision, sizes and digests together.
extension PinnedHubArtifact {
    /// The 2026-12-14 export, which makes fewer errors than the one pinned before it
    /// (docs/local-speech-models.md). Installed copies of the older files keep working.
    static let parakeet = PinnedHubArtifact(
        id: "sherpa:parakeet", repository: "csukuangfj/sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8",
        revision: "47ae16ffe8296c615b38407145d645adf5f9e8c0", directory: "", files: [
            .init(path: "encoder.int8.onnx", bytes: 653_312_901, sha256: "269c3819b33395c9a85b68afa6378d76cb52ccb2f38cb9e657285c23e0a1ebe8"),
            .init(path: "decoder.int8.onnx", bytes: 11_845_274, sha256: "0222a86147299d4dee90edf95b6d13827edb42ad8b7c9cf0b2582f030937c0b5"),
            .init(path: "joiner.int8.onnx", bytes: 6_355_277, sha256: "cbd02f3696e9944970111fb439d9c3fd365a80374565f13f2b9c7007d253fc98"),
            .init(path: "tokens.txt", bytes: 93_939, sha256: "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d")
        ])

    /// The same files as the 2025-09-09 release archive.
    static let senseVoice = PinnedHubArtifact(
        id: "sherpa:senseVoice", repository: "csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09",
        revision: "355f4d4884d8afd08aef04b9007a8556d7b463b2", directory: "", files: [
            .init(path: "model.int8.onnx", bytes: 237_115_547, sha256: "12ca1a2ae7ecf3e0019ef2822307ee0b5cadc9196569e379b4c4026f8205276d"),
            .init(path: "tokens.txt", bytes: 315_894, sha256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc")
        ])

    /// The same files as the int8 2024-07-17 release archive; the repository also holds the
    /// float model, which the app does not use.
    static let senseVoiceMultilingual = PinnedHubArtifact(
        id: "sherpa:senseVoiceMultilingual", repository: "csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17",
        revision: "2365baeacb507f821a0c8120fcee3d484dba7a07", directory: "", files: [
            .init(path: "model.int8.onnx", bytes: 239_233_841, sha256: "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"),
            .init(path: "tokens.txt", bytes: 315_894, sha256: "f449eb28dc567533d7fa59be34e2abca8784f771850c78a47fb731a31429a1dc")
        ])

    /// The same files as the int8 2026-02-26 release archive.
    static let fireRed = PinnedHubArtifact(
        id: "sherpa:fireRed", repository: "csukuangfj2/sherpa-onnx-fire-red-asr2-zh_en-int8-2026-02-26",
        revision: "374cff185e952c40fcf2f6da972a3b6cf340608d", directory: "", files: [
            .init(path: "encoder.int8.onnx", bytes: 817_286_833, sha256: "54048d66b6e8f3c80ea7ce95efe794587b0fd81d7271651d0decd3803852ae82"),
            .init(path: "decoder.int8.onnx", bytes: 417_291_928, sha256: "b840ce7196ae4a14d05ae84bbf56082b6b61ccec5610fda907dddbcea37354ff"),
            .init(path: "tokens.txt", bytes: 79_172, sha256: "1bc613de2112d257e61a349c3e72d1b1a9cf19c33d3ca954197ad2171e5ea07b")
        ])

    /// The same files as the v1.0 int8 release archive.
    static let haasJa = PinnedHubArtifact(
        id: "sherpa:haasJa", repository: "csukuangfj/sherpa-onnx-nemo-haas-ja-v1.0-int8",
        revision: "590e659cbb14dc72b709fb0d41a5a7239e9239f3", directory: "", files: [
            .init(path: "encoder.int8.onnx", bytes: 652_283_116, sha256: "3c9223f05eb8fb24901709c8b56cfe56459fa01f6702c824085ca16fd979e16f"),
            .init(path: "decoder.int8.onnx", bytes: 3_999_407, sha256: "908f927904f173b887df5c8b856a0111b813371f92971084ec8bc1eaff996dfa"),
            .init(path: "joiner.int8.onnx", bytes: 3_057_993, sha256: "bbd7583a0cad71cc5314d2076057cf7a36de62f9298f708211d9584a6dbbf196"),
            .init(path: "tokens.txt", bytes: 28_704, sha256: "ec78b13c5d9f156cf0d5fdbd6b5aec5785680f319c92630c11d5d11b14b83a84")
        ])

    /// The files speech-swift loads offline.
    static let cohereTranscribe2B = PinnedHubArtifact(
        id: "cohere:aufklarer/Cohere-Transcribe-2B-MLX-5bit", repository: "aufklarer/Cohere-Transcribe-2B-MLX-5bit",
        revision: "159a53a18f539215ac03bf97c61871f533ddaa8a", directory: "", files: [
            .init(path: "config.json", bytes: 4_906, sha256: "32db1eaeec44bf9060b94b3315cfffdded299a0176c481de2b1181cf281007b5"),
            .init(path: "model.safetensors", bytes: 1_735_506_538, sha256: "47f0366a92beff0db347a8372f8e496ecb3aa8d17efe79216d8e36b278c97eeb"),
            .init(path: "model.safetensors.index.json", bytes: 243_634, sha256: "ba2b169d3267dd72f9a86115c48ea0b5453b1f25490026f2475bb2eba10d7f17"),
            .init(path: "tokenizer.model", bytes: 492_827, sha256: "6d21e6a83b2d0d3e1241a7817e4bef8eb63bcb7cfe4a2675af9a35ff3bbf0e14"),
            .init(path: "tokenizer_config.json", bytes: 48_138, sha256: "b462e16e04c9dbae82289b6ef9b080d8dbad331586ece3ebded0bd09996db636")
        ])

    /// The four Core ML bundles in `LocalSpeakerDiarizer.modelPaths`.
    static let speakerKit = PinnedHubArtifact(
        id: "speakerkit", repository: "argmaxinc/speakerkit-coreml",
        revision: "556fc52a13327837688f02289457cded017802e9", directory: "", files: [
            .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "3e13c8f4df77ea27cbbcdd6d083c63f5e7b3f32566cc5bf223fab92d40b81b8b"),
            .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/coremldata.bin", bytes: 327, sha256: "6f6820ccf221d4cc7c107101d0ae4d716eb224e4fdffaf8f7ca36af70ae64c40"),
            .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/metadata.json", bytes: 1_766, sha256: "acc86b4a4f542d8e7eaf84fc290fe72bd8629b0ffcc16e5b1a9e13d777abd9d8"),
            .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/model.mil", bytes: 8_128, sha256: "209e641bf4d9c3868c9dc43ab8705094997917eb2df5f5d8c8fda09fed54b1d4"),
            .init(path: "speaker_clusterer/pyannote-v4/W32A32/PldaProjector.mlmodelc/weights/weight.bin", bytes: 199_040, sha256: "a1dbbb651a0a67fcfe5334672f459df090fa960917a6ee3a5423245a7ab92ced"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "ba8405dfc9b9348ade705e052888b4bdc7fb8d079ef3ff71108a5f692d0209f2"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/coremldata.bin", bytes: 370, sha256: "1597d6c037ac52436b5c2e1abc47e6c68483c19eeac75267dfb8795a78ec07c5"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/metadata.json", bytes: 2_367, sha256: "29ea3421161c8344f6ea95db9b472217638a869f686f2494d10e5d11f11f4cda"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/model.mil", bytes: 451_487, sha256: "5eee9f6aa380aef88fee604d75c5deaa23adc83c9480cb8f6dedc72803973e77"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedder.mlmodelc/weights/weight.bin", bytes: 6_661_888, sha256: "a02861969f47cf3a67e3b0d276e54b3c8bc3a6e43d40d77d1cccbd57da0e5795"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "ce9bef9fb3125a5401300b5c5998c5d8f211094692cae780645d3e2757410f2c"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/coremldata.bin", bytes: 330, sha256: "b4ebd0b9ce5a84768672663aff426eb19f9648d4b9f74286f0e19fc753ad76ba"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/metadata.json", bytes: 1_979, sha256: "789f81c17dc04d469611d253684e534565fb4a008e54c722b925f1608bf87fce"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/model.mil", bytes: 14_224, sha256: "42e552ebd7efb12ea813eceb474018dd0f46168e84ad3a1c54945bfc47be7a82"),
            .init(path: "speaker_embedder/pyannote-v3/W8A16/SpeakerEmbedderPreprocessor.mlmodelc/weights/weight.bin", bytes: 2_181_696, sha256: "5f2c284bd22f1f7ab76901c1c6e57f82d4ebbf057fa0b924aad057f124f77a89"),
            .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/analytics/coremldata.bin", bytes: 243, sha256: "40637aa0cb2a073bc303c7ca9ee79da35fa81d2cad1ead180e93b134005b95de"),
            .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/coremldata.bin", bytes: 497, sha256: "6c356ed983b2a3332ce51299ca0f9747a35cb6c2a67b0ac24c69dbef3f989634"),
            .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/metadata.json", bytes: 3_757, sha256: "2fd6aaf6beb17b3758f5d0c5b2cf5feeacb0cc0c9267dbcd7536b247b1a5860e"),
            .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/model.mil", bytes: 193_092, sha256: "423c358915acab0d440c99f5162c17456936c2c02f7394b05ab226b9a34c122a"),
            .init(path: "speaker_segmenter/pyannote-v3/W8A16/SpeakerSegmenter.mlmodelc/weights/weight.bin", bytes: 1_520_986, sha256: "75ff1725ef4e58dacf9176466ec274a8a13a6132c296d6b571fb78ddad5455c4")
        ])

    /// Reviewed Cohere Transcribe MLX weights; nil for an ID without a pinned revision.
    public static func cohere(_ modelId: String) -> PinnedHubArtifact? {
        modelId == cohereTranscribe2B.repository ? cohereTranscribe2B : nil
    }
}
