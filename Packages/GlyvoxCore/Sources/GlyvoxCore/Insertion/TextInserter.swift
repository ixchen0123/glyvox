#if os(macOS)
// Cursor insertion through Accessibility and synthetic paste; macOS only.

import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation
import os

/// Local insertion identity, never serialized or sent to a provider.
/// With `element` and `selection`, delivery requires that field and caret.
/// Without them the target is the process and its focused window: editors that
/// draw their own text (Zed, Warp, other GPU terminals), but also any app that
/// exposed no caret in time, such as Finder or a page without a focused field.
@MainActor
public struct InsertionTarget {
    let processID: Int32
    let bundleID: String?
    let element: AXUIElement?
    let selection: CFRange?
    var window: AXUIElement? = nil
    /// Found only at delivery, so text selected there was never meant to be replaced (AD-261).
    fileprivate(set) var wasFoundAtDelivery = false
    /// An edit belongs only where its selection was read.
    var isEdit = false
    /// The field is an xterm.js terminal's hidden input, which empties itself on every paste
    /// (`TextInserter.isXtermInput`). Read once with the field, never decided again later.
    fileprivate(set) var isXtermInput = false
    /// The field is Google's own keyboard input for a document, presentation or spreadsheet, read once
    /// like the class above (`TextInserter.googleInput`). Without a caret it also names the focused element.
    fileprivate(set) var googleInput: GoogleInput?

    struct GoogleInput {
        let field: AXUIElement
        /// Its text goes to the page and never shows here. False while a cell is being edited.
        let hidesText: Bool
    }

    fileprivate enum ReviewEvidence: Equatable {
        case selection(hash: Int)
        case caret(count: Int, nearbyHash: Int?)
    }
    fileprivate var reviewEvidence: ReviewEvidence? = nil

    /// No field and caret could be captured, so read-back cannot confirm a paste.
    var isCaretless: Bool { element == nil || selection == nil }
}

/// Puts text at the cursor of the app the user was dictating into.
@MainActor
public final class TextInserter {
    /// The screen is locked or shows another user. The lock key is undocumented and only there
    /// while locked. Without it the checks of app, field and caret still decide a paste.
    /// Whatever cannot be read counts as present: shortcuts do nothing while someone is away (AD-339).
    public static func sessionIsAway(_ session: [String: Any]? = CGSessionCopyCurrentDictionary() as? [String: Any]) -> Bool {
        guard let session else { return false }
        return session[kCGSessionOnConsoleKey as String] as? Bool == false
            || session["CGSSessionScreenIsLocked"] as? Bool == true
    }

    /// The OS boundary is injectable so regression tests execute capture,
    /// validation and delivery together without touching real apps or clipboard.
    @MainActor
    struct Environment {
        struct Application {
            let processID: Int32
            let bundleID: String?
        }
        var frontmostApplication: () -> Application?
        var application: (Int32) -> Application?
        var activate: (Int32) -> Bool
        var isTrusted: () -> Bool
        var applicationFocus: (Int32) -> AXUIElement?
        var systemFocus: () -> AXUIElement?
        var focusedWindow: (Int32) -> AXUIElement?
        var processID: (AXUIElement) -> Int32?
        var readAttribute: (AXUIElement, CFString) -> (AXError, CFTypeRef?)
        var enableWebAccessibility: (Int32) -> Bool
        var postPaste: () -> Bool
        var pasteboard: NSPasteboard
        var readText: (AXUIElement, CFRange) -> String? = { _, _ in nil }
        /// One parameterized Accessibility request, given up after that many seconds.
        var readParameterized: (AXUIElement, CFString, CFTypeRef, TimeInterval) -> CFTypeRef? = { _, _, _, _ in nil }
        /// One plain Accessibility request to an element other than the focused one, which carries no
        /// time limit of its own, given up after that many seconds.
        var readRelated: (AXUIElement, CFString, TimeInterval) -> CFTypeRef? = { _, _, _ in nil }
        /// Presses Return with no modifiers (AD-104).
        var postReturn: () -> Bool = { false }
        /// Modifier keys currently held, in `CGEventFlags` bits.
        var modifierFlags: () -> UInt64 = { 0 }
        /// Whether macOS lets Glyvox control the app with this bundle ID; nil when it cannot tell.
        var mayControl: (String?) -> Bool? = { _ in true }
        /// The screen is locked or shows another user, so a key could reach the wrong place.
        var isAway: () -> Bool = { false }

