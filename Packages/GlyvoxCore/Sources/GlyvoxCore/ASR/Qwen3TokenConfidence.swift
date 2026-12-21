import AudioCommon
import Foundation
import MLX
import Qwen3ASR

/// Token probabilities for a Qwen3-ASR transcript (AD-190).
///
/// speech-swift's `transcribe` decodes greedily and returns only text, so the
/// probabilities are measured afterwards: the decoder reads the same audio and
/// prompt once more with the transcript it already produced as its answer
/// (teacher forcing), and each token's probability is read from that single
/// forward pass. The transcript itself never changes. The prompt is built the
/// way the pinned speech-swift builds it (`Qwen3ASRModel.generateText`); when
/// that pin moves, check the prompt here against it.
enum Qwen3TokenConfidence {
    /// Rows of the vocabulary-wide logits computed at once, bounding memory.
    static let rowsPerPass = 64
    /// Auto-detect writes "language <name>" before `<asr_text>`; it is a few tokens.
    static let maxLanguagePrefixTokens = 16

    /// Probabilities for `text`, the transcript `model` decoded from `audio`
    /// with `options`. Tokens carry the window's times spread evenly over it.
    /// Nil when the transcript cannot be scored (no tokenizer files or decoder).
    static func tokens(model: Qwen3ASRModel, tokenizer: Qwen3Tokenizer, audio: [Float],
                       options: Qwen3DecodingOptions, text: String, start: Double, end: Double) -> [WordConfidence.Token]? {
        guard let decoder = model.textDecoder, !text.isEmpty else { return nil }
        let answer = encode(text, tokenizer: tokenizer).map(Int32.init)
        guard !answer.isEmpty else { return nil }
        typealias T = Qwen3ASRTokens

        let features = model.featureExtractor.process(audio, sampleRate: 16_000).expandedDimensions(axis: 0)
        let audioEmbeds = model.audioEncoder(features).expandedDimensions(axis: 0)

        var ids: [Int32] = [T.imStartTokenId, T.systemTokenId, T.newlineTokenId].map(Int32.init)
        if let context = options.context, !context.isEmpty {
            ids += tokenizer.encode(context).map(Int32.init)
        }
        ids += [T.imEndTokenId, T.newlineTokenId, T.imStartTokenId, T.userTokenId, T.newlineTokenId, T.audioStartTokenId]
            .map(Int32.init)
        let audioStart = ids.count
        ids += Array(repeating: Int32(T.audioTokenId), count: audioEmbeds.dim(1))
        let audioEnd = ids.count
        ids += [T.audioEndTokenId, T.imEndTokenId, T.newlineTokenId, T.imStartTokenId, T.assistantTokenId, T.newlineTokenId]
            .map(Int32.init)
        let knowsLanguage = options.language != nil
        if let language = options.language {
            ids += tokenizer.encode("language \(language)").map(Int32.init)
            ids.append(Int32(T.asrTextTokenId))
            // One pass reads every answer token: the last prompt token predicts the first.
            ids += answer.dropLast()
        }

        var embeds = decoder.embedTokens(MLXArray(ids).expandedDimensions(axis: 0))
        embeds = concatenated([embeds[0..., 0..<audioStart, 0...], audioEmbeds.asType(embeds.dtype),
                               embeds[0..., audioEnd..., 0...]], axis: 1)
        var (hidden, cache) = decoder(inputsEmbeds: embeds, cache: nil)

        if !knowsLanguage {
            // Auto-detect: let the model write its own language prefix greedily,
            // exactly as the transcript's decode did, then read the answer after it.
            var found = false
            for _ in 0..<maxLanguagePrefixTokens {
                let last = hidden[0..., (hidden.dim(1) - 1)..., 0...]
                let next = argMax(decoder.embedTokens.asLinear(last), axis: -1).squeezed().asType(.int32).item(Int32.self)
                if next == Int32(T.asrTextTokenId) { found = true; break }
                if next == Int32(T.eosTokenId) { return nil }
                (hidden, cache) = decoder(inputsEmbeds: decoder.embedTokens(MLXArray([next]).expandedDimensions(axis: 0)), cache: cache)
            }
            guard found else { return nil }
            let rest = [Int32(T.asrTextTokenId)] + answer.dropLast()
            (hidden, cache) = decoder(inputsEmbeds: decoder.embedTokens(MLXArray(rest).expandedDimensions(axis: 0)), cache: cache)
        }
        _ = cache

        // The last `answer.count` positions predict the answer tokens in order.
        let first = hidden.dim(1) - answer.count
        guard first >= 0 else { return nil }
        var probabilities: [Float] = []
        probabilities.reserveCapacity(answer.count)
        var row = 0
        while row < answer.count {
            let count = min(rowsPerPass, answer.count - row)
            let rows = hidden[0, (first + row)..<(first + row + count), 0...]
            let logits = decoder.embedTokens.asLinear(rows).asType(.float32)
            let targets = MLXArray(Array(answer[row..<(row + count)])).expandedDimensions(axis: -1)
            let picked = takeAlong(softmax(logits, axis: -1, precise: true), targets, axis: -1)
            probabilities += picked.reshaped([-1]).asArray(Float.self)
            row += count
        }

        let span = max(0, end - start) / Double(answer.count)
        return pieces(answer.map(Int.init), probabilities: probabilities.map(Double.init), tokenizer: tokenizer).map {
            WordConfidence.Token(text: $0.text, start: start + span * Double($0.tokens.lowerBound),
                                 end: start + span * Double($0.tokens.upperBound), probability: $0.probability)
        }
    }

