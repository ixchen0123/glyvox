import Foundation
import os

/// One local decode of one piece of audio.
struct LocalASRDecode: Sendable {
    /// Why the decoder stopped. Both early ends leave speech after the stop undecoded.
    enum End: Sendable, Equatable {
        case complete
        /// The output cap ran out: a decoder repeating one phrase, or speech too dense for it.
        case truncated
        /// The engine noticed a loop itself and kept one copy of it.
        case repetition
    }

    var text: String
    var language: String?
    var tokens: [WordConfidence.Token] = []
    var end = End.complete
}

/// Recovers a window whose decoder stopped before the end of its audio (AD-254, AD-263).
/// Decoding the same audio again gives the same result, so the window is halved at a quiet
/// point until each part ends normally. Runs inside one transcription, with the same model and
/// language, so dictation, Transcribe and retries behave alike. A window that ends normally
/// is decoded once, exactly as without it.
///
/// Only the engine's own stop decides, never the text: a person who repeats a phrase ends
/// normally. One instance serves one transcription, window after window.
///
/// A part that is too short to halve, or out of time, fails the transcription. With
/// `marksGaps` (Transcribe) it becomes a gap instead and the rest goes on.
final class LocalASRRecovery {
    /// Parts at least this long are halved. The cut falls in the middle third,
    /// so no part gets shorter than a third of this.
    static let splitSeconds = 6.0
    /// Extra decoding one transcription may spend on recovery. One 25-second window of a
    /// single repeated phrase took up to 9 s on an M4 Pro.
    static let extraSeconds = 30.0
    /// A slow engine may spend this many times what its stopped windows took:
    /// Whisper Large v3 needed about a minute for one.
    static let extraFactor = 2.0
    /// Transcribe bounds each window to three minutes, so there a slow engine gets less.
    static let gapExtraFactor = 1.0

    struct Part {
        let chunk: AudioChunker.Chunk
        let text: String
        /// Where the part ends in the recording.
        let endSeconds: Double
        /// On the recording's clock.
        let tokens: [WordConfidence.Token]
    }

    /// Reported by the first part that has one.
    private(set) var language: String?
    private(set) var gaps: [TranscriptGap] = []
    /// The accepted parts, in order. Kept only with `marksGaps`.
    private(set) var runs: [Transcript.Cue] = []
    /// Decodes beyond one per window, and the time they took.
    private(set) var extraDecodes = 0
    private(set) var spentSeconds = 0.0
    private var stoppedSeconds = 0.0
    private var offset = 0
    private let skipsSilence: Bool
    private let marksGaps: Bool
    private let extraSeconds: Double
    private let now: () -> Double

    /// `skipsSilence` drops parts of exact digital silence, for engines that invent text on them.
    init(skipsSilence: Bool = false, marksGaps: Bool = false, extraSeconds: Double = LocalASRRecovery.extraSeconds,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.skipsSilence = skipsSilence
        self.marksGaps = marksGaps
        self.extraSeconds = extraSeconds
        self.now = now
    }

    static var incomplete: TranscriberError {
        .providerFailure(String(localized: "Local speech model", bundle: .module),
                         String(localized: "The model didn’t finish transcribing this recording. Choose another model in Models, then retry.", bundle: .module))
    }

    /// Decodes the next window of the recording. Windows must follow each other without gaps.
    /// `onPart` gets each accepted part that has text, right after its decode.
    func decode(_ window: [Float], using body: ([Float]) throws -> LocalASRDecode, onPart: (Part) -> Void = { _ in }) throws -> String {
        var work = next(window)
        while let piece = try take(&work) {
            let began = now()
            let result = try body(piece.samples)
            try settle(piece, result, seconds: now() - began, &work, onPart)
        }
        return AudioChunker.join(work.texts)
    }

    /// The same for engines whose decode is asynchronous. Runs on the caller's actor.
    nonisolated(nonsending) func decodeAsync(_ window: [Float], using body: ([Float]) async throws -> LocalASRDecode,
                                             onPart: (Part) -> Void = { _ in }) async throws -> String {
        var work = next(window)
        while let piece = try take(&work) {
            let began = now()
            let result = try await body(piece.samples)
            try settle(piece, result, seconds: now() - began, &work, onPart)
        }
        return AudioChunker.join(work.texts)
    }

