import Foundation

public enum InsertionMethod: String, Codable, CaseIterable, Sendable, Identifiable {
    /// Legacy automatic setting; uses the same validated paste path as `paste`.
    case auto
    /// Always paste (clipboard is restored after confirmed delivery).
    case paste
    public var id: String { rawValue }
}

/// What the destination is known to have received.
public enum TextDeliveryStatus: String, Sendable, Codable, CaseIterable {
    /// The original field shows the text (or a script completed).
    case delivered
    /// One paste reached a validated editor that draws its own text and exposes
    /// none to read back (`TextInserter.drawsOwnText`: Warp, Zed, GPU terminals), or a
    /// terminal whose program shows it differently (`TextInserter.mayNotShowPaste`) or whose
    /// field empties itself (`TextInserter.neverShowsPaste`).
    /// Not a failure: there is simply nothing that could confirm it.
    case sentUnverified
    /// Nothing was sent, or a paste that could have been confirmed was not.
    case notDelivered
}

/// Why cursor delivery left the text on the clipboard. A stable code for the
/// local delivery counters and the log: never text, field contents or a reason
/// shown to the user (that is `InsertionResult.detail`).
public enum InsertionFailure: String, Sendable, Codable, CaseIterable {
    /// Accessibility access is off, so nothing could be validated or pasted.
    case accessibilityOff
    /// macOS lets Glyvox control only some apps, and not this one.
    case appNotAllowed
    /// The lock screen or another user's session is in front (AD-330).
    case away
    /// No destination app was captured.
    case noDestination
    /// The destination app quit or could not be brought back.
    case destinationClosed
    /// Another app is in front or holds keyboard focus.
    case otherApp
    /// The destination app shows another window.
    case otherWindow
    /// Keyboard focus is on another element of the destination app.
    case otherField
    /// Same field, but its caret or selection moved.
    case caretMoved
    /// The field was found only at delivery and holds selected text a paste would replace.
    case selectedText
    /// The paste went to a destination without a readable field and caret.
    case caretless
    /// The paste was posted but the field still shows its earlier text.
    case pasteIgnored
    /// The field changed after the paste, but not to the expected text.
    case textDiffers
    /// The clipboard could not be written or changed before the paste.
    case clipboard
    /// The paste key event could not be posted.
    case pasteNotPosted
    /// A retry for a caretless destination only copies.
    case retryCaretless
    /// Dictated while Glyvox itself was in front.
    case glyvox
}

public struct InsertionResult: Sendable, Equatable {
    public enum Method: String, Sendable {
        case accessibility, paste, clipboardOnly
        /// Onboarding practice's own editor received the text directly.
        case practiceEditor
    }
    public let method: Method
    public let notice: String?
    /// Recovery messages stay readable; an intentional copy is only a confirmation.
    public var noticeRequiresAttention = true
    /// Why the text was copied instead of pasted, for History; the HUD shows only `notice`.
    public var detail: String?
    /// False only for a paste into a validated editor or terminal that may never show it.
    public var isVerified = true
    /// False where Return must never follow the paste, whatever asked for it: no caret showed where
    /// it would land, and in a document it only adds a line (AD-373).
    var allowsReturn = true
    /// Why the text was not delivered, for the local counters; nil when it was.
    public var failure: InsertionFailure?
    /// `notice` tells people to copy the text from History, which holds only once it is saved there (AD-358).
    var pointsToHistory = false
    /// The paste replaced something that cannot be put back, since its app did not hand it over in time (AD-447).
    var losesClipboard = false
    /// Cancelled before anything was written.
    var isCancelled = false
    static let cancelled = InsertionResult(method: .clipboardOnly, notice: nil, isCancelled: true)
    public var delivery: TextDeliveryStatus {
        method == .clipboardOnly ? .notDelivered : (isVerified ? .delivered : .sentUnverified)
    }
    /// True only when the destination confirmed the text.
    public var didInsert: Bool { delivery == .delivered }
    /// True when the text reached the destination, confirmed or not.
    public var wasSent: Bool { delivery != .notDelivered }
}
