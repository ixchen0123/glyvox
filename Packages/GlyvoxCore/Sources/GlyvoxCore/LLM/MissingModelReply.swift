import Foundation

/// Recognizes a provider's answer that it does not serve the requested model: a retired
/// one, a mistyped one or one this account cannot use. Each provider words it its own way,
/// and a 404 alone can also mean a wrong server address.
enum MissingModelReply {
    /// Error codes that mean exactly this: OpenAI, Groq, Cerebras and LM Studio.
    private static let codes: Set<String> = ["model_not_found", "model_decommissioned", "model_deprecated"]
    /// Said together with the model's name.
    private static let phrases = [
        "not found", "does not exist", "no longer available", "no longer supported", "decommissioned",
        "not a valid model", "no endpoints found for", "may not exist", "is not supported when using codex",
    ]

    static func matches(status: Int, body: String, model: String) -> Bool {
        // 0 and 1: Claude Code and Codex report the provider's answer without its status.
        // 403 counts by its code alone: a project without access to the model, not a refused key.
        guard [0, 1, 400, 403, 404, 410].contains(status), !model.isEmpty else { return false }
        let object = body.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
        let fields = strings(in: object)
        if fields.contains(where: { codes.contains($0.key == "code" || $0.key == "type" ? $0.value : "") }) { return true }
        guard status != 403 else { return false }
        // Anthropic: {"type":"not_found_error","message":"model: claude-…"}
        if fields.contains(where: { $0.value == "not_found_error" }),
           fields.contains(where: { $0.key == "message" && $0.value.hasPrefix("model:") }) { return true }
        let text = (object == nil ? body : fields.filter { $0.key != "code" && $0.key != "type" }.map(\.value).joined(separator: "\n")).lowercased()
        return text.contains(model.lowercased()) && phrases.contains(where: text.contains)
    }

    private static func strings(in object: Any?, key: String = "") -> [(key: String, value: String)] {
        switch object {
        case let text as String: [(key, text)]
        case let fields as [String: Any]: fields.flatMap { strings(in: $0.value, key: $0.key) }
        case let list as [Any]: list.flatMap { strings(in: $0, key: key) }
        default: []
        }
    }
}
