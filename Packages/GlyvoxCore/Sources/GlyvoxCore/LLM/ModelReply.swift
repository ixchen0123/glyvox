import Foundation

/// The answer inside a model's reply, cut out by structure alone (AD-225).
///
/// Providers separate reasoning into their own fields (Anthropic `thinking`
/// blocks, Gemini `thought` parts, `reasoning_content` and `reasoning` on
/// OpenAI-compatible servers), and every refiner reads only the answer field.
/// Some servers still put the reasoning into that field: DeepSeek R1, Qwen3 and
/// QwQ chat templates wrap it in think tags or open the tag in the prompt so only
/// the closing tag comes back, and gpt-oss writes Harmony channels that a server
/// may pass through or flatten into "analysis…assistantfinal…". This removes what
/// is delimited; reasoning written as prose is `RefinementFidelity`'s to reject.
public enum ModelReply {
    /// Tag names models use for reasoning blocks, matched without case.
    static let reasoningTagNames = ["think", "thinking", "reasoning", "reflection", "thought"]

    public static func finalText(_ raw: String) -> String {
        var text = harmonyFinal(raw) ?? raw
        text = removingReasoningBlocks(text)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = unfenced(text)
        if text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\""), !text.dropFirst().dropLast().contains("\"") {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }

    // MARK: - Harmony (gpt-oss)

    static let harmonyFinalMarker = "<|channel|>final<|message|>"
    static let harmonyStops = ["<|end|>", "<|return|>", "<|call|>"]

    /// The final channel of a Harmony reply, with or without its special tokens.
    /// nil when the reply is not Harmony.
    static func harmonyFinal(_ text: String) -> String? {
        if let marker = text.range(of: harmonyFinalMarker, options: .backwards) {
            var answer = text[marker.upperBound...]
            if let stop = harmonyStops.compactMap({ answer.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
                answer = answer[..<stop.lowerBound]
            }
            return String(answer)
        }
        // Special tokens dropped by the server: "analysisWe need…assistantfinalAnswer".
        let trimmed = text.drop(while: \.isWhitespace)
        if trimmed.hasPrefix("analysis"), let marker = text.range(of: "assistantfinal", options: .backwards) {
            return String(text[marker.upperBound...])
        }
        return nil
    }

    // MARK: - Think tags

    /// Removes complete reasoning blocks, and everything before a closing tag
    /// whose opening tag the chat template already wrote into the prompt.
    /// An opening tag that is never closed is left for the fidelity check.
    static func removingReasoningBlocks(_ text: String) -> String {
        var result = text
        for name in reasoningTagNames {
            let pair = "(?is)<\(name)(?:\\s[^>]*)?>.*?</\(name)\\s*>"
            if let regex = try? NSRegularExpression(pattern: pair) {
                result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
            }
            let closing = "(?is)\\A.*</\(name)\\s*>"
            if let regex = try? NSRegularExpression(pattern: closing),
               regex.firstMatch(in: result, range: NSRange(result.startIndex..., in: result)) != nil,
               result.range(of: "<\(name)", options: .caseInsensitive) == nil {
                result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: "")
            }
        }
        return result
    }

    // MARK: - Wrapping

    /// A reply wrapped whole in a code fence, with or without a language name.
    static func unfenced(_ text: String) -> String {
        guard text.hasPrefix("```") else { return text }
        var lines = text.components(separatedBy: "\n")
        lines.removeFirst()
        if lines.last?.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
