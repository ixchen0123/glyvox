import AppKit
import GlyvoxCore
import Observation
import SwiftUI

/// One review before pasting (AD-190): the answers, the row in focus and the
/// actions every input (keys, buttons, VoiceOver) goes through.
@MainActor @Observable
final class ReviewSession {
    let review: DictationReview
    private(set) var draft: ReviewDraft
    /// The row in focus, or nil once every row is answered and Paste is next.
    private(set) var focused: Int?
    /// A row answered by typing in place of its two answers (Command-E).
    private(set) var editing: Int?
    /// The field that has keyboard focus, for its accent ring.
    var fieldFocused: Int?
    /// What each field holds while it is being typed in.
    var fieldText: [Int: String] = [:]
    /// The row whose clip is playing.
    var playing: Int?

    @ObservationIgnored weak var keyView: NSView?
    @ObservationIgnored private var fields: [Int: WeakField] = [:]
    @ObservationIgnored var onFinish: ((DictationReview.Decision) -> Void)?
    @ObservationIgnored var onPlay: ((Int, Range<Int>) -> Void)?
    @ObservationIgnored private var started = false

    init(review: DictationReview) {
        self.review = review
        draft = ReviewDraft(review: review)
        focused = draft.rows.isEmpty ? nil : 0
    }

    var rows: [ReviewDraft.Row] { draft.rows }

    func showsField(_ index: Int) -> Bool {
        rows.indices.contains(index) && (rows[index].typesAnswer || editing == index)
    }

    func fieldWords(_ index: Int) -> String { fieldText[index] ?? rows[index].words }

    // MARK: Finishing

    func paste() {
        commitFields()
        guard !draft.isBlank else { NSSound.beep(); return }
        onFinish?(.paste(draft.text))
    }

    func keepDraft() {
        commitFields()
        onFinish?(.draft(draft.text))
    }

    // MARK: Answers

    /// 1 keeps the refined words, 2 puts the dictated words back.
    func choose(_ option: Int, row: Int? = nil) {
        guard let index = row ?? focused, rows.indices.contains(index) else { NSSound.beep(); return }
        if option == 2, rows[index].item.answer == .type { NSSound.beep(); return }
        editing = nil
        fieldText[index] = nil
        draft.choose(index, option == 2 ? .original : .proposed)
        focus(draft.nextOpen(after: index) ?? rows.indices.first { !rows[$0].answered })
    }

    /// Command-E or the pencil: type this row's words.
    func beginEditing(_ index: Int? = nil) {
        guard let index = index ?? focused, rows.indices.contains(index) else { NSSound.beep(); return }
        if !rows[index].typesAnswer { editing = index }
        fieldText[index] = rows[index].words
        focus(index)
    }

    func commitField(_ index: Int) {
        guard rows.indices.contains(index), let text = fieldText[index] else { return }
        if text != rows[index].words || !rows[index].answered { draft.choose(index, .typed(text)) }
        fieldText[index] = nil
        if editing == index { editing = nil }
    }

    private func commitFields() {
        for index in fieldText.keys.sorted() { commitField(index) }
    }

    func undo() {
        guard draft.canUndo else { NSSound.beep(); return }
        fieldText = [:]
        editing = nil
        draft.undo()
        focus(focused, announce: false)
    }

    func redo() {
        guard draft.canRedo else { NSSound.beep(); return }
        fieldText = [:]
        editing = nil
        draft.redo()
        focus(focused, announce: false)
    }

    func play(_ index: Int? = nil) {
        guard let index = index ?? focused, rows.indices.contains(index),
              !rows[index].item.samples.isEmpty else { NSSound.beep(); return }
        onPlay?(index, rows[index].item.samples)
    }

    // MARK: Focus

    /// Down and Tab move on; past the last row, Paste is next.
    func move(_ step: Int) {
        if let field = fieldFocused { commitField(field) }
        guard !rows.isEmpty else { return }
        if let focused {
            let next = focused + step
            focus(next < 0 ? 0 : next >= rows.count ? nil : next)
        } else {
            focus(step < 0 ? rows.count - 1 : 0)
        }
    }

    /// The first row in focus as the panel opens, read aloud.
    func start() {
        guard !started else { return }
        started = true
        focus(focused)
    }

