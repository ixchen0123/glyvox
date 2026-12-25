import GlyvoxCore

/// The title field of the transcript editor. It shows an unnamed recording in the interface language,
/// but nothing is saved until a person types another title (AD-380).
struct TranscriptTitleField {
    /// Kept as typed: the field must not translate a word while a longer title is being written.
    private var typed: String?
    private let titles: RecordingTitle

    init(titles: RecordingTitle = .localized) { self.titles = titles }

    func text(_ document: TranscriptDocument, saved: TranscriptDocument, asset: RecordingAsset?) -> String {
        if let typed, title(for: typed, saved: saved, asset: asset) == document.title { return typed }
        return document.title == saved.title ? titles.text(saved.title, asset: asset) : document.title
    }

    /// The title to keep for what was typed. The shown name typed back is no change.
    mutating func type(_ text: String, saved: TranscriptDocument, asset: RecordingAsset?) -> String {
        typed = text
        return title(for: text, saved: saved, asset: asset)
    }

    private func title(for text: String, saved: TranscriptDocument, asset: RecordingAsset?) -> String {
        text == titles.text(saved.title, asset: asset) ? saved.title : text
    }
}