        static var live: Environment {
            Environment(frontmostApplication: {
                NSWorkspace.shared.frontmostApplication.map { Application(processID: $0.processIdentifier, bundleID: $0.bundleIdentifier) }
            }, application: { pid in
                guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated else { return nil }
                return Application(processID: app.processIdentifier, bundleID: app.bundleIdentifier)
            }, activate: { NSRunningApplication(processIdentifier: $0)?.activate() == true },
            isTrusted: { AccessibilityAccess.current != .none }, applicationFocus: { copyFocus(in: AXUIElementCreateApplication($0)) },
            systemFocus: { copyFocus(in: AXUIElementCreateSystemWide()) },
            focusedWindow: { copyFocus(in: AXUIElementCreateApplication($0), attribute: kAXFocusedWindowAttribute) },
            processID: { element in
                var pid: pid_t = 0
                return AXUIElementGetPid(element, &pid) == .success ? pid : nil
            }, readAttribute: { element, attribute in
                var ref: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, attribute, &ref)
                return (status, ref)
            }, enableWebAccessibility: { pid in
                guard AccessibilityAccess.current != .none else { return false }
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.3)
                return AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
            }, postPaste: { postCommandV() }, pasteboard: .general, readText: { element, range in
                var range = range
                guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
                var ref: CFTypeRef?
                guard AXUIElementCopyParameterizedAttributeValue(element,
                    kAXStringForRangeParameterizedAttribute as CFString, parameter, &ref) == .success else { return nil }
                return ref as? String
            }, readParameterized: { element, attribute, parameter, seconds in
                // Zero would mean the system's own, much longer limit.
                AXUIElementSetMessagingTimeout(element, Float(max(0.01, seconds)))
                defer { AXUIElementSetMessagingTimeout(element, 0.3) }
                var ref: CFTypeRef?
                guard AXUIElementCopyParameterizedAttributeValue(element, attribute, parameter, &ref) == .success else { return nil }
                return ref
            }, readRelated: { element, attribute, seconds in
                AXUIElementSetMessagingTimeout(element, Float(max(0.01, seconds)))
                defer { AXUIElementSetMessagingTimeout(element, 0.3) }
                var ref: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
                return ref
            }, postReturn: { postReturnKey() },
            modifierFlags: { CGEventSource.flagsState(.combinedSessionState).rawValue },
            mayControl: { AccessibilityAccess.mayControl($0) },
            isAway: { sessionIsAway() })
        }

        private static func copyFocus(in root: AXUIElement,
                                      attribute: String = kAXFocusedUIElementAttribute) -> AXUIElement? {
            AXUIElementSetMessagingTimeout(root, 0.3)
            var ref: CFTypeRef?
            guard AXUIElementCopyAttributeValue(root, attribute as CFString, &ref) == .success,
                  let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
            let element = ref as! AXUIElement
            AXUIElementSetMessagingTimeout(element, 0.3)
            return element
        }
    }

    private let environment: Environment
    private static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "insert")
    /// How long the pasted text stays on the clipboard before the previous contents return.
    /// Counted from the paste; delivery returns before it ends so the next dictation can start.
    public var restoreDelay: TimeInterval = 1.0
    private typealias ClipboardItems = [ClipboardReader.Item]
    /// One confirmed paste's restoration, owned by the inserter rather than the
    /// dictation: it survives cancellation and a newer paste can take it over.
    private struct PendingRestoration {
        let id: UUID
        let pasteboard: NSPasteboard
        let changeCount: Int
        let items: ClipboardItems
        let task: Task<Void, Never>
        /// Nothing confirmed that the receiver read the clipboard yet.
        let waitsForReceiver: Bool
        /// When an unverified paste's receiver window ends (its restore deadline).
        let deadline: ContinuousClock.Instant
    }
    private var pendingRestoration: PendingRestoration?
    /// True while a confirmed or unverified paste's text still waits to be
    /// replaced by the clipboard it displaced.
    public var hasPendingClipboardRestoration: Bool { pendingRestoration != nil }
    /// A caretless editor cannot prove it read the clipboard, so its restore
    /// waits longer than a confirmed paste's: a busy receiver still reads the
    /// transcript, not the clipboard it displaced. Quit waits it out too.
    public var unverifiedRestoreDelay: TimeInterval = 2.0

    /// Bundle-ID prefixes of editors and terminals that draw their own text and
    /// never publish a caret through Accessibility. This is the only place the
    /// list lives. A caretless target from one of these apps gets one paste that
    /// is reported as sent unverified. Every other caretless target (Finder,
    /// Preview, System Settings, a web page without a focused field, an Electron
    /// app that never exposed its editor) keeps the transcript on the clipboard
    /// with a recovery notice. Terminal and iTerm2 publish a caret and their text,
    /// so they are not listed here (`caretTerminalBundlePrefixes`).
    public static let selfDrawingEditorBundlePrefixes = [
        "dev.warp.Warp",            // Warp (Stable, Preview)
        "dev.zed.Zed",              // Zed (Stable, Preview, Nightly)
        "com.mitchellh.ghostty",    // Ghostty
        "net.kovidgoyal.kitty",     // kitty
        "org.alacritty",            // Alacritty
        "com.github.wez.wezterm",   // WezTerm
    ]

    /// True for an app in `selfDrawingEditorBundlePrefixes`.
    public static func drawsOwnText(bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return selfDrawingEditorBundlePrefixes.contains { bundleID.hasPrefix($0) }
    }

    /// Terminals whose field and caret are validated like any editor's, but whose text belongs to
    /// the program running inside. A shell echoes a paste; Claude Code folds a long one into
    /// "[Pasted text #1 +12 lines]", wraps it, redraws the screen and keeps its own cursor. The
    /// words then arrived without ever being readable, which is no failure (AD-369).
    public static let caretTerminalBundlePrefixes = ["com.apple.Terminal", "com.googlecode.iterm2"]

    /// The class xterm.js gives the hidden text area that holds its keyboard focus. VS Code,
    /// Cursor and most web-based terminals use xterm.js, beside editors that can be read back, so
    /// the field tells them apart and the app never does (AD-372). Its label is translated.
    static let xtermInputClass = "xterm-helper-textarea"

    /// The IDs Google gives the hidden inputs of a document or presentation and of a spreadsheet. The
    /// page draws the text itself, so neither ever shows a paste (AD-373). In Docs and Slides the ID
    /// belongs to an empty element beside the input (`isBesideGoogleInputID`); only with the page's
    /// screen reader support on do Chromium browsers report that element as the focused one.
    static let googleDocumentInputID = "docs-texteventtarget-descendant"
    static let googleSheetInputID = "waffle-rich-text-editor"
    /// Google's frame holds two elements. A web area with more is an ordinary page.
    static let maximumGoogleFrameChildren = 4

    /// One bounded read of the captured field. Only that exact class or ID counts: an app that does
    /// not publish classes, a failed read or any other answer leaves an ordinary field. Only a web
    /// field answers the first question, so no other field is asked for its ID.
    private func recognizeWebInput(_ field: AXUIElement, in target: inout InsertionTarget) {
        let (status, ref) = environment.readAttribute(field, "AXDOMClassList" as CFString)
        guard status == .success || status == .noValue else { return }
        if status == .success, let classes = ref as? [String], classes.contains(Self.xtermInputClass) {
            target.isXtermInput = !target.isCaretless
            return
        }
        target.googleInput = googleInput(field)
    }

    private func googleInput(_ field: AXUIElement) -> InsertionTarget.GoogleInput? {
        let (status, ref) = environment.readAttribute(field, "AXDOMIdentifier" as CFString)
        guard status == .success || status == .noValue else { return nil }
        switch ref as? String ?? (ref == nil ? "" : nil) {
        case "": return isBesideGoogleInputID(field) ? .init(field: field, hidesText: true) : nil
        case Self.googleDocumentInputID: return .init(field: field, hidesText: true)
        case Self.googleSheetInputID:
            // Only line breaks while a cell is selected; a cell being edited shows its text here.
            let (status, value) = environment.readAttribute(field, kAXValueAttribute as CFString)
            return .init(field: field, hidesText: status == .success && (value as? String)?.allSatisfy(\.isWhitespace) == true)
        default: return nil
        }
    }

    /// Whether a field without an ID is the input of a Google document or presentation: directly in a
    /// web area of a few elements, one of which has exactly Google's ID. Nothing further up or down
    /// is read, and all requests together share `webReadTime`.
    private func isBesideGoogleInputID(_ field: AXUIElement) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: webReadTime)
        func ask(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { return nil }
            return environment.readRelated(element, attribute as CFString, left / .seconds(1))
        }
        guard let parent = ask(field, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
        let frame = parent as! AXUIElement
        guard ask(frame, kAXRoleAttribute) as? String == "AXWebArea",
              let children = ask(frame, kAXChildrenAttribute) as? [AXUIElement],
              children.count <= Self.maximumGoogleFrameChildren,
              children.contains(where: { CFEqual($0, field) }) else { return false }
        return children.contains { !CFEqual($0, field) && ask($0, "AXDOMIdentifier") as? String == Self.googleDocumentInputID }
    }

    /// Whether no read-back could ever confirm the paste, so waiting for one only holds up the
    /// next dictation: an editor that draws its own text without a caret, an xterm.js terminal,
    /// which hands the text to the program inside and empties its field, or Google's hidden input.
    /// An edit there still reports the missing confirmation, as in Terminal.
    private static func neverShowsPaste(_ target: InsertionTarget) -> Bool {
        if !target.isEdit, target.googleInput?.hidesText == true { return true }
        if target.isCaretless { return drawsOwnText(bundleID: target.bundleID) }
        return target.isXtermInput && !target.isEdit
    }

    /// Whether a paste into a validated field and caret counts as sent, not failed, when the
    /// field never shows it. Nothing before the paste is relaxed, and without a caret only
    /// `drawsOwnText` counts. An edit in a terminal still says so: ⌘V goes to the prompt there
    /// and never replaces the selected text.
    private static func mayNotShowPaste(_ target: InsertionTarget) -> Bool {
        guard !target.isCaretless, let bundleID = target.bundleID else { return false }
        if drawsOwnText(bundleID: bundleID) { return true }
        return !target.isEdit && isCaretTerminal(bundleID)
    }

    private static func isCaretTerminal(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return caretTerminalBundlePrefixes.contains { bundleID.hasPrefix($0) }
    }

    /// A posted event has no acknowledgement. Wait only for read-only evidence
    /// from the original field; an unobservable or slow receiver keeps the text.
    /// Chromium-based apps publish their accessibility tree after rendering, so
    /// a busy Electron window can show the pasted text later than a second.
    /// A confirmed paste still returns as soon as the text appears.
    var confirmationTimeout: Duration = .seconds(2)
    /// How long a reviewed paste waits for its field to have the keyboard again.
    var reviewedFocusTimeout: Duration = .seconds(1)
    /// For all requests of one reading of a web body, or of the elements beside a web field, together;
    /// a slower one keeps the recovery notice.
    var webReadTime: Duration = .milliseconds(200)
    /// How long a recording waits for its destination to settle.
    var captureTimeout: Duration = .milliseconds(1500)
    /// The time behind clipboard restores and receiver windows; tests replace it (AD-316).
    struct Clock {
        var now: @MainActor () -> ContinuousClock.Instant = { .now }
        /// Returns early when its task is cancelled.
        var sleep: @MainActor (ContinuousClock.Instant) async -> Void = { try? await ContinuousClock().sleep(until: $0) }
        /// For the limit on reading the clipboard. Time asleep does not count: the other app slept as well.
        var pause: @MainActor (TimeInterval) async -> Void = { try? await OperationDeadline.sleep($0) }
    }
    var clock = Clock()

    public init() { environment = .live }
    init(environment: Environment) { self.environment = environment }
    /// The live OS boundary with a disposable pasteboard (tests).
    init(pasteboard: NSPasteboard) {
        var environment = Environment.live
        environment.pasteboard = pasteboard
        self.environment = environment
    }

    /// The one HUD notice for text that could not be pasted but is on the
    /// clipboard and stays there. The reason goes to History and the log, never the HUD.
    public static var copiedNotice: String { String(localized: "Dictation copied. Press ⌘V to paste.", bundle: .module) }
    /// The same after a paste that was posted but never confirmed. The text may already be in
    /// the field, so this does not ask for another ⌘V.
    /// Copy Only shows it as well: that profile never pastes.
    public static var unconfirmedNotice: String { String(localized: "Dictation copied", bundle: .module) }
    /// After a paste whose displaced clipboard cannot return (AD-447).
    static var lostClipboardNotice: String {
        String(localized: "What you copied before couldn’t be restored because its app didn’t respond. Copy it again.", bundle: .module)
    }

    /// What becomes of the clipboard a paste replaces, for whoever owns the dictation.
    public enum OldClipboard: Sendable {
        /// Nothing is written yet, so the dictation can still be cancelled. Usually over within a millisecond.
        case reading
        case read
        /// Its app did not answer, so it cannot return. Known before the paste: the recording window
        /// would otherwise close with the delivery.
        case lost
    }

    /// `allowsUnconfirmedPaste` false (an explicit retry of a kept recording)
    /// copies instead of pasting into a caretless target: its window may now
    /// show something else, and nothing could confirm where the text went.
    /// `onPosted` runs as soon as ⌘V is posted, long before a slow destination confirms it.
    /// `onOldClipboard` follows the reading of the old clipboard, during which cancelling still works.
    public func insert(_ text: String, method: InsertionMethod = .auto, target: InsertionTarget? = nil,
                       allowsUnconfirmedPaste: Bool = true, onDelivered: (() -> Void)? = nil, onPosted: (() -> Void)? = nil,
                       onOldClipboard: ((OldClipboard) -> Void)? = nil) async -> InsertionResult {
        guard !text.isEmpty else { return InsertionResult(method: .clipboardOnly, notice: nil) }
        guard !Task.isCancelled else { return .cancelled }

        // A previous unverified paste's receiver may still read the clipboard.
        // Nothing new is written to it until that window has passed.
        await waitForUnverifiedReceiver(of: environment.pasteboard)
        guard !Task.isCancelled else { return .cancelled }

        // Dictated while glyvox itself was in front: there is nowhere sensible to type.
        if let bundle = target?.bundleID, bundle == Bundle.main.bundleIdentifier {
            Self.log.notice("insert: target is glyvox, copied only")
            return copyOnly(text, notice: Self.copiedNotice, requiresAttention: false,
                            failure: .glyvox)
        }

        if let target, target.isCaretless, !allowsUnconfirmedPaste {
            Self.log.notice("insert: retry for a caretless destination, copied only")
            return copyOnly(text, notice: Self.notice(.retryCaretless, target: target), requiresAttention: false, failure: .retryCaretless)
        }

        if let target, target.wasFoundAtDelivery, (target.selection?.length ?? 0) > 0 {
            Self.log.notice("insert: text is selected in the field found at delivery, copied only")
            return copyOnly(text, notice: Self.notice(.selectedText, target: target), detail: Self.explanation(.selectedText),
                            failure: .selectedText)
        }

        // Bring the original app back if focus moved while we were transcribing.
        guard environment.isTrusted() else {
            Self.log.error("insert: Accessibility not granted, copied only")
            return copyOnly(text, notice: Self.copiedNotice,
                            detail: String(localized: "Text insertion isn’t allowed.", bundle: .module),
                            failure: .accessibilityOff)
        }
        // Never bring an app forward behind the lock screen, or wait for one there.
        if environment.isAway() {
            Self.log.notice("insert: the screen is locked or shows another user, copied only")
            return copyOnly(text, notice: Self.notice(.away, target: target), detail: Self.explanation(.away), failure: .away)
        }
        // Do not bring an app forward only to find that macOS would drop the paste.
        if let target, isRefused(target) {
            Self.log.notice("insert: macOS does not allow this app, copied only")
            return copyOnly(text, notice: Self.copiedNotice, detail: Self.explanation(.appNotAllowed), failure: .appNotAllowed)
        }
        let unrestored: InsertionFailure? = if let target { await restoreFocus(to: target) } else { .noDestination }
        guard !Task.isCancelled else { return .cancelled }
        if let unrestored {
            Self.log.notice("insert: destination unavailable reason=\(unrestored.rawValue, privacy: .public)")
            return copyOnly(text, notice: Self.notice(unrestored, target: target), detail: target == nil
                ? String(localized: "Couldn't identify the destination app.", bundle: .module)
                : Self.explanation(unrestored), failure: unrestored)
        }
        guard var target else { return InsertionResult(method: .clipboardOnly, notice: nil) }
        let isGoogleInput = target.googleInput != nil

        // Both persisted settings use one paste operation. AXSelectedText can
        // report writable and still fail or expose a stale value after a write.
        // Probing it by writing made ordinary dictation impossible to recover
        // safely: a subsequent paste could duplicate text. AX is read-only here.
        // Revalidate immediately before changing the clipboard and posting ⌘V.
        guard !Task.isCancelled else { return .cancelled }
        guard await Self.waitForMatch(matches: { self.matches(target) }) else {
            guard !Task.isCancelled else { return .cancelled }
            let reason = mismatch(target) ?? .otherField
            Self.log.notice("insert: destination changed before paste reason=\(reason.rawValue, privacy: .public)")
            return copyOnly(text, notice: Self.notice(reason, target: target), detail: Self.explanation(reason), failure: reason)
        }
        guard !Task.isCancelled else { return .cancelled }
        Self.log.notice("insert: destination matched by \(target.selection == nil ? "app window" : "field and caret", privacy: .public)")
        // With a caret the field was matched above. Without one only the window was, and the paste
        // may be about to reach another field of the page.
        if target.isCaretless, let input = target.googleInput,
           focusedElement(pid: target.processID).map({ CFEqual($0, input.field) }) != true {
            target.googleInput = nil
        }
        let unverifiable = Self.neverShowsPaste(target)
        let body = unverifiable ? nil : webBody(target)
        let readBack = unverifiable ? nil : body.flatMap { bodyReadBack(text, body: $0, target: target) } ?? pasteReadBack(text, target: target)
        guard !Task.isCancelled else { return .cancelled }
        // Reading the baseline and then the old clipboard may wait for other processes. Recheck the
        // field and caret after both, immediately before the only paste.
        let recheck = { [target] () -> InsertionResult? in
            guard let reason = self.mismatch(target) else { return nil }
            Self.log.notice("insert: destination changed before posting reason=\(reason.rawValue, privacy: .public)")
            return self.copyOnly(text, notice: Self.notice(reason, target: target), detail: Self.explanation(reason), failure: reason)
        }
        var result = await insertViaPaste(text, pasteboard: environment.pasteboard,
                                          postPaste: environment.postPaste, recheck: recheck,
                                          confirmation: readBack?.confirmed, diagnose: readBack?.diagnose,
                                          unverifiable: unverifiable,
                                          unconfirmedIsUnverified: Self.mayNotShowPaste(target),
                                          onDelivered: onDelivered, onPosted: onPosted, onOldClipboard: onOldClipboard)
        result.allowsReturn = body == nil && !isGoogleInput
        return result
    }

    /// True only when macOS says no and the app does not let its captured field be read either.
    /// Any other answer pastes, and the read-back decides what happened.
    private func isRefused(_ target: InsertionTarget) -> Bool {
        guard environment.mayControl(target.bundleID) == false else { return false }
        return target.element.flatMap(selection) == nil
    }

    /// History's reason for a destination that could not receive the text.
    private static func explanation(_ failure: InsertionFailure) -> String {
        switch failure {
        case .appNotAllowed: String(localized: "Glyvox isn’t allowed in this app.", bundle: .module)
        case .away: String(localized: "The screen was locked or showed another user, so nothing was pasted.", bundle: .module)
        case .selectedText: String(localized: "Other text was selected there, so nothing was pasted.", bundle: .module)
        default: String(localized: "Destination changed.", bundle: .module)
        }
    }

    /// ⌘V would replace text that is still selected, so those notices do not ask for it.
    private static func notice(_ failure: InsertionFailure, target: InsertionTarget?) -> String {
        failure == .selectedText || target?.isEdit == true ? unconfirmedNotice : copiedNotice
    }

    /// Review can outlive the destination. Never activate an app, recapture
    /// a field, or use the clipboard as a recovery destination after review.
    func insertReviewed(_ text: String, target: InsertionTarget?, onDelivered: (() -> Void)? = nil, onPosted: (() -> Void)? = nil,
                        onOldClipboard: ((OldClipboard) -> Void)? = nil) async -> InsertionResult {
        // No baseline read is needed here. Validate after the receiver wait, once the panel
        // gave the keyboard back, and again immediately before posting, inside insertViaPaste.
        if let target, environment.isTrusted(), isRefused(target) {
            var kept = Self.keptDraft
            kept.detail = Self.explanation(.appNotAllowed)
            kept.failure = .appNotAllowed
            return kept
        }
        guard let target, !text.isEmpty,
              let confirmation = reviewedConfirmation(text, target: target) else { return Self.keptDraft }
        return await insertViaPaste(text, pasteboard: environment.pasteboard, postPaste: environment.postPaste,
                                    confirmation: confirmation, reviewedTarget: target,
                                    onDelivered: onDelivered, onPosted: onPosted, onOldClipboard: onOldClipboard)
    }

    /// The user chose Paste, so this says why nothing arrived. Keeping the draft has its own receipt.
    static var refusedPasteNotice: String {
        String(localized: "Not pasted: the field changed or couldn’t be checked. Copy your text from History.", bundle: .module)
    }

    private static var keptDraft: InsertionResult {
        InsertionResult(method: .clipboardOnly,
            notice: refusedPasteNotice,
            detail: String(localized: "Destination changed.", bundle: .module), pointsToHistory: true)
    }

    private static var clipboardChanged: InsertionResult {
        InsertionResult(method: .clipboardOnly,
            notice: String(localized: "Not pasted: the clipboard changed. Copy your text from History.", bundle: .module),
            failure: .clipboard, pointsToHistory: true)
    }

    private func matchesReview(_ target: InsertionTarget) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        // An app's cached field alone cannot establish current keyboard focus.
        guard !Task.isCancelled, environment.isTrusted(), !environment.isAway(), let field = target.element,
              let bundle = target.bundleID, !isRefused(target), bundle != Bundle.main.bundleIdentifier,
              environment.application(target.processID)?.bundleID == bundle,
              environment.frontmostApplication()?.processID == target.processID else { return false }
        if let window = target.window {
            guard let current = environment.focusedWindow(target.processID), CFEqual(window, current) else { return false }
        }
        guard let focused = environment.systemFocus(), CFEqual(field, focused),
              environment.processID(focused) == target.processID,
              let range = target.selection, Self.selectionMatches(range, selection(focused)),
              let original = target.reviewEvidence,
              reviewEvidence(focused, range: range, deadline: deadline) == original,
              ContinuousClock.now < deadline,
              let current = environment.systemFocus(), CFEqual(current, focused),
              Self.selectionMatches(range, selection(current)) else { return false }
        return ContinuousClock.now < deadline && environment.frontmostApplication()?.processID == target.processID
    }

    private func allowsReviewRead(_ field: AXUIElement) -> Bool {
        let (status, value) = environment.readAttribute(field, kAXSubroleAttribute as CFString)
        // Ordinary text areas often have no subrole. A failed AX request is different.
        if status == .attributeUnsupported || status == .noValue { return true }
        guard status == .success, let subrole = value as? String else { return false }
        return subrole != kAXSecureTextFieldSubrole
    }

    private func characterCount(_ field: AXUIElement) -> Int? {
        let (status, ref) = environment.readAttribute(field, kAXNumberOfCharactersAttribute as CFString)
        guard status == .success, let ref, CFGetTypeID(ref) == CFNumberGetTypeID(),
              let count = ref as? Int, count >= 0 else { return nil }
        return count
    }

    /// AX offsets are UTF-16. Sample both sides in one bounded request so a
    /// beginning or end caret still has evidence. Empty fields need only a count.
    private func reviewEvidence(_ field: AXUIElement, range: CFRange,
                                deadline: ContinuousClock.Instant) -> InsertionTarget.ReviewEvidence? {
        guard ContinuousClock.now < deadline, allowsReviewRead(field), ContinuousClock.now < deadline else { return nil }
        if range.length > 0 {
            guard range.length <= 5000, let hash = rangeHash(field, range: range) else { return nil }
            return .selection(hash: hash)
        }
        guard let count = characterCount(field), range.location <= count, ContinuousClock.now < deadline else { return nil }
        if count == 0 { return .caret(count: 0, nearbyHash: nil) }
        let left = min(8, range.location)
        let right = min(8, count - range.location)
        let sample = CFRange(location: range.location - left, length: left + right)
        guard let hash = rangeHash(field, range: sample, caret: left), ContinuousClock.now < deadline else { return nil }
        return .caret(count: count, nearbyHash: hash)
    }

    /// Never expand the range to complete a boundary emoji or retain the text.
    private func rangeHash(_ field: AXUIElement, range: CFRange, caret: Int? = nil) -> Int? {
        guard let text = environment.readText(field, range), text.utf16.count == range.length else { return nil }
        if let caret {
            let units = Array(text.utf16)
            // AX may bridge a cut surrogate as a replacement character. An
            // ambiguous edge must not make two different emoji look identical.
            guard let first = units.first, let last = units.last,
                  first != 0xFFFD, last != 0xFFFD,
                  !UTF16.isTrailSurrogate(first), !UTF16.isLeadSurrogate(last) else { return nil }
            if caret > 0, caret < units.count,
               UTF16.isLeadSurrogate(units[caret - 1]), UTF16.isTrailSurrogate(units[caret]) { return nil }
        }
        var hasher = Hasher()
        for unit in text.utf16 { hasher.combine(unit) }
        return hasher.finalize()
    }

    /// Read back only the inserted range. A reviewed paste must never request AXValue.
    private func reviewedConfirmation(_ text: String, target: InsertionTarget) -> (() -> Bool)? {
        guard let field = target.element, let range = target.selection, let evidence = target.reviewEvidence else { return nil }
        let length = text.utf16.count
        guard length <= Int.max - range.location else { return nil }
        if case let .caret(count, _) = evidence, count > Int.max - length { return nil }
        let inserted = CFRange(location: range.location, length: length)
        let caret = CFRange(location: range.location + length, length: 0)
        return {
            guard self.environment.isTrusted(), self.environment.processID(field) == target.processID,
                  Self.selectionMatches(caret, self.selection(field)), self.allowsReviewRead(field) else { return false }
            if case let .caret(count, _) = evidence, self.characterCount(field) != count + length { return false }
            guard let actual = self.environment.readText(field, inserted) else { return false }
            return Self.equivalentDeliveredText(actual, text)
        }
    }

    // MARK: - Send

    /// Presses Return once after a delivered paste (AD-104), only while focus
    /// is still in the original field: same process and, when one was captured,
    /// the same element (its caret has moved by the paste). Waits briefly for
    /// held modifiers so Shift cannot turn Return into a new line; the posted
    /// event also carries no modifier flags. Never retried.
    ///
    /// `isWithdrawn` ends that wait at once and is asked again as the last thing before Return.
    /// `willPress` runs in the same step as that answer and the key, so nobody can take the send
    /// back once it is on its way (AD-360).
    public func pressReturn(target: InsertionTarget?, isWithdrawn: () -> Bool = { false },
                            willPress: () -> Void = {}) async -> Bool {
        // `InsertionResult.allowsReturn` already says so; in a document Return only adds a line.
        guard let target, target.googleInput == nil, !Task.isCancelled, environment.isTrusted(), !isRefused(target) else { return false }
        if target.isXtermInput {
            // Its paste is reported before the terminal has read the clipboard, and VS Code reads it
            // asynchronously: a Return sent now could arrive first and submit without the words.
            _ = await Self.waitForMatch(timeout: .seconds(max(0, unverifiedRestoreDelay))) {
                isWithdrawn() || self.pendingRestoration?.waitsForReceiver != true
            }
        }
        _ = await Self.waitForMatch(timeout: .seconds(1)) {
            isWithdrawn() || self.environment.modifierFlags() & Hotkey.relevantModifierMask == 0
        }
        // Asking the app for its focus takes time, so the send can still be withdrawn after it.
        let focused = !isWithdrawn() && stillFocused(on: target)
        guard !Task.isCancelled, !isWithdrawn() else {
            Self.log.notice("send: cancelled before Return")
            return false
        }
        guard focused else {
            Self.log.notice("send: destination changed before Return")
            return false
        }
        // No await from the check above to the key.
        willPress()
        let posted = environment.postReturn()
        Self.log.notice("send: Return posted=\(posted, privacy: .public)")
        return posted
    }

    private func stillFocused(on target: InsertionTarget) -> Bool {
        guard !environment.isAway(), environment.frontmostApplication()?.processID == target.processID else { return false }
        if let original = target.element {
            guard let current = focusedElement(pid: target.processID) else { return false }
            return CFEqual(original, current)
        }
        return applicationMismatch(target) == nil
    }

    // MARK: - Focus

    /// The destination captured when recording began may be caretless because
    /// the user had not yet clicked a field. Just before delivery, look again:
    /// a field and caret that now exist win. Editors that draw their own text
    /// never expose one, so they keep their target without the extra wait. Google's hidden
    /// input counts as a field even without a caret. An edit
    /// never looks elsewhere, and `insert` never replaces text selected in a field found here.
    public func refreshedTarget(_ target: InsertionTarget?) async -> InsertionTarget? {
        if let target {
            guard !target.isEdit, target.isCaretless, !Self.drawsOwnText(bundleID: target.bundleID) else { return target }
        }
        guard environment.isTrusted(), !environment.isAway(), !Task.isCancelled else { return target }
        guard var fresh = await captureTarget(timeout: .milliseconds(400), forReview: false),
              !fresh.isCaretless || fresh.googleInput != nil, fresh.bundleID != Bundle.main.bundleIdentifier else { return target }
        Self.log.notice("insert: destination refreshed at delivery (was \(target == nil ? "none" : "caretless", privacy: .public))")
        fresh.wasFoundAtDelivery = true
        return fresh
    }

    /// Read selection evidence only for sessions that opted into review.
    public func captureTarget(timeout: Duration = .milliseconds(1500), forReview: Bool = false) async -> InsertionTarget? {
        await captureTarget(timeout: timeout) { _ in forReview }
    }

    /// Decide once focus has settled. The destination can have a different
    /// profile from the app that was frontmost when the shortcut was pressed.
    func captureTarget(timeout: Duration? = nil,
                       reviewForApp: (String?) -> Bool) async -> InsertionTarget? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout ?? captureTimeout)
        // Recording has not begun yet. Follow an in-flight app switch instead
        // of retaining the old app or discarding the destination altogether.
        while !Task.isCancelled, clock.now < deadline {
            if let app = environment.frontmostApplication() {
                var webAccessibility: Bool?
                var focus: AXUIElement?
                let target = await Self.captureTarget(processID: app.processID, bundleID: app.bundleID,
                    timeout: clock.now.duration(to: deadline),
                    isFrontmost: {
                        let isFrontmost = self.environment.frontmostApplication()?.processID == app.processID
                        // The focus is not read while another app is in front, so the last one is too old.
                        if !isFrontmost { focus = nil }
                        return isFrontmost
                    }, readFocus: {
                        // Read even when macOS allows only some apps and has not said yes to this
                        // one: for an app set to Ask First, macOS asks the person only when it
                        // receives such a request. A posted ⌘V alone is dropped without asking.
                        focus = self.focusedElement(pid: app.processID)
                        return (focus, focus.flatMap(self.selection))
                    }, readWindow: {
                        self.environment.isTrusted() ? self.environment.focusedWindow(app.processID) : nil
                    }, enableWebAccessibility: {
                        guard self.environment.isTrusted(), self.environment.mayControl(app.bundleID) != false else { return false }
                        webAccessibility = self.environment.enableWebAccessibility(app.processID)
                        return webAccessibility!
                    })
                if var target {
                    // Only sample once after focus has settled, never in the polling loop.
                    if reviewForApp(target.bundleID), let field = target.element, let range = target.selection,
                       environment.isTrusted(), let focused = environment.systemFocus(), CFEqual(focused, field),
                       Self.selectionMatches(range, selection(field)) {
                        target.reviewEvidence = reviewEvidence(field, range: range, deadline: deadline)
                    }
                    // Once as well, and not for an app whose own list already answers. The last reading
                    // of the focus still holds: capture ends with it and never waits afterwards.
                    if clock.now < deadline, !Self.drawsOwnText(bundleID: target.bundleID), !Self.isCaretTerminal(target.bundleID),
                       let field = target.isCaretless ? focus ?? focusedElement(pid: target.processID) : target.element {
                        recognizeWebInput(field, in: &target)
                    }
                    logCapture(target, webAccessibility: webAccessibility)
                    return target
                }
            }
            do { try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(25)))) }
            catch { return nil }
        }
        return nil
    }

    /// How long an app that rejected the web accessibility request must keep
    /// the same caretless focus before capture accepts its app-level target.
    static let caretlessSettleTime: Duration = .milliseconds(250)

    static func captureTarget(processID: Int32, bundleID: String?, timeout: Duration = .milliseconds(500),
                              isFrontmost: () -> Bool,
                              readFocus: () -> (AXUIElement?, CFRange?),
                              readWindow: () -> AXUIElement? = { nil },
                              enableWebAccessibility: () -> Bool) async -> InsertionTarget? {
        guard !Task.isCancelled, isFrontmost() else { return nil }
        var element: AXUIElement?
        var range: CFRange?
        var stableSince: ContinuousClock.Instant?
        // Consecutive identical reads: stability spans run-loop turns as well as
        // time, so a slow machine that polls rarely still confirms the field twice.
        var stableReads = 0
        var webAccessibility: Bool?
        var caretSettled = false
        _ = await waitForMatch(timeout: timeout) {
            // Stop this attempt promptly. The caller may follow the newly
            // frontmost app while still inside the shared capture deadline.
            guard isFrontmost() else { return true }
            let (next, selection) = readFocus()
            let sameField = (element == nil && next == nil) || (element != nil && next != nil && CFEqual(element!, next!))
            let sameSelection = (range == nil && selection == nil) || selectionMatches(range, selection)
            if !sameField || !sameSelection { stableSince = nil; stableReads = 0 } else { stableReads += 1 }
            element = next
            range = selection
            let now = ContinuousClock.now
            if stableSince == nil { stableSince = now }
            let stable = stableSince!.duration(to: now)
            if next != nil, selectionMatches(selection, selection) {
                // AX and NSWorkspace can briefly expose the previous editor during
                // activation. Yield the run loop and require a stable field/caret.
                caretSettled = stable >= .milliseconds(50) && stableReads >= 2
                return caretSettled
            }
            caretSettled = false
            if webAccessibility == nil { webAccessibility = enableWebAccessibility() }
            // Electron publishes its editor some time after accepting the request
            // above, so it keeps the full wait. Editors that draw their own text
            // never publish a caret; waiting for one only delays recording.
            return webAccessibility == false && stable >= caretlessSettleTime
        }
        guard !Task.isCancelled, isFrontmost() else { return nil }
        return InsertionTarget(processID: processID, bundleID: bundleID,
                               element: caretSettled ? element : nil, selection: caretSettled ? range : nil,
                               window: readWindow())
    }

    /// Records which verification a destination gets, so a caretless editor
    /// can be diagnosed from the log. Contains no text or field values, and names
    /// the kind of app rather than the app.
    private func logCapture(_ target: InsertionTarget, webAccessibility: Bool?) {
        guard target.selection == nil else {
            Self.log.notice("capture: field and caret xterm=\(target.isXtermInput, privacy: .public) google=\(target.googleInput != nil, privacy: .public)")
            return
        }
        let focus = focusedElement(pid: target.processID)
        let role = focus.flatMap { environment.readAttribute($0, kAXRoleAttribute as CFString).1 as? String } ?? "none"
        let selectionStatus = focus.map { environment.readAttribute($0, kAXSelectedTextRangeAttribute as CFString).0.rawValue }
        Self.log.notice("""
            capture: app window app=\(target.bundleID ?? "?", privacy: .private) \
            family=\(AppFamily.classify(bundleID: target.bundleID).rawValue, privacy: .public) \
            drawsOwnText=\(Self.drawsOwnText(bundleID: target.bundleID), privacy: .public) \
            google=\(target.googleInput != nil, privacy: .public) role=\(role, privacy: .public) \
            selectionStatus=\(selectionStatus.map(String.init) ?? "none", privacy: .public) \
            window=\(target.window != nil, privacy: .public) web=\(webAccessibility.map(String.init) ?? "none", privacy: .public)
            """)
    }

    /// Nil once the original destination is back; otherwise why it is not.
    private func restoreFocus(to target: InsertionTarget) async -> InsertionFailure? {
        guard let app = environment.application(target.processID), app.bundleID == target.bundleID else { return .destinationClosed }
        if environment.frontmostApplication()?.processID != target.processID {
            guard environment.activate(target.processID) else { return .destinationClosed }
        }
        // AX focus can lag even while the same app remains frontmost. Require
        // the original destination, allowing a bounded read-only wait.
        var reason: InsertionFailure?
        let settled = await Self.waitForMatch(timeout: .milliseconds(1500)) {
            reason = self.mismatch(target)
            // Selected text in an app-level destination is final: waiting cannot make it the right place.
            return reason == nil || reason == .selectedText
        }
        return settled ? reason : mismatch(target) ?? .otherField
    }

    static func waitForMatch(timeout: Duration = .milliseconds(500), matches: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !Task.isCancelled {
            if matches() { return true }
            let now = clock.now
            guard now < deadline else { return false }
            do { try await clock.sleep(until: min(deadline, now.advanced(by: .milliseconds(25)))) }
            catch { return false }
        }
        return false
    }

    /// The copied texts, without those whose app does not answer in time. Nil once cancelled.
    func copiedTexts(within seconds: TimeInterval) async -> [String]? {
        guard let contents = await read(environment.pasteboard, only: .string, within: seconds) else { return nil }
        return contents.items.flatMap { $0 }.map { String(decoding: $0.data, as: UTF8.self) }
    }

    /// How many clipboards were and are being read. For tests; a dictation follows `OldClipboard`.
    private(set) var clipboardReads = (begun: 0, ended: 0)

    private func read(_ pasteboard: NSPasteboard, only type: NSPasteboard.PasteboardType? = nil, within seconds: TimeInterval,
                      followsChanges: Bool = true) async -> ClipboardReader.Contents? {
        clipboardReads.begun += 1
        defer { clipboardReads.ended += 1 }
        return await ClipboardReader(pasteboard: pasteboard, pause: clock.pause)
            .read(type, within: seconds, followsChanges: followsChanges)
    }

    private func matches(_ target: InsertionTarget) -> Bool { mismatch(target) == nil }

    /// Nil when the captured destination still has focus: the same app in
    /// front and, with a captured caret, the same field and selection.
    /// Otherwise the first check that failed, for the log and the counters.
    private func mismatch(_ target: InsertionTarget) -> InsertionFailure? {
        if environment.isAway() { return .away }
        guard environment.frontmostApplication()?.processID == target.processID else { return .otherApp }
        // Access can change while the text is on its way.
        if environment.isTrusted(), isRefused(target) { return .appNotAllowed }
        if let original = target.element, let caret = target.selection {
            guard let current = focusedElement(pid: target.processID) else {
                if let system = environment.systemFocus(), environment.processID(system) != target.processID { return .otherApp }
                return .otherField
            }
            guard CFEqual(original, current) else { return .otherField }
            guard Self.selectionMatches(caret, selection(current)) else { return .caretMoved }
        } else if let failure = applicationMismatch(target) ?? unexpectedField(target) {
            return failure
        }
        return environment.frontmostApplication()?.processID == target.processID ? nil : .otherApp
    }

    /// A caretless editor is verified by what it does expose: keyboard focus
    /// stays in the same process and, when the app reports one, the same window.
    private func applicationMismatch(_ target: InsertionTarget) -> InsertionFailure? {
        guard environment.isTrusted() else { return .accessibilityOff }
        if let system = environment.systemFocus(), environment.processID(system) != target.processID { return .otherApp }
        guard let window = target.window else { return nil }
        guard let current = environment.focusedWindow(target.processID), CFEqual(window, current) else { return .otherWindow }
        return nil
    }

    /// An app-level destination whose field can be read by now. Selected text there was not known
    /// when recording began, and an edit cannot show that this is where it started. Editors that
    /// draw their own text keep their one unverified paste.
    private func unexpectedField(_ target: InsertionTarget) -> InsertionFailure? {
        guard !Self.drawsOwnText(bundleID: target.bundleID),
              let current = focusedElement(pid: target.processID).flatMap(selection) else { return nil }
        if current.length > 0 { return .selectedText }
        return target.isEdit ? .otherField : nil
    }

    static func selectionMatches(_ expected: CFRange?, _ current: CFRange?) -> Bool {
        guard let expected, let current, expected.location >= 0, expected.length >= 0,
              expected.length <= Int.max - expected.location else { return false }
        return expected.location == current.location && expected.length == current.length
    }

    private func focusedElement(pid: Int32) -> AXUIElement? {
        guard environment.isTrusted() else { return nil }
        let appFocus = ownedFocus(environment.applicationFocus(pid), pid: pid)
        // Keyboard events go to system focus. The application's own cached AX
        // field can still describe its previous editor while activation settles.
        let rawSystemFocus = environment.systemFocus()
        let systemFocus = ownedFocus(rawSystemFocus, pid: pid)
        if rawSystemFocus != nil, systemFocus == nil { return nil }
        var isUnsupported = false
        if let systemFocus, askSelection(systemFocus, isUnsupported: &isUnsupported) != nil { return systemFocus }
        // Both usually name one element. Once it has said that it has no selection, it is not asked
        // again. After any other answer it is: a busy app may fail once and answer the next time.
        if isUnsupported, let systemFocus, let appFocus, CFEqual(systemFocus, appFocus) { return appFocus }
        if let appFocus, selection(appFocus) != nil { return appFocus }
        return appFocus ?? systemFocus
    }

    /// `isUnsupported` is true only when the element clearly supports neither selection attribute.
    private func askSelection(_ element: AXUIElement, isUnsupported: inout Bool) -> CFRange? {
        var answers: [AXError] = []
        let range = Self.selection { attribute in
            let answer = environment.readAttribute(element, attribute)
            answers.append(answer.0)
            return answer
        }
        isUnsupported = answers == [.attributeUnsupported, .attributeUnsupported]
        return range
    }

    private func ownedFocus(_ element: AXUIElement?, pid: Int32) -> AXUIElement? {
        guard let element, environment.processID(element) == pid else { return nil }
        return element
    }

    private func selection(_ element: AXUIElement) -> CFRange? {
        Self.selection { environment.readAttribute(element, $0) }
    }

    static func selection(readAttribute: (CFString) -> (AXError, CFTypeRef?)) -> CFRange? {
        let (status, ref) = readAttribute(kAXSelectedTextRangeAttribute as CFString)
        if status == .success { return selectionRange(ref) }
        guard status == .attributeUnsupported || status == .noValue else { return nil }
        let (rangesStatus, rangesRef) = readAttribute(kAXSelectedTextRangesAttribute as CFString)
        guard rangesStatus == .success, let rangesRef, CFGetTypeID(rangesRef) == CFArrayGetTypeID(),
              let ranges = rangesRef as? [AnyObject], ranges.count == 1 else { return nil }
        // Multiple carets would paste into more than the captured selection.
        return selectionRange(ranges[0])
    }

    private static func selectionRange(_ ref: CFTypeRef?) -> CFRange? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID(),
              AXValueGetType(ref as! AXValue) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(ref as! AXValue, .cfRange, &range), selectionMatches(range, range) else { return nil }
        return range
    }

    // MARK: - Paste

    /// `confirmed` is polled after the paste; `diagnose` runs once if it never
    /// matches and says whether the field kept its old text or changed to
    /// something else, so the log can tell an ignored paste from an editor
    /// that rewrote it. Neither keeps or logs any of the text.
    struct PasteReadBack {
        let confirmed: () -> Bool
        let diagnose: () -> InsertionFailure
    }

    private func pasteReadBack(_ text: String, target: InsertionTarget) -> PasteReadBack? {
        guard let field = target.element, let range = target.selection else { return nil }
        let (status, ref) = environment.readAttribute(field, kAXValueAttribute as CFString)
        let before = status == .success ? ref as? String : nil
        guard let confirmed = pasteConfirmation(text, target: target, before: before) else { return nil }
        return PasteReadBack(confirmed: confirmed, diagnose: {
            guard self.environment.isTrusted(), self.environment.processID(field) == target.processID else { return .otherField }
            if let before {
                let (status, ref) = self.environment.readAttribute(field, kAXValueAttribute as CFString)
                if status == .success, let value = ref as? String {
                    Self.log.notice("""
                        insert: read-back lengths before=\(before.utf16.count, privacy: .public) \
                        now=\(value.utf16.count, privacy: .public) expected=\(before.utf16.count - range.length + text.utf16.count, privacy: .public)
                        """)
                    return value == before ? .pasteIgnored : .textDiffers
                }
            }
            return Self.selectionMatches(range, self.selection(field)) ? .pasteIgnored : .textDiffers
        })
    }

    /// Only the expected text in the original field confirms delivery. A moved
    /// caret or an arbitrary value change is insufficient. Nothing is written
    /// through AX, logged, persisted or supplied as refinement context.
    private func pasteConfirmation(_ text: String, target: InsertionTarget, before: String?) -> (() -> Bool)? {
        guard let field = target.element, let range = target.selection else { return nil }
        let expected: String? = before.flatMap { value in
            let source = value as NSString
            guard range.location <= source.length, range.length <= source.length - range.location else { return nil }
            return source.replacingCharacters(in: NSRange(location: range.location, length: range.length), with: text)
        }
        let length = (text as NSString).length
        guard length <= Int.max - range.location else { return nil }
        let insertedRange = CFRange(location: range.location, length: length)
        let finalCaret = CFRange(location: range.location + length, length: 0)
        return {
            guard self.environment.isTrusted(), self.environment.processID(field) == target.processID else { return false }
            if let before, let expected {
                let (status, ref) = self.environment.readAttribute(field, kAXValueAttribute as CFString)
                if status == .success, let value = ref as? String {
                    if value == expected {
                        return value != before || Self.selectionMatches(finalCaret, self.selection(field))
                    }
                    // The editor normalized the pasted text, so its value must differ from before.
                    if Self.equivalentDeliveredText(value, expected), !Self.equivalentDeliveredText(value, before) {
                        return true
                    }
                }
            }
            // Some editors expose text by range without exposing AXValue.
            return Self.selectionMatches(finalCaret, self.selection(field)) &&
                !Self.selectionMatches(range, finalCaret) &&
                self.environment.readText(field, insertedRange).map { Self.equivalentDeliveredText($0, text) } == true
        }
    }

    // MARK: - Web bodies without a caret

    /// Longer bodies keep the recovery notice: reading them could hold up the paste.
    static let maximumBodyLength = 50_000
    /// Room for the line breaks and spaces an editor adds around a paste.
    static let bodyChangeSlack = 8

    /// The body of a message in Mail is one editable web area. WebKit gives a web area no caret and
    /// no value, only text markers, so every paste there looked unconfirmed (AD-373). Its role
    /// decides, never the app. A web page without a focused field looks the same and ignores a
    /// paste, so only `bodyReadBack` can say that text arrived.
    private func webBody(_ target: InsertionTarget) -> AXUIElement? {
        guard target.isCaretless, let field = focusedElement(pid: target.processID), selection(field) == nil,
              environment.readAttribute(field, kAXRoleAttribute as CFString).1 as? String == "AXWebArea" else { return nil }
        return field
    }

    /// Confirms a paste only when the same body, still focused in the same window, gained the text.
    /// Nil when it cannot be read within the limits. The body stays in memory until the paste is
    /// decided and is never logged, saved or sent anywhere.
    private func bodyReadBack(_ text: String, body: AXUIElement, target: InsertionTarget) -> PasteReadBack? {
        guard let before = bodyText(body) else {
            Self.log.notice("insert: web body too long, slow or unreadable")
            return nil
        }
        var nextReading = ContinuousClock.now
        return PasteReadBack(confirmed: {
            guard ContinuousClock.now >= nextReading, !self.environment.isAway(),
                  self.environment.frontmostApplication()?.processID == target.processID,
                  self.applicationMismatch(target) == nil,
                  let focused = self.focusedElement(pid: target.processID), CFEqual(focused, body) else { return false }
            let started = ContinuousClock.now
            let after = self.bodyText(body)
            let ended = ContinuousClock.now
            // A page that ignores the paste is read until the deadline, so leave the app time to work.
            nextReading = ended.advanced(by: max(.milliseconds(100), (ended - started) * 4))
            return after.map { Self.gained(text, before: before, after: $0) } ?? false
        }, diagnose: { .caretless })
    }

    /// The length comes first, so a long body is never copied out of its app.
    private func bodyText(_ body: AXUIElement) -> String? {
        let deadline = ContinuousClock.now.advanced(by: webReadTime)
        func ask(_ attribute: String, _ parameter: CFTypeRef) -> CFTypeRef? {
            let left = ContinuousClock.now.duration(to: deadline)
            guard left > .zero else { return nil }
            return environment.readParameterized(body, attribute as CFString, parameter, left / .seconds(1))
        }
        guard let range = ask("AXTextMarkerRangeForUIElement", body),
              let length = ask("AXLengthForTextMarkerRange", range) as? Int, length <= Self.maximumBodyLength,
              let text = ask("AXStringForTextMarkerRange", range) as? String,
              text.utf16.count <= Self.maximumBodyLength else { return nil }
        return text
    }

    /// Whether `after` is `before` with `text` put in one place. The words must appear more often
    /// than before, since the body may already hold them, and nothing else may have changed: another
    /// message shown in the same view can hold the same words. A replaced selection may be any length.
    static func gained(_ text: String, before: String, after: String) -> Bool {
        let words = normalizedDeliveredText(text).trimmingCharacters(in: .whitespacesAndNewlines)
        let old = normalizedDeliveredText(before), new = normalizedDeliveredText(after)
        guard !words.isEmpty, occurrences(of: words, in: new) > occurrences(of: words, in: old) else { return false }
        let oldUnits = Array(old.utf16), newUnits = Array(new.utf16)
        let shorter = min(oldUnits.count, newUnits.count)
        var start = 0, end = 0
        while start < shorter, oldUnits[start] == newUnits[start] { start += 1 }
        while end < shorter - start, oldUnits[oldUnits.count - 1 - end] == newUnits[newUnits.count - 1 - end] { end += 1 }
        return newUnits.count - start - end <= words.utf16.count + bodyChangeSlack
    }

    private static func occurrences(of words: String, in text: String) -> Int {
        var count = 0
        var rest = text.startIndex..<text.endIndex
        while let found = text.range(of: words, options: .literal, range: rest) {
            count += 1
            rest = found.upperBound..<text.endIndex
        }
        return count
    }

    /// Editors may store pasted text with their own line endings, typographic
    /// quotes or non-breaking spaces, and ProseMirror editors (Claude, ChatGPT,
    /// Codex) turn every run of line breaks in pasted plain text into one
    /// paragraph break, dropping blank lines. Only those presentation-equivalent
    /// forms match; any other added, removed or changed character (auto-indent,
    /// trimmed whitespace, a partial paste) still leaves delivery unconfirmed.
    static func equivalentDeliveredText(_ lhs: String, _ rhs: String) -> Bool {
        lhs == rhs || normalizedDeliveredText(lhs) == normalizedDeliveredText(rhs)
    }

    static func normalizedDeliveredText(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\r", "\n":
                // CRLF, CR and runs of blank lines all read as one break.
                if scalars.last == "\n" { continue }
                scalars.append("\n")
            case "\u{2018}", "\u{2019}": scalars.append("'")
            case "\u{201C}", "\u{201D}": scalars.append("\"")
            case "\u{00A0}", "\u{202F}": scalars.append(" ")
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    /// `unverifiable` marks a validated destination that never shows a paste
    /// (`neverShowsPaste`): once its one paste is posted, nothing could confirm
    /// it, so it is sent unverified at once rather than reported as failed.
    /// `unconfirmedIsUnverified` marks one that does publish a caret (Ghostty 1.3,
    /// Terminal, iTerm2; `mayNotShowPaste`): its field and caret are validated and
    /// read back, but the pasted text may never appear there, so a missing
    /// confirmation is sent unverified as well. Any other target without confirmation keeps the text
    /// on the clipboard, except reviewed text, which is recovered from History.
    /// `recheck` runs once the old clipboard is read: an app may produce its contents only then, which
    /// takes seconds for a large picture or a table. What it returns ends the insertion without a paste.
    /// An app that does not answer within `ClipboardReader.pasteLimit` never holds the words back (AD-447).
    func insertViaPaste(_ text: String, pasteboard: NSPasteboard = .general,
                        postPaste: (() -> Bool)? = nil, recheck: (() -> InsertionResult?)? = nil,
                        confirmation: (() -> Bool)? = nil,
                        diagnose: (() -> InsertionFailure)? = nil,
                        unverifiable: Bool = false, unconfirmedIsUnverified: Bool = false,
                        reviewedTarget: InsertionTarget? = nil, onDelivered: (() -> Void)? = nil, onPosted: (() -> Void)? = nil,
                        onOldClipboard: ((OldClipboard) -> Void)? = nil) async -> InsertionResult {
        // A previous unverified paste's receiver may read the clipboard late;
        // replacing it now could paste this newer text there instead.
        await waitForUnverifiedReceiver(of: pasteboard)
        guard !Task.isCancelled else { return .cancelled }
        if let reviewedTarget {
            // The review panel had the keyboard. macOS gives it back to the app in front a moment after
            // the panel closes, and until then nothing shows that the field still has the focus.
            guard await Self.waitForMatch(timeout: reviewedFocusTimeout, matches: { self.matchesReview(reviewedTarget) }) else {
                return Self.keptDraft
            }
        }
        // A previous confirmed paste may still hold the clipboard. Its text is
        // already in its field, so take over the clipboard it displaced instead
        // of snapshotting that transcript; its delayed restore can never clobber
        // this paste.
        let previousChange = pasteboard.changeCount
        let saved: ClipboardItems
        var isLost = false
        if let displaced = takeOverRestoration(of: pasteboard) {
            saved = displaced
        } else {
            onOldClipboard?(.reading)
            // Something newer that is copied meanwhile is what has to return; a checked text stops there.
            let old = await read(pasteboard, within: ClipboardReader.pasteLimit, followsChanges: reviewedTarget == nil)
            isLost = old?.isIncomplete == true
            onOldClipboard?(isLost ? .lost : .read)
            guard let old, !Task.isCancelled else { return .cancelled }
            saved = old.items
            if isLost { Self.log.notice("insert: the clipboard's app did not answer; it will not be restored in full") }
        }
        if let reviewedTarget {
            guard pasteboard.changeCount == previousChange else { return Self.clipboardChanged }
            // Writing would only destroy what cannot be put back.
            if isLost, !matchesReview(reviewedTarget) { return Self.keptDraft }
        }
        if let changed = recheck?() { return changed }
        // Keep the temporary handoff local and out of clipboard-manager history.
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let preparedChange = pasteboard.prepareForNewContents(with: .currentHostOnly)
        guard pasteboard.writeObjects([item]) else {
            // The earlier transcript was already cleared; return what it displaced.
            if !saved.isEmpty, reviewedTarget == nil || pasteboard.changeCount == preparedChange {
                restore(pasteboard, items: saved)
            }
            Self.log.error("insert: clipboard write failed; paste not posted")
            return InsertionResult(method: .clipboardOnly,
                notice: String(localized: "Couldn’t copy or paste. Copy your text from History.", bundle: .module),
                failure: .clipboard, pointsToHistory: true)
        }
        // Writing leaves the count as it was. Whoever copied since then owns the clipboard, and reading
        // their contents here could wait without a limit.
        let ourChange = preparedChange
        guard pasteboard.changeCount == ourChange, pasteboard.string(forType: .string) == text else {
            return Self.clipboardChanged
        }

        // Snapshotting a lazy clipboard can take time. Validate again at the
        // last possible point, including ownership after the AX reads.
        if let reviewedTarget {
            guard matchesReview(reviewedTarget) else {
                if pasteboard.changeCount == ourChange { restore(pasteboard, items: saved) }
                var kept = Self.keptDraft
                kept.losesClipboard = isLost
                return kept
            }
            guard pasteboard.changeCount == ourChange else { return Self.clipboardChanged }
        }
        guard (postPaste ?? Self.postCommandV)() else {
            if reviewedTarget != nil {
                if pasteboard.changeCount == ourChange { restore(pasteboard, items: saved) }
                return InsertionResult(method: .clipboardOnly,
                    notice: String(localized: "Couldn’t copy or paste. Copy your text from History.", bundle: .module),
                    failure: .pasteNotPosted, pointsToHistory: true, losesClipboard: isLost)
            }
            return InsertionResult(method: .clipboardOnly, notice: Self.copiedNotice,
                                   detail: String(localized: "Couldn't paste.", bundle: .module), failure: .pasteNotPosted)
        }
        onPosted?()
        // The receiving app handles the posted event asynchronously. Once it is
        // posted, cancellation must not restore the old clipboard before that
        // app reads it. This unstructured task owns confirmation independently
        // of the cancelled dictation; it never posts another key. Restoration
        // is scheduled separately so delivery returns as soon as it is confirmed.
        let delay = restoreDelay
        let unverifiedDelay = unverifiedRestoreDelay
        let timeout = confirmationTimeout
        let started = clock.now()
        if unverifiable {
            // Nothing readable can confirm this paste, and it is never repeated.
            // The transcript stays in History, so the user's clipboard returns
            // as after a confirmed paste, a little later and only if unchanged.
            Self.log.notice("insert: paste sent to a destination that never shows it; unverifiable")
            onDelivered?()
            scheduleRestoration(of: pasteboard, items: saved, ownedChange: ourChange,
                                at: started.advanced(by: .seconds(max(0, unverifiedRestoreDelay))),
                                waitsForReceiver: true)
            return InsertionResult(method: .paste, notice: nil, isVerified: false, losesClipboard: isLost)
        }
        return await Task { @MainActor in
            let confirmed: Bool
            if let confirmation { confirmed = await Self.waitForMatch(timeout: timeout, matches: confirmation) }
            else { confirmed = false }
            if !confirmed, unconfirmedIsUnverified {
                Self.log.notice("insert: terminal or self-drawing editor did not echo the paste; unverifiable")
                onDelivered?()
                self.scheduleRestoration(of: pasteboard, items: saved, ownedChange: ourChange,
                                         at: started.advanced(by: .seconds(max(0, unverifiedDelay))),
                                         waitsForReceiver: true)
                return InsertionResult(method: .paste, notice: nil, isVerified: false, losesClipboard: isLost)
            }
            guard confirmed else {
                let kept = pasteboard.changeCount == ourChange
                let reason = diagnose?() ?? (confirmation == nil ? .caretless : .pasteIgnored)
                Self.log.notice("""
                    insert: paste unconfirmed reason=\(reason.rawValue, privacy: .public) \
                    recovery clipboard retained=\(kept, privacy: .public)
                    """)
                guard kept else {
                    return InsertionResult(method: .clipboardOnly,
                        notice: String(localized: "Paste couldn’t be confirmed, and the clipboard changed. If the text is missing, copy it from History.", bundle: .module),
                        failure: reason, pointsToHistory: true)
                }
                if reviewedTarget != nil {
                    // A slow receiver may still read the paste. Give it the
                    // same grace period as an unverified paste, without
                    // reporting success or overwriting a subsequent copy.
                    self.scheduleRestoration(of: pasteboard, items: saved, ownedChange: ourChange,
                                             at: started.advanced(by: .seconds(max(0, unverifiedDelay))),
                                             waitsForReceiver: true)
                    return InsertionResult(method: .clipboardOnly,
                        notice: String(localized: "Paste couldn’t be confirmed. If the text is missing, copy it from History.", bundle: .module),
                        detail: String(localized: "Paste couldn't be confirmed.", bundle: .module), failure: reason,
                        pointsToHistory: true, losesClipboard: isLost)
                }
                return InsertionResult(method: .clipboardOnly, notice: Self.unconfirmedNotice,
                                       detail: String(localized: "Paste couldn't be confirmed.", bundle: .module), failure: reason)
            }
            Self.log.notice("insert: delivery confirmed by destination text")
            onDelivered?()
            self.scheduleRestoration(of: pasteboard, items: saved, ownedChange: ourChange,
                                     at: started.advanced(by: .seconds(max(0, delay))))
            return InsertionResult(method: .paste, notice: nil, losesClipboard: isLost)
        }.value
    }

    /// Waits for the delayed restore, or with `immediately` performs it now.
    /// A confirmed paste's text is already in its field, so quitting need not
    /// wait out its delay. An unverified paste may still be read by a busy
    /// receiver, so its restore keeps its (at most `unverifiedRestoreDelay`) wait.
    public func finishClipboardRestoration(immediately: Bool = false) async {
        guard let pending = pendingRestoration else { return }
        if immediately && !pending.waitsForReceiver {
            pending.task.cancel()
            completeRestoration(pending.id)
        } else {
            await pending.task.value
        }
    }

    private func scheduleRestoration(of pasteboard: NSPasteboard, items: ClipboardItems,
                                     ownedChange: Int, at deadline: ContinuousClock.Instant,
                                     waitsForReceiver: Bool = false) {
        pendingRestoration?.task.cancel()
        let id = UUID()
        let task = Task { @MainActor [weak self, clock] in
            await clock.sleep(deadline)
            // A takeover or immediate finish already decided this restore.
            guard !Task.isCancelled else { return }
            self?.completeRestoration(id)
        }
        pendingRestoration = PendingRestoration(id: id, pasteboard: pasteboard, changeCount: ownedChange,
                                                items: items, task: task, waitsForReceiver: waitsForReceiver,
                                                deadline: deadline)
    }

    /// Waits out an earlier unverified paste's receiver window on the inserter's
    /// pasteboard before a delivery writes to it. Returns early on cancellation.
    public func waitForPendingReceiver() async {
        await waitForUnverifiedReceiver(of: environment.pasteboard)
    }

    /// Waits out a pending unverified paste's receiver window (at most
    /// `unverifiedRestoreDelay` from that paste) while its text still owns
    /// `pasteboard`. Nothing confirmed that receiver read it, so a slow
    /// terminal could otherwise paste the next dictation in its place. A
    /// confirmed paste, or a clipboard the user replaced, needs no wait.
    func waitForUnverifiedReceiver(of pasteboard: NSPasteboard) async {
        while let pending = pendingRestoration, pending.pasteboard === pasteboard, pending.waitsForReceiver,
              pasteboard.changeCount == pending.changeCount, clock.now() < pending.deadline {
            Self.log.notice("insert: waiting for an unverified paste's receiver window")
            await clock.sleep(pending.deadline)
            guard !Task.isCancelled else { return }
            // The restore may have run, or another paste may now own the window.
            guard pendingRestoration?.id == pending.id else { continue }
            return
        }
    }

    private func completeRestoration(_ id: UUID) {
        guard let pending = pendingRestoration, pending.id == id else { return }
        pendingRestoration = nil
        // Restore only if nobody replaced the clipboard in the meantime.
        if pending.pasteboard.changeCount == pending.changeCount {
            restore(pending.pasteboard, items: pending.items)
        }
    }

    /// Returns the clipboard a pending restore would bring back while its
    /// transcript still owns the pasteboard; a newer copy keeps its own snapshot.
    private func takeOverRestoration(of pasteboard: NSPasteboard) -> ClipboardItems? {
        guard let pending = pendingRestoration, pending.pasteboard === pasteboard else { return nil }
        pending.task.cancel()
        pendingRestoration = nil
        return pasteboard.changeCount == pending.changeCount ? pending.items : nil
    }

    /// Copies `text` for the user to paste; nothing is posted.
    func copyOnly(_ text: String, notice: String, requiresAttention: Bool = true, detail: String? = nil,
                  failure: InsertionFailure? = nil) -> InsertionResult {
        let pasteboard = environment.pasteboard
        let ourChange = pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string), pasteboard.changeCount == ourChange,
              pasteboard.string(forType: .string) == text else {
            return InsertionResult(method: .clipboardOnly, notice: String(localized: "Couldn’t copy. Copy your text from History.", bundle: .module),
                                   failure: failure ?? .clipboard, pointsToHistory: true)
        }
        return InsertionResult(method: .clipboardOnly, notice: notice, noticeRequiresAttention: requiresAttention, detail: detail,
                               failure: failure)
    }

    private func restore(_ pb: NSPasteboard, items: ClipboardItems) {
        pb.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { contents in
            let item = NSPasteboardItem()
            for (type, data) in contents { item.setData(data, forType: type) }
            return item
        }
        pb.writeObjects(restored)
    }

    private static func postReturnKey() -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return false }
        let key = CGKeyCode(kVK_Return)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        // Explicit empty flags: a held Shift or the hotkey must not make Shift-Return.
        down.flags = []
        up.flags = []
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
        return true
    }

    private static func postCommandV() -> Bool {
        guard let (down, up) = commandV(on: PasteKey.currentLayout) else { return false }
        down.post(tap: .cgSessionEventTap)
        up.post(tap: .cgSessionEventTap)
        return true
    }

    /// ⌘V for that keyboard layout, pressed and let go; nothing is posted here.
    static func commandV(on layout: TISInputSource?) -> (down: CGEvent, up: CGEvent)? {
        guard let source = CGEventSource(stateID: .hidSystemState) else { return nil }
        let key = PasteKey.code(on: layout)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return nil }
        // Explicit flags so a still-held modifier (e.g. the hotkey) cannot leak into ⌘V.
        down.flags = .maskCommand
        up.flags = .maskCommand
        return (down, up)
    }
}

#endif