    func focus(_ index: Int?, announce: Bool = true) {
        if let editing, editing != index {
            commitField(editing)
            self.editing = nil
        }
        focused = index.flatMap { rows.indices.contains($0) ? $0 : nil }
        applyResponder()
        // A field made in this update exists once SwiftUI has laid it out.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.applyResponder() }
        }
        if announce, let window = keyView?.window {
            NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
                .announcement: announcement, .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
        }
    }

    func register(_ field: NSTextField, for index: Int) {
        fields[index] = WeakField(field: field)
    }

    private func applyResponder() {
        if let focused, showsField(focused), let field = fields[focused]?.field, let window = field.window {
            if field.currentEditor() == nil, window.makeFirstResponder(field) { fieldFocused = focused }
        } else if let keyView, let window = keyView.window, window.firstResponder !== keyView {
            if window.makeFirstResponder(keyView) { fieldFocused = nil }
        }
    }

    // MARK: Words

    /// The dictated words' label beside their answer; one word with its own
    /// translation here ("原稿", not the "原始" of version pickers).
    static var originalLabel: String {
        String(localized: "ReviewOptionOriginal", defaultValue: "Original",
               comment: "Beside the dictated words in Review before pasting: the words as spoken, before refinement")
    }

    func label(for row: ReviewDraft.Row, option: Int) -> String {
        let words = option == 1 ? row.item.proposed : row.item.original
        if !words.isEmpty { return words }
        return option == 1 ? String(localized: "Removed") : String(localized: "Not added")
    }

    /// The row in focus as VoiceOver reads it on arrival.
    var announcement: String {
        guard let focused, rows.indices.contains(focused) else { return String(localized: "Paste") }
        let row = rows[focused]
        if showsField(focused) {
            return [String(localized: "May be misheard"), fieldWords(focused)].joined(separator: ", ")
        }
        var parts = [label(for: row, option: 1)]
        if row.item.answer == .choose {
            parts.append([Self.originalLabel, label(for: row, option: 2)].joined(separator: " "))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Keys

    /// Keys the panel answers when no field is typing.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch event.keyCode {
        case 36, 76:
            guard flags.isEmpty else { return false }
            paste()
        case 53:
            keepDraft()
        case 48:
            move(flags.contains(.shift) ? -1 : 1)
        case 125:
            move(1)
        case 126:
            move(-1)
        default:
            guard flags.isDisjoint(with: [.command, .control, .option]) else { return false }
            switch event.charactersIgnoringModifiers {
            case "1": choose(1)
            case "2": choose(2)
            default: return false
            }
        }
        return true
    }

    /// Command shortcuts, which also reach the panel while a field types.
    func handleCommand(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        guard flags.contains(.command), !flags.contains(.control), !flags.contains(.option) else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "e" where !flags.contains(.shift):
            beginEditing()
        case "l" where !flags.contains(.shift):
            play()
        case "z":
            // A field undoes its own typing.
            guard fieldFocused == nil else { return false }
            if flags.contains(.shift) { redo() } else { undo() }
        default:
            return false
        }
        return true
    }
}

struct WeakField {
    weak var field: NSTextField?
}

/// Review before pasting (AD-190): one row per place to check, each with its
/// answers ready, and nothing else.
struct DictationReviewView: View {
    let session: ReviewSession
    var canPlay = true

    @Environment(\.textScale) private var textScale

    /// 400 points wide, 48 more per Text size step.
    static func width(scale: CGFloat) -> CGFloat {
        400 + ((scale - 1) / 0.12).rounded() * 48
    }

    private var width: CGFloat { Self.width(scale: textScale) }

    var body: some View {
        let composed = session.draft.composed
        let excerpts = session.rows.indices.map { excerpt(for: $0, in: composed) }
        VStack(alignment: .leading, spacing: 12) {
            rows(excerpts)
            HStack {
                Button { session.keepDraft() } label: { Text("Keep Draft") }
                    .buttonStyle(.plain)
                    .appFont(.control)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("dictationReview.keepDraft")
                Spacer(minLength: 12)
                Button { session.paste() } label: { Text("Paste") }
                    .primaryButtonStyle()
                    .accessibilityIdentifier("dictationReview.paste")
            }
            .frame(height: SoftControl.height)
        }
        .padding(Theme.cardPadding)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            ReviewKeys(session: session)
            PageSurface(fallback: Theme.islandBackground)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Review before pasting"))
        .onAppear { session.start() }
    }

