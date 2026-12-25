import Foundation

public enum TranscriptExport {
    public enum Format: String, CaseIterable, Sendable { case txt, json, srt, vtt }
    /// `title` heads the TXT file when people read another one than was saved (AD-380). JSON keeps the saved title.
    public static func data(_ source: TranscriptDocument, format: Format, original: Bool = false, title: String? = nil) throws -> Data {
        var document = source
        if original {
            for index in document.turns.indices {
                document.turns[index].editedText = nil
                document.turns[index].speaker = document.turns[index].originalSpeaker
            }
            document.summary = nil
        }
        if format == .json {
            // Pauses only help place subtitles; the exported format does not change.
            for index in document.words.indices { document.words[index].pauses = nil }
            struct Export: Encodable {
                let title: String
                let createdAt: Date
                let originalWords: [TranscriptWord]
                let turns: [TranscriptTurn]
                let speakers: [String: String]
                let summary: String?
                let gaps: [TranscriptGap]?
            }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            return try encoder.encode(Export(title: document.title, createdAt: document.createdAt,
                originalWords: document.words, turns: document.turns, speakers: document.givenSpeakerNames, summary: document.summary,
                gaps: document.hasGaps ? document.gaps : nil))
        }
        if document.configuration.dictation != nil {
            guard format == .txt else { throw MediaError.unavailable }
            return Data(document.readableText(original: false).utf8)
        }
        let labels = TranscriptDocument.OutputSpeakerLabels(document)
        if format == .txt {
            let text = document.passages.map { passage in
                switch passage {
                case .turn(let index):
                    let turn = document.turns[index]
                    return "[\(timestamp(turn.start, decimal: "."))] \(labels.prefix(turn.speaker))\(turn.text.trimmingCharacters(in: .whitespacesAndNewlines))"
                case .gap(let gap): return gap.mark
                }
            }.joined(separator: "\n\n")
            return Data(((title ?? document.title) + "\n\n" + text).utf8)
        }
        let separator = format == .srt ? "," : "."
        var result = format == .vtt ? "WEBVTT\n\n" : ""
        // A comment, which players do not show. SRT has none, and a cue would pass for speech.
        if format == .vtt, let gaps = document.gaps, !gaps.isEmpty {
            result += "NOTE\n" + gaps.map(\.mark).joined(separator: "\n") + "\n\n"
        }
        for (index, cue) in SubtitleCues.make(document).enumerated() {
            result += "\(index + 1)\n\(timestamp(cue.start, decimal: separator)) --> \(timestamp(cue.end, decimal: separator))\n"
            let text = (labels.prefix(cue.speaker) + cue.text).replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
            result += (format == .vtt ? text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") : text) + "\n\n"
        }
        return Data(result.utf8)
    }
    private static func timestamp(_ seconds: Double, decimal: String) -> String {
        timestamp(Int((max(0, seconds.isFinite ? seconds : 0) * 1000).rounded()), decimal: decimal)
    }
    private static func timestamp(_ milliseconds: Int, decimal: String) -> String {
        String(format: "%02d:%02d:%02d%@%03d", milliseconds / 3_600_000, milliseconds / 60_000 % 60,
                      milliseconds / 1000 % 60, decimal, milliseconds % 1000)
    }
}
