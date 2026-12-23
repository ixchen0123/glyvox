import Foundation

/// What the user is looking at when they dictate. Everything is optional;
/// the pipeline degrades gracefully when Accessibility is unavailable.
public struct AppContext: Codable, Sendable, Equatable {
    public var bundleId: String?
    public var appName: String?
    public var windowTitle: String?
    public var url: String?
    /// At most `maximumSelectionCharacters` when read from another app (`setSelection`).
    public var selectedText: String?
    /// More was selected than `selectedText` holds.
    public private(set) var selectionIsTruncated = false
    public var textBeforeCursor: String?
    public var textAfterCursor: String?
    /// Final text of the last few dictations into the same app (oldest first).
    public var recentDictations: [String]
    /// Process id of the app that was frontmost when recording started.
    public var processID: Int32?

    public init(
        bundleId: String? = nil,
        appName: String? = nil,
        windowTitle: String? = nil,
        url: String? = nil,
        selectedText: String? = nil,
        textBeforeCursor: String? = nil,
        textAfterCursor: String? = nil,
        recentDictations: [String] = [],
        processID: Int32? = nil
    ) {
        self.bundleId = bundleId
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.selectedText = selectedText
        self.textBeforeCursor = textBeforeCursor
        self.textAfterCursor = textAfterCursor
        self.recentDictations = recentDictations
        self.processID = processID
    }

    public static let empty = AppContext()

    /// The most selected text a refinement request carries (AD-261). `PromptBuilder` cuts at the
    /// same number; `AppContextTests` fails when the two differ.
    public static let maximumSelectionCharacters = 4_000

    /// Keeps the beginning of a long selection and remembers that there was more.
    public mutating func setSelection(_ text: String) {
        let kept = text.prefix(Self.maximumSelectionCharacters)
        selectedText = String(kept)
        selectionIsTruncated = kept.endIndex < text.endIndex
    }

    /// More is selected than one request can carry, so no answer may replace it.
    public var exceedsSelectionLimit: Bool {
        selectionIsTruncated || selectedText.map { !$0.dropFirst(Self.maximumSelectionCharacters).isEmpty } ?? false
    }

    /// What a refinement request gets (AD-261). An answer about the beginning of a longer
    /// selection would drop the rest once pasted, so that selection is left out and only the
    /// spoken words are refined. Delivery still decides by the full context.
    var forRefinement: AppContext {
        guard exceedsSelectionLimit else { return self }
        var context = self
        context.selectedText = nil
        context.selectionIsTruncated = false
        return context
    }

    public var hasSelection: Bool {
        if selectionIsTruncated { return true }
        guard let s = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        return !s.isEmpty
    }
}
