import Foundation

/// What a recording without a name is called. The library, a transcript and a command's output keep
/// one fixed English title; people read it in the interface language (AD-380).
public struct RecordingTitle: Sendable {
    public static let localized = RecordingTitle(bundle: .module)

    private let bundle: Bundle

    private init(bundle: Bundle) { self.bundle = bundle }
    /// Nil when the interface does not come in this language.
    init?(language: String) {
        guard let path = Bundle.module.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return nil }
        self.bundle = bundle
    }

    func unnamed(_ source: RecordingAsset.Source?) -> String {
        source == .imported
            ? String(localized: "Imported Recording", bundle: bundle, comment: "Title of an imported recording nobody named")
            : String(localized: "Recording", bundle: bundle, comment: "Title of a recording nobody named")
    }

    /// The saved title as people read it. A name somebody chose stays as written, also when it is
    /// the word "Recording": the recording then has a name of its own, or it came from a file called
    /// that. Without the recording, only the words can tell.
    public func text(_ saved: String, asset: RecordingAsset?) -> String {
        if MeetingLibraryEntry.isGeneratedTitle(saved) { return asset?.title ?? unnamed(asset?.source) }
        guard asset?.title == nil else { return saved }
        let sources: [RecordingAsset.Source] = asset.map { [$0.source] } ?? [.meeting, .imported]
        return sources.first { MeetingLibraryEntry.defaultTitle(for: $0) == saved }.map { unnamed($0) } ?? saved
    }

    /// The saved default titles that people read as something containing these words.
    func savedTitles(matching query: String) -> [String] {
        guard let search = TextSearch(query) else { return [] }
        return [RecordingAsset.Source.meeting, .imported]
            .filter { search.matches(unnamed($0)) }
            .map { MeetingLibraryEntry.defaultTitle(for: $0) }
    }
}