    @ViewBuilder private func rows(_ excerpts: [ReviewExcerpt]) -> some View {
        let list = VStack(alignment: .leading, spacing: 6) {
            ForEach(session.rows.indices, id: \.self) { index in
                ReviewRowView(session: session, index: index, excerpt: excerpts[index],
                              canPlay: canPlay, width: width - Theme.cardPadding * 2)
                    .id(index)
            }
            if session.review.unlisted > 0 {
                Text("\(session.review.unlisted) more not listed")
                    .supportingText()
                    .padding(.horizontal, 12)
            }
        }
        if session.rows.count > 4 {
            ScrollViewReader { proxy in
                ScrollView(.vertical) { list }
                    .frame(height: scrollHeight(excerpts))
                    .onChange(of: session.focused) { _, row in
                        // Never animated: the focused row stays where the keyboard put it.
                        if let row { proxy.scrollTo(row) }
                    }
            }
        } else {
            list
        }
    }

    /// Four rows and a glimpse of the fifth, so the list reads as one that scrolls.
    private func scrollHeight(_ excerpts: [ReviewExcerpt]) -> CGFloat {
        let font = TextStyle.body.nsFont(scale: textScale)
        let line = ceil(font.ascender - font.descender + font.leading)
        let heights = excerpts.prefix(4).map { excerpt in
            let lines = CGFloat(excerpt.lines)
            return 20 + lines * line + (lines - 1) * 3 + 8 + SoftControl.height
        }
        return heights.reduce(0, +) + 6 * 4 + 18
    }

    private func excerpt(for index: Int, in composed: (text: String, ranges: [NSRange])) -> ReviewExcerpt {
        let row = session.rows[index]
        let ghost = row.words.isEmpty ? (row.item.original.isEmpty ? row.item.proposed : row.item.original) : ""
        let font = TextStyle.body.nsFont(scale: textScale)
        let markFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        return ReviewExcerpt.make(text: composed.text, range: composed.ranges[index], ghost: ghost,
                                  width: width - Theme.cardPadding * 2 - 24, font: font, markFont: markFont)
    }
}

private struct ReviewRowView: View {
    let session: ReviewSession
    let index: Int
    let excerpt: ReviewExcerpt
    let canPlay: Bool
    let width: CGFloat