    private static let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "asr-recovery")

    /// Adds the gaps, and the text around them, to the transcript the engine returns.
    func report(in transcript: inout Transcript) {
        guard !gaps.isEmpty else { return }
        transcript.gaps = gaps
        transcript.runs = runs
    }

    /// Counts and times only, never text. Silent when every window ended normally.
    func log(engine: String, sampleCount: Int) {
        guard extraDecodes > 0 || !gaps.isEmpty else { return }
        Self.logger.notice("engine=\(engine, privacy: .public) recovered early stop extraDecodes=\(self.extraDecodes) gaps=\(self.gaps.count) extraSeconds=\(self.spentSeconds) audioSeconds=\(Double(sampleCount) / 16_000)")
    }

    // MARK: - One window

    private struct Piece {
        let samples: [Float]
        let start: Int
        var isExtra = false
    }

    private struct Work {
        /// Last in, first out: the earlier half is always decoded first.
        var pending: [Piece]
        var texts: [String] = []
    }

    private func next(_ window: [Float]) -> Work {
        defer { offset += window.count }
        return Work(pending: [Piece(samples: window, start: offset)])
    }

    private func take(_ work: inout Work) throws -> Piece? {
        while let piece = work.pending.popLast() {
            try Task.checkCancellation()
            if skipsSilence, !piece.samples.contains(where: { $0 != 0 }) { continue }
            // Half a transcript must not pass for a whole one: out of time is a
            // failure that keeps the recording, not a shorter result.
            if piece.isExtra, spentSeconds >= max(extraSeconds, (marksGaps ? Self.gapExtraFactor : Self.extraFactor) * stoppedSeconds) {
                try giveUp(piece)
                continue
            }
            return piece
        }
        return nil
    }

    private func settle(_ piece: Piece, _ result: LocalASRDecode, seconds: Double, _ work: inout Work, _ onPart: (Part) -> Void) throws {
        try Task.checkCancellation()
        if piece.isExtra {
            extraDecodes += 1
            spentSeconds += seconds
        } else if result.end != .complete {
            stoppedSeconds += seconds
        }
        // Every on-device engine passes here, so none can print its unknown token (AD-255).
        let text = SpokenTextNormalizer.removingUnknownTokens(result.text).trimmingCharacters(in: .whitespacesAndNewlines)
        // The window held speech, but its half came back without a word: Whisper judged 16 s of
        // Hindi to be silence and dropped two sentences. Shorter parts are heard (AD-263).
        if piece.isExtra, result.end == .complete, text.isEmpty, Double(piece.samples.count) >= Self.splitSeconds * 16_000,
           AudioActivity.isAudible(piece.samples) {
            return halve(piece, &work)
        }
        guard result.end == .complete else {
            // Whatever was said after the stop was never decoded, so even one
            // clean copy of a loop could hide missing speech.
            guard Double(piece.samples.count) >= Self.splitSeconds * 16_000 else { return try giveUp(piece) }
            return halve(piece, &work)
        }
        if language == nil { language = result.language }
        guard !text.isEmpty else { return }
        work.texts.append(text)
        let start = Double(piece.start) / 16_000, end = Double(piece.start + piece.samples.count) / 16_000
        if marksGaps { runs.append(.init(text: text, start: start, end: end)) }
        onPart(Part(chunk: .init(samples: piece.samples, startSeconds: start), text: text, endSeconds: end,
                    tokens: result.tokens.map { token in
                        var token = token
                        token.start += start
                        token.end += start
                        return token
                    }))
    }

    private func halve(_ piece: Piece, _ work: inout Work) {
        let cut = Self.quietestMiddle(piece.samples)
        work.pending.append(Piece(samples: Array(piece.samples[cut...]), start: piece.start + cut, isExtra: true))
        work.pending.append(Piece(samples: Array(piece.samples[..<cut]), start: piece.start, isExtra: true))
    }

    private func giveUp(_ piece: Piece) throws {
        guard marksGaps else { throw Self.incomplete }
        TranscriptGap.append(.init(start: Double(piece.start) / 16_000, end: Double(piece.start + piece.samples.count) / 16_000), to: &gaps)
    }

    /// The middle of the quietest 20 ms frame in the middle third.
    static func quietestMiddle(_ samples: [Float]) -> Int {
        let frame = 320
        var best = samples.count / 2
        var bestEnergy = Float.greatestFiniteMagnitude
        var start = samples.count / 3
        while start + frame <= samples.count * 2 / 3 {
            var energy: Float = 0
            for index in start..<(start + frame) { energy += samples[index] * samples[index] }
            if energy < bestEnergy { bestEnergy = energy; best = start + frame / 2 }
            start += frame
        }
        return best
    }
}
