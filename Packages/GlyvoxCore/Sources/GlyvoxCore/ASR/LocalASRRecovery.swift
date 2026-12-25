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
/// Only the engine's own stop decides about halving, never the text: a person who repeats a
/// phrase ends normally. One instance serves one transcription, window after window.
///
/// Decoders that write word after word can also invent a repeat and still end normally, up to
/// 216 copies of a word said 12 times (AD-271). A window whose text repeats like that is heard
/// once more in two halves: an invented repeat does not come back, a spoken one does. The text
/// stays as it is when at least half of the repeats are heard again and a person could say them
/// in that time. Otherwise it keeps as many copies as were heard, and at least one.
///
/// A window can also end normally without a word although somebody spoke in it (AD-376): Whisper
/// takes speech for silence, and the text around the window would close over the hole. Such a
/// window is heard once more in two halves too. Whatever goes wrong there leaves it as blank as
/// it was, since most of these windows hold only noise.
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

    /// The share of the repeats the second hearing must confirm.
    static let confirmedShare = 0.5
    /// Of `extraSeconds`, what listening again to repeats and blank windows may use. The rest stays
    /// for windows that stop early, which would otherwise fail the whole transcription.
    static let checkSeconds = extraSeconds / 2

    /// What happens to a long repeat in a window that ended normally.
    enum RepeatRule {
        /// Heard once more. For engines that write word after word.
        case hearAgain
        /// Cut to one copy only when nobody could say it that fast, without another decode. For
        /// engines that follow the audio frame by frame: they never repeated speech without a repeat.
        case cutImpossible
        case keep
    }

    /// Reported by the first part that has one.
    private(set) var language: String?
    private(set) var gaps: [TranscriptGap] = []
    /// The accepted parts, in order. Kept only with `marksGaps`.
    private(set) var runs: [Transcript.Cue] = []
    /// Decodes beyond one per window, and the time they took.
    private(set) var extraDecodes = 0
    private(set) var spentSeconds = 0.0
    /// Windows heard again because their text repeats, and those that lost invented copies.
    private(set) var repeatChecks = 0
    private(set) var repeatsCut = 0
    /// Windows heard again because they came back blank, and their halves that then had words.
    private(set) var blankChecks = 0
    private(set) var blanksFilled = 0
    private var stoppedSeconds = 0.0
    private var offset = 0
    private let skipsSilence: Bool
    private let marksGaps: Bool
    private let repeats: RepeatRule
    private let hearsBlanksAgain: Bool
    private let extraSeconds: Double
    private let now: () -> Double

    /// `skipsSilence` drops parts of exact digital silence, for engines that invent text on them.
    init(skipsSilence: Bool = false, marksGaps: Bool = false, repeats: RepeatRule = .hearAgain, hearsBlanksAgain: Bool = true,
         extraSeconds: Double = LocalASRRecovery.extraSeconds,
         now: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.skipsSilence = skipsSilence
        self.marksGaps = marksGaps
        self.repeats = repeats
        self.hearsBlanksAgain = hearsBlanksAgain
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
            let result: LocalASRDecode
            do { result = try body(piece.samples) } catch {
                try drop(piece, after: error, &work)
                continue
            }
            try settle(piece, result, seconds: now() - began, &work, onPart)
        }
        return TranscriptJoin.join(work.texts)
    }

    /// The same for engines whose decode is asynchronous. Runs on the caller's actor.
    nonisolated(nonsending) func decodeAsync(_ window: [Float], using body: ([Float]) async throws -> LocalASRDecode,
                                             onPart: (Part) -> Void = { _ in }) async throws -> String {
        var work = next(window)
        while let piece = try take(&work) {
            let began = now()
            let result: LocalASRDecode
            do { result = try await body(piece.samples) } catch {
                try drop(piece, after: error, &work)
                continue
            }
            try settle(piece, result, seconds: now() - began, &work, onPart)
        }
        return TranscriptJoin.join(work.texts)
    }

    private static let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "asr-recovery")

    /// Adds the gaps with the text around them, and the marks for cut repeats and for words found
    /// in a blank window, to the transcript the engine returns.
    func report(in transcript: inout Transcript) {
        if repeatsCut > 0 { transcript.adjustments.append(.repetitionTrimmed) }
        if blanksFilled > 0 { transcript.adjustments.append(.emptyRetried) }
        guard !gaps.isEmpty else { return }
        transcript.gaps = gaps
        transcript.runs = runs
    }

    /// Counts and times only, never text. Silent when every window ended normally.
    func log(engine: String, sampleCount: Int) {
        if repeatChecks > 0 || repeatsCut > 0 {
            Self.logger.notice("engine=\(engine, privacy: .public) repeated text heard again windows=\(self.repeatChecks) cut=\(self.repeatsCut) extraSeconds=\(self.spentSeconds) audioSeconds=\(Double(sampleCount) / 16_000)")
        }
        if blankChecks > 0 {
            Self.logger.notice("engine=\(engine, privacy: .public) blank audio heard again windows=\(self.blankChecks) filled=\(self.blanksFilled) extraSeconds=\(self.spentSeconds) audioSeconds=\(Double(sampleCount) / 16_000)")
        }
        guard extraDecodes > 0 || !gaps.isEmpty else { return }
        Self.logger.notice("engine=\(engine, privacy: .public) recovered early stop extraDecodes=\(self.extraDecodes) gaps=\(self.gaps.count) extraSeconds=\(self.spentSeconds) audioSeconds=\(Double(sampleCount) / 16_000)")
    }

    // MARK: - One window

    private struct Piece {
        let samples: [Float]
        let start: Int
        var isExtra = false
        /// Heard only to count repeats; its text is never used.
        var isCheck = false
        /// Half of a window that came back blank. Never halved again and never a gap or a failure.
        var isBlank = false
    }

    /// The accepted text whose repeat is being heard again.
    private struct Repeat {
        let text: Int
        let run: Int?
        let written: Int
        let isSpeakable: Bool
        var heard = 0
    }

    private struct Work {
        /// Last in, first out: the earlier half is always decoded first.
        var pending: [Piece]
        var texts: [String] = []
        /// Set while the two halves of a check are pending; the last one closes it.
        var check: Repeat?
    }

    private func next(_ window: [Float]) -> Work {
        defer { offset += window.count }
        return Work(pending: [Piece(samples: window, start: offset)])
    }

    private func take(_ work: inout Work) throws -> Piece? {
        while let piece = work.pending.popLast() {
            try Task.checkCancellation()
            if skipsSilence, !piece.samples.contains(where: { $0 != 0 }) {
                if piece.isCheck { hear(0, &work) }
                continue
            }
            // Half a transcript must not pass for a whole one: out of time is a
            // failure that keeps the recording, not a shorter result.
            if piece.isCheck, !mayListenAgain {
                leaveUnchecked(&work)
                continue
            }
            if piece.isBlank, !mayListenAgain || AudioActivity.isSilent(piece.samples) { continue }
            if piece.isExtra, spentSeconds >= max(extraSeconds, (marksGaps ? Self.gapExtraFactor : Self.extraFactor) * stoppedSeconds) {
                try giveUp(piece)
                continue
            }
            return piece
        }
        return nil
    }

    private var mayListenAgain: Bool { spentSeconds < min(extraSeconds, Self.checkSeconds) }

    private func settle(_ piece: Piece, _ result: LocalASRDecode, seconds: Double, _ work: inout Work, _ onPart: (Part) -> Void) throws {
        try Task.checkCancellation()
        if piece.isCheck {
            spentSeconds += seconds
            // A half that stops early is a decoder loop itself and confirms nothing.
            return hear(result.end == .complete ? TranscriptRepetition.repeats(in: result.text, seconds: Double(piece.samples.count) / 16_000) : 0, &work)
        }
        if piece.isBlank {
            spentSeconds += seconds
        } else if piece.isExtra {
            extraDecodes += 1
            spentSeconds += seconds
        } else if result.end != .complete {
            stoppedSeconds += seconds
        }
        // Every on-device engine passes here, so none can print its unknown token (AD-255).
        let text = SpokenTextNormalizer.removingUnknownTokens(result.text).trimmingCharacters(in: .whitespacesAndNewlines)
        if piece.isBlank {
            // The first hearing found nothing here, so only words count: not a lone mark, not a
            // caption Whisper is known to invent, and not a decoder that ran on to its cap.
            guard result.end == .complete, text.contains(where: { $0.isLetter || $0.isNumber }),
                  !KnownHallucination.matches(text) else { return }
            blanksFilled += 1
        } else if hearsBlanksAgain, !piece.isExtra, result.end == .complete, text.isEmpty, mayListenAgain,
                  Double(piece.samples.count) >= Self.splitSeconds * 16_000, AudioActivity.isAudible(piece.samples) {
            blankChecks += 1
            return halve(piece, asBlank: true, &work)
        }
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
        // After `onPart`, which may still read what the engine kept from this decode.
        checkRepeats(of: piece, text: text, seconds: end - start, &work)
    }

    // MARK: - Repeats (AD-271)

    private func checkRepeats(of piece: Piece, text: String, seconds: Double, _ work: inout Work) {
        guard repeats != .keep, let loop = TranscriptRepetition.loop(in: TranscriptRepetition.units(text)) else { return }
        let check = Repeat(text: work.texts.count - 1, run: marksGaps ? runs.count - 1 : nil, written: loop.repeats,
                           isSpeakable: TranscriptRepetition.isSpeakable(loop, seconds: seconds))
        guard repeats == .hearAgain else {
            if !TranscriptRepetition.isSpeakable(loop, seconds: seconds, limit: TranscriptRepetition.impossibleUnitsPerSecond) { cut(check, to: 1, &work) }
            return
        }
        repeatChecks += 1
        work.check = check
        let cut = Self.quietestMiddle(piece.samples)
        work.pending.append(Piece(samples: Array(piece.samples[cut...]), start: piece.start + cut, isCheck: true))
        work.pending.append(Piece(samples: Array(piece.samples[..<cut]), start: piece.start, isCheck: true))
    }

    private func hear(_ repeats: Int, _ work: inout Work) {
        work.check?.heard += repeats
        guard work.pending.last?.isCheck != true, let check = work.check else { return }
        work.check = nil
        if check.isSpeakable, Double(check.heard) >= Double(check.written) * Self.confirmedShare { return }
        cut(check, to: check.heard, &work)
    }

    /// No second hearing: out of time, or the engine failed. A person's words are not deleted on
    /// a guess, only a repeat nobody could have said.
    private func leaveUnchecked(_ work: inout Work) {
        while work.pending.last?.isCheck == true { work.pending.removeLast() }
        guard let check = work.check else { return }
        work.check = nil
        if !check.isSpeakable { cut(check, to: 1, &work) }
    }

    private func cut(_ check: Repeat, to copies: Int, _ work: inout Work) {
        guard copies < check.written else { return }
        repeatsCut += 1
        work.texts[check.text] = TranscriptRepetition.keeping(max(1, copies), in: work.texts[check.text])
        if let run = check.run { runs[run].text = work.texts[check.text] }
    }

    /// `cutImpossible` for Apple Speech, which decodes the recording by itself, one finished
    /// passage at a time. Nil when the passage stays as it is.
    static func withoutImpossibleRepeat(_ passage: String, seconds: Double, engine: String) -> String? {
        guard seconds > 0, let loop = TranscriptRepetition.loop(in: TranscriptRepetition.units(passage)),
              !TranscriptRepetition.isSpeakable(loop, seconds: seconds, limit: TranscriptRepetition.impossibleUnitsPerSecond) else { return nil }
        logger.notice("engine=\(engine, privacy: .public) repeated text heard again windows=0 cut=1 audioSeconds=\(seconds)")
        // Passages are joined as they come, so the space between two of them stays.
        return passage.prefix(while: \.isWhitespace) + TranscriptRepetition.keeping(1, in: passage)
    }

    /// A failed decode ends the transcription, unless it only listened again.
    private func drop(_ piece: Piece, after error: any Error, _ work: inout Work) throws {
        guard piece.isCheck || piece.isBlank, !(error is CancellationError), !Task.isCancelled else { throw error }
        if piece.isCheck { leaveUnchecked(&work) }
    }

    private func halve(_ piece: Piece, asBlank: Bool = false, _ work: inout Work) {
        let cut = Self.quietestMiddle(piece.samples)
        work.pending.append(Piece(samples: Array(piece.samples[cut...]), start: piece.start + cut, isExtra: !asBlank, isBlank: asBlank))
        work.pending.append(Piece(samples: Array(piece.samples[..<cut]), start: piece.start, isExtra: !asBlank, isBlank: asBlank))
    }

    private func giveUp(_ piece: Piece) throws {
        guard marksGaps else { throw Self.incomplete }
        TranscriptGap.append(.init(start: Double(piece.start) / 16_000, end: Double(piece.start + piece.samples.count) / 16_000), to: &gaps)
    }

    /// The quietest point in the middle third.
    static func quietestMiddle(_ samples: [Float]) -> Int {
        AudioChunker.quietestPoint(samples, in: (samples.count / 3)..<(samples.count * 2 / 3)) ?? samples.count / 2
    }
}