    /// Qwen2's pre-tokenizer (from its tokenizer.json): contractions, letter
    /// runs with one leading non-letter, single digits, punctuation runs and
    /// whitespace. speech-swift's `encode` splits only at spaces, which yields
    /// token boundaries the model never produces ("Hello," as one piece), so
    /// each pre-token is encoded on its own.
    static let pretokenizer = try! NSRegularExpression(pattern:
        #"(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?\p{L}+|\p{N}| ?[^\s\p{L}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+"#)

    /// A model folder's tokenizer (vocab.json with merges.txt beside it).
    static func tokenizer(vocabulary: URL) -> Qwen3Tokenizer? {
        let tokenizer = Qwen3Tokenizer()
        return (try? tokenizer.load(from: vocabulary)) != nil ? tokenizer : nil
    }

    static func pretokens(_ text: String) -> [String] {
        pretokenizer.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { String(text[$0]) }
        }
    }

    static func encode(_ text: String, tokenizer: Qwen3Tokenizer) -> [Int] {
        pretokens(text).flatMap { tokenizer.encode($0) }
    }

    struct Piece: Equatable {
        var text: String
        var tokens: Range<Int>
        var probability: Double
    }

    /// The text the tokens add, read from decoded prefixes. A character split
    /// across byte-level tokens (Chinese, emoji) belongs to all of them, so a
    /// token that completes no character joins the next piece, which keeps the
    /// lowest probability among its tokens.
    static func pieces(_ tokens: [Int], probabilities: [Double], tokenizer: Qwen3Tokenizer) -> [Piece] {
        var pieces: [Piece] = []
        var previous = ""
        var pendingStart = 0
        var pending = 1.0
        for index in tokens.indices {
            pending = min(pending, probabilities[index])
            let decoded = tokenizer.decode(tokens: Array(tokens[...index]))
            // An incomplete UTF-8 sequence decodes to U+FFFD at the end.
            guard !decoded.hasSuffix("\u{FFFD}"), decoded.hasPrefix(previous) else { continue }
            let text = String(decoded.dropFirst(previous.count))
            // `decode` trims a trailing space; it reappears before the next word.
            guard !text.isEmpty else { continue }
            pieces.append(Piece(text: text, tokens: pendingStart..<(index + 1), probability: pending))
            previous = decoded
            pendingStart = index + 1
            pending = 1.0
        }
        return pieces
    }
}