    private var row: ReviewDraft.Row { session.rows[index] }
    private var isFocused: Bool { session.focused == index }
    private var playable: Bool { canPlay && !row.item.samples.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            context
            answers
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if isFocused {
                NeumorphicSurface(shape: RoundedRectangle(cornerRadius: 8, style: .continuous), inset: true, depth: 2.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { session.focus(index, announce: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(verbatim: excerpt.plain))
        .accessibilityValue(Text(verbatim: session.showsField(index) ? session.fieldWords(index)
                                 : session.label(for: row, option: row.choice == .original ? 2 : 1)))
        .accessibilityIdentifier("dictationReview.row\(index)")
    }

    private var context: some View {
        let mark = Text(verbatim: excerpt.mark)
            .fontWeight(.semibold)
            .foregroundStyle(excerpt.struck ? Color.secondary : Color.primary)
            .underline(!excerpt.struck, color: .primary)
            .strikethrough(excerpt.struck, color: .secondary)
        return (Text(verbatim: excerpt.before).foregroundStyle(.secondary) + mark
                + Text(verbatim: excerpt.after).foregroundStyle(.secondary))
            .appFont(.body)
            .lineSpacing(3)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .naturalAlignment(for: excerpt.plain)
            .accessibilityHidden(true)
    }

    private var answers: some View {
        HStack(spacing: 8) {
            if session.showsField(index) {
                if row.typesAnswer {
                    Text("May be misheard")
                        .appFont(.detail)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                ReviewField(session: session, index: index)
                    .accessibilityLabel(Text("Change \"\(row.item.original)\""))
                    .accessibilityIdentifier("dictationReview.row\(index).field")
                    .softField(focused: session.fieldFocused == index)
                    .frame(maxWidth: .infinity)
            } else {
                let available = width - 24 - (SoftControl.height + 8) - (playable ? SoftControl.height + 8 : 0)
                let widest = max(64, (available - 8) / 2)
                answer(1, widest: widest)
                if row.item.answer == .choose { answer(2, widest: widest) }
                Spacer(minLength: 0)
                Button { session.beginEditing(index) } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: SoftControl.height, height: SoftControl.height)
                }
                .buttonStyle(SoftIconButtonStyle())
                .help(String(localized: "Edit"))
                .accessibilityLabel(Text("Edit"))
                .accessibilityIdentifier("dictationReview.row\(index).edit")
            }
            if playable {
                let playing = session.playing == index
                Button { session.play(index) } label: {
                    Image(systemName: playing ? "pause.fill" : "waveform")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: SoftControl.height, height: SoftControl.height)
                }
                .buttonStyle(SoftIconButtonStyle())
                .help(playLabel(playing))
                .accessibilityLabel(Text(verbatim: playLabel(playing)))
                .accessibilityIdentifier("dictationReview.row\(index).play")
            }
        }
        .frame(height: SoftControl.height)
    }

    private func playLabel(_ playing: Bool) -> String {
        if playing { return String(localized: "Pause") }
        return row.item.isApproximate ? String(localized: "Play Nearby Audio") : String(localized: "Play Clip")
    }

    private func answer(_ option: Int, widest: CGFloat) -> some View {
        let selected = option == 1 ? row.choice == .proposed : row.choice == .original
        let words = session.label(for: row, option: option)
        let placeholder = (option == 1 ? row.item.proposed : row.item.original).isEmpty
        let suffix = option == 2 && !placeholder
        return Button { session.choose(option, row: index) } label: {
            HStack(spacing: 6) {
                if isFocused {
                    KeyCap(text: "\(option)").environment(\.layoutDirection, .leftToRight)
                }
                Text(verbatim: words)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(placeholder ? Color.secondary : Color.primary)
                if suffix {
                    Text(verbatim: ReviewSession.originalLabel)
                        .appFont(.supporting)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .frame(minWidth: 64 - 20)
            .frame(maxWidth: widest - 20)
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(ReviewAnswerStyle(selected: selected))
        .help(words)
        .accessibilityLabel(Text(verbatim: suffix ? "\(words), \(ReviewSession.originalLabel)" : words))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("dictationReview.row\(index).option\(option)")
    }
}

/// An answer: raised until chosen, then sunk into the well like a pressed key.
private struct ReviewAnswerStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .appFont(.control)
            .padding(.horizontal, 10)
            .frame(height: SoftControl.height)
            .background {
                SoftRaisedSurface(shape: SoftControl.shape, pressed: selected || configuration.isPressed)
            }
            .contentShape(SoftControl.shape)
    }
}

/// Holds keyboard focus while no field types: 1, 2, the arrows, Tab, Return and
/// Escape, and the panel's Command shortcuts.
private struct ReviewKeys: NSViewRepresentable {
    let session: ReviewSession

    func makeNSView(context: Context) -> ReviewKeyView {
        let view = ReviewKeyView()
        view.session = session
        session.keyView = view
        return view
    }

    func updateNSView(_ view: ReviewKeyView, context: Context) {}
}

final class ReviewKeyView: NSView {
    weak var session: ReviewSession?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        if session?.handleKey(event) != true { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        session?.handleCommand(event) ?? false
    }

    override func cancelOperation(_ sender: Any?) {
        session?.keepDraft()
    }
}

/// The words to type for a row: selected as it opens, so typing replaces them.
/// Return pastes, Tab and the arrows move on, Escape keeps the draft.
private struct ReviewField: NSViewRepresentable {
    let session: ReviewSession
    let index: Int

    @Environment(\.textScale) private var textScale

    func makeCoordinator() -> Coordinator { Coordinator(session: session, index: index) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: session.fieldWords(index))
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byTruncatingTail
        field.font = TextStyle.body.nsFont(scale: textScale)
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier("dictationReview.row\(index).field")
        session.register(field, for: index)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.index = index
        session.register(field, for: index)
        let words = session.fieldWords(index)
        if field.currentEditor() == nil, field.stringValue != words { field.stringValue = words }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let session: ReviewSession
        var index: Int

        init(session: ReviewSession, index: Int) {
            self.session = session
            self.index = index
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            session.fieldFocused = index
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            session.fieldText[index] = field.stringValue
            if session.focused != index { session.focus(index, announce: false) }
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if session.fieldFocused == index { session.fieldFocused = nil }
            session.commitField(index)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                session.commitField(index)
                session.paste()
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.moveDown(_:)):
                session.move(1)
            case #selector(NSResponder.insertBacktab(_:)), #selector(NSResponder.moveUp(_:)):
                session.move(-1)
            case #selector(NSResponder.cancelOperation(_:)):
                session.keepDraft()
            default:
                return false
            }
            return true
        }
    }
}
