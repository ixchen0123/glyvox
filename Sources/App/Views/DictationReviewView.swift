import Foundation
import GlyvoxCore
import SwiftUI

struct DictationReviewItem: Equatable {
    let original: String
    let proposed: String
    let context: String
    let range: NSRange?
    let isApproximate: Bool
    var kind: DictationFlag.Kind = .number

    var hasDifferentWording: Bool { original != proposed }

    var heading: String {
        switch kind {
        case .number: String(localized: "Check number")
        case .negation: String(localized: "Check negation")
        case .newTerm: String(localized: "Check name or term")
        case .identifier: String(localized: "Check spelling")
        case .recognition: String(localized: "Check wording")
        }
    }

    var reason: String {
        switch kind {
        case .number: String(localized: "Check the number and its position.")
        case .negation: String(localized: "Check what the negation applies to.")
        case .newTerm: String(localized: "Check this new name or term.")
        case .identifier: String(localized: "Check the spelling of this identifier.")
        case .recognition: String(localized: "Check the wording against the recording.")
        }
    }
}

/// Keep the offsets anchored to the immutable proposal. A user may edit the second
/// item first, change the length of the first one, then return to the second.
private struct ReviewSpans {
    private let ordered: [(index: Int, range: Range<String.Index>)]
    private let source: String

    init?(_ source: String, items: [DictationReviewItem]) {
        guard !items.isEmpty else { return nil }
        let count = source.utf16.count
        var spans: [(index: Int, range: Range<String.Index>)] = []
        for (index, item) in items.enumerated() {
            guard let r = item.range else { continue }
            guard r.location >= 0, r.location <= count,
                  r.length >= 0, r.length <= count - r.location,
                  let range = Range(r, in: source),
                  source[range].utf8.elementsEqual(item.proposed.utf8) else { return nil }
            spans.append((index, range))
        }
        spans.sort { $0.range.lowerBound < $1.range.lowerBound }
        for (a, b) in zip(spans, spans.dropFirst()) {
            guard a.range.lowerBound != b.range.lowerBound,
                  a.range.upperBound <= b.range.lowerBound else { return nil }
        }
        self.source = source
        ordered = spans
    }

    func applying(_ replacement: (Int) -> String) -> (String, [Int: NSRange]) {
        var result = ""
        var ranges: [Int: NSRange] = [:]
        var cursor = source.startIndex
        var offset = 0
        for span in ordered {
            let gap = source[cursor..<span.range.lowerBound]
            let value = replacement(span.index)
            result += gap
            offset += gap.utf16.count
            ranges[span.index] = NSRange(location: offset, length: value.utf16.count)
            result += value
            offset += value.utf16.count
            cursor = span.range.upperBound
        }
        result += source[cursor...]
        return (result, ranges)
    }
}

/// The visible excerpt, live draft and final paste all use the same composition.
struct DictationReviewDraft {
    enum Choice { case keep, restore, edit }
    enum Change {
        case choose(Int, Choice)
        case replace(Int, String)
        case fullText(String)
        case recover
    }

    struct Context: Equatable {
        let before: String
        let word: String
        let after: String

        var highlighted: AttributedString {
            var focus = AttributedString(word.isEmpty ? "▏" : word)
            focus.inlinePresentationIntent = .stronglyEmphasized
            focus.backgroundColor = Color.accentColor.opacity(0.18)
            return AttributedString(before) + focus + AttributedString(after)
        }
    }

    let items: [DictationReviewItem]
    private let spans: ReviewSpans?
    private var ranges: [Int: NSRange] = [:]
    private var choices: [Int: Choice] = [:]
    // Opening the editor previews the active choice. Only typed changes survive a switch.
    private struct Edit {
        let text: String
        let isCustom: Bool
    }
    private var edits: [Int: Edit] = [:]
    private(set) var text: String
    private(set) var textToKeep: String
    var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var editedFullText = false
    // A local edit can clear the entire draft too. Recover its choices and ranges
    // without turning the remaining review into a free-form edit.
    private var keptLocal: (choices: [Int: Choice], edits: [Int: Edit]) = ([:], [:])
    var canRecover: Bool { isBlank && !textToKeep.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    init(proposed: String, items: [DictationReviewItem]) {
        self.items = items
        text = proposed
        textToKeep = proposed
        spans = ReviewSpans(proposed, items: items)
        if spans != nil {
            for (index, item) in items.enumerated() { ranges[index] = item.range }
        }
    }

    func choice(at index: Int) -> Choice { choices[index] ?? .keep }

    func replacement(at index: Int) -> String {
        switch choice(at: index) {
        case .keep: return items[index].proposed
        case .restore: return items[index].original
        case .edit: return edits[index]?.text ?? items[index].proposed
        }
    }

    func canReplace(at index: Int) -> Bool { ranges[index] != nil }

    /// A snippet without a range cannot follow even a nearby single-word edit.
    /// Only reuse it while every local replacement still matches its proposal.
    func unlocatedContext(at index: Int) -> String? {
        guard items.indices.contains(index), !canReplace(at: index), !editedFullText,
              !items[index].context.isEmpty,
              choices.keys.allSatisfy({ replacement(at: $0).utf8.elementsEqual(items[$0].proposed.utf8) })
        else { return nil }
        return items[index].context
    }

    func context(at index: Int, expanded: Bool = false) -> Context? {
        guard let span = ranges[index], let range = Range(span, in: text) else { return nil }
        let start = expanded ? text.startIndex : text.index(range.lowerBound, offsetBy: -16, limitedBy: text.startIndex) ?? text.startIndex
        let end = expanded ? text.endIndex : text.index(range.upperBound, offsetBy: 16, limitedBy: text.endIndex) ?? text.endIndex
        return Context(before: (start == text.startIndex ? "" : "…") + String(text[start..<range.lowerBound]),
                       word: String(text[range]),
                       after: String(text[range.upperBound..<end]) + (end == text.endIndex ? "" : "…"))
    }

    mutating func apply(_ change: Change, onChangeDraft: ((String) -> Void)?) {
        let previous = text
        switch change {
        case .recover:
            guard canRecover else { return }
            if editedFullText {
                text = textToKeep
            } else {
                (choices, edits) = keptLocal
                compose()
            }
        case .fullText(let value):
            // Once arbitrary text changes, no old span may replace a different word.
            guard !value.utf8.elementsEqual(text.utf8) else { return }
            ranges.removeAll()
            editedFullText = true
            text = value
        case .choose(let index, let choice):
            guard canReplace(at: index) else { return }
            if choice == .edit, edits[index]?.isCustom != true {
                edits[index] = Edit(text: replacement(at: index), isCustom: false)
            }
            choices[index] = choice
            compose()
        case .replace(let index, let value):
            guard canReplace(at: index), choice(at: index) == .edit,
                  !value.utf8.elementsEqual(replacement(at: index).utf8) else { return }
            edits[index] = Edit(text: value, isCustom: true)
            compose()
        }
        // Blank text cannot be pasted. The sheet and external cancellation
        // must agree on which previous revision the Keep action saves.
        guard !isBlank else { return }
        if !editedFullText { keptLocal = (choices, edits) }
        guard !text.utf8.elementsEqual(previous.utf8) else { return }
        textToKeep = text
        onChangeDraft?(textToKeep)
    }

    private mutating func compose() {
        guard let spans else { return }
        let composition = spans.applying(replacement(at:))
        (text, ranges) = composition
    }
}

struct DictationReviewView: View {
    private let original: String
    private var items: [DictationReviewItem] { draft.items }
    private let playing: Int?
    private let exceedsItemLimit: Bool
    private let onPlay: (Int) -> Void
    private let onPaste: (String) -> Void
    private let onDraft: (String) -> Void
    private let onChangeDraft: ((String) -> Void)?

    @State private var index = 0
    @State private var draft: DictationReviewDraft
    @Environment(\.textScale) private var scale

    init(original: String, proposed: String, items: [DictationReviewItem], playing: Int?,
         exceedsItemLimit: Bool = false,
         onPlay: @escaping (Int) -> Void, onPaste: @escaping (String) -> Void,
         onDraft: @escaping (String) -> Void, onChangeDraft: ((String) -> Void)? = nil) {
        self.original = original
        _draft = State(initialValue: DictationReviewDraft(proposed: proposed, items: items))
        self.playing = playing
        self.exceedsItemLimit = exceedsItemLimit
        self.onPlay = onPlay
        self.onPaste = onPaste
        self.onDraft = onDraft
        self.onChangeDraft = onChangeDraft
    }

    private var canReplace: Bool { draft.canReplace(at: index) }

    @State private var showAll = false
    @State private var editorIndex: Int?
    @FocusState private var editing: Int?

    private var item: DictationReviewItem? { items.indices.contains(index) ? items[index] : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let item, canReplace, let context = draft.context(at: index) {
                localReview(item, context: context, position: index)
            } else {
                fullReview
            }
            actions
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background { PageSurface(fallback: Theme.islandBackground) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("dictationReview")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(verbatim: item?.heading ?? String(localized: "Review before pasting"))
                .appFont(.heading)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("dictationReview.reason")
                .help(item?.reason ?? "")
            if items.count > 1 {
                Text("\(index + 1) of \(items.count)")
                    .appFont(.detail, weight: .medium)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .fixedSize()
            }
            Spacer(minLength: 0)
            if let item {
                Button { onPlay(index) } label: {
                    if playing == index {
                        Label("Pause", systemImage: "pause.fill")
                    } else if item.isApproximate {
                        Label("Play nearby audio", systemImage: "waveform")
                    } else {
                        Label("Play Clip", systemImage: "waveform")
                    }
                }
                .appFont(.control, weight: .medium)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(item.isApproximate ? Text("Approximate clip") : Text("Play Clip"))
                .keyboardShortcut("l", modifiers: .command)
                .accessibilityIdentifier("dictationReview.play")
            }
        }
        .frame(minHeight: 22)
    }

    private func localReview(_ item: DictationReviewItem, context: DictationReviewDraft.Context,
                             position: Int) -> some View {
        let choice = draft.choice(at: position)
        let canExpand = context.before + context.word + context.after != draft.text
        return VStack(alignment: .leading, spacing: 8) {
            if editorIndex == position && choice == .edit {
                HStack {
                    TextField("Replacement text", text: Binding(
                        get: { draft.replacement(at: position) },
                        set: { draft.apply(.replace(position, $0), onChangeDraft: onChangeDraft) }))
                        .softField()
                        .focused($editing, equals: position)
                        .accessibilityIdentifier("dictationReview.edit")
                        .onAppear { editing = position }
                        .onSubmit { finishEditing() }
                    Button("Done") { finishEditing() }
                        .buttonStyle(.plain)
                        .appFont(.control, weight: .medium)
                        .fixedSize()
                }
                .frame(maxHeight: .infinity)
                .id(position)
            } else {
                ScrollView {
                    Text((showAll ? draft.context(at: position, expanded: true) : nil)?.highlighted ?? context.highlighted)
                        .appFont(.headline, weight: .regular)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("dictationReview.context")
                }
                .defaultScrollAnchor(.center, for: .alignment)
                .scrollBounceBehavior(.basedOnSize)
                .id(position)
            }
            if !draft.canRecover {
                HStack(spacing: 12) {
                    if choice != .keep {
                        alternative(.keep, item.proposed, at: position)
                    }
                    if item.hasDifferentWording && choice != .restore {
                        alternative(.restore, item.original, at: position)
                    }
                    if editorIndex != position {
                        Button {
                            draft.apply(.choose(position, .edit), onChangeDraft: onChangeDraft)
                            editorIndex = position
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .accessibilityIdentifier("dictationReview.beginEdit")
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                    if editorIndex == nil && (canExpand || showAll) {
                        Button { showAll.toggle() } label: {
                            Image(systemName: showAll ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .frame(width: 24, height: 24)
                        }
                        .accessibilityLabel(showAll ? Text("Show excerpt") : Text("Text to paste"))
                        .help(showAll ? Text("Show excerpt") : Text("Text to paste"))
                    }
                }
                .appFont(.control, weight: .medium)
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .frame(minHeight: 24)
            }
        }
    }

    private func alternative(_ choice: DictationReviewDraft.Choice, _ value: String, at position: Int) -> some View {
        let label = choice == .restore ? String(localized: "Use Original") : String(localized: "Keep Suggestion")
        let word = value.isEmpty ? String(localized: "No text") : value
        return Button {
            finishEditing()
            draft.apply(.choose(position, choice), onChangeDraft: onChangeDraft)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: choice == .restore ? "arrow.uturn.backward" : "arrow.uturn.forward")
                Text(verbatim: label).fixedSize()
                Text(verbatim: word).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: word))
        .help(Text(verbatim: word))
    }

    private var fullReview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !original.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Dictated text").supportingText().fixedSize()
                            if let item, !item.original.isEmpty {
                                Text(verbatim: "· " + item.original)
                                    .appFont(.detail, weight: .semibold)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        Text(verbatim: original)
                            .appFont(.transcript)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 60 * scale)
                .id(index)
            }
            if exceedsItemLimit {
                Text("Too many changes to list. Check the full text below.").supportingText()
            } else {
                Text("Text to paste").appFont(.body, weight: .medium)
            }
            GeometryReader { proxy in
                ProfileTextEditor(title: String(localized: "Text to paste"),
                    text: Binding(get: { draft.text },
                                  set: { draft.apply(.fullText($0), onChangeDraft: onChangeDraft) }),
                    height: proxy.size.height, showsTitle: false, placeholder: "")
            }
            .frame(minHeight: 54 * scale)
        }
    }

    private func finishEditing() {
        editing = nil
        editorIndex = nil
    }

    private func move(_ delta: Int) {
        let next = index + delta
        guard items.indices.contains(next) else { return }
        if let playing { onPlay(playing) }
        finishEditing()
        showAll = false
        index = next
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if draft.canRecover {
                HStack {
                    Button("Restore Previous Draft") {
                        finishEditing()
                        draft.apply(.recover, onChangeDraft: onChangeDraft)
                    }
                        .buttonStyle(.plain).appFont(.control, weight: .medium)
                        .accessibilityIdentifier("dictationReview.restoreDraft")
                    Text(verbatim: draft.textToKeep.trimmingCharacters(in: .whitespacesAndNewlines))
                        .appFont(.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .accessibilityIdentifier("dictationReview.previousDraft")
                }
            }
            RowDivider()
            HStack(spacing: 10) {
                Button { onDraft(draft.textToKeep) } label: {
                    if draft.isBlank { Text("Keep Previous Draft") }
                    else { Text("Keep Draft") }
                }
                .buttonStyle(.plain)
                .appFont(.control)
                .foregroundStyle(.secondary)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("dictationReview.draft")
                Spacer(minLength: 0)
                if index > 0 {
                    Button { move(-1) } label: {
                        Image(systemName: "chevron.backward").frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut("[", modifiers: .command)
                    .accessibilityLabel("Previous Change")
                    .help("Previous Change")
                }
                if index + 1 < items.count {
                    Button("Next Change") { move(1) }
                        .primaryButtonStyle()
                        .keyboardShortcut("]", modifiers: .command)
                        .accessibilityIdentifier("dictationReview.next")
                } else {
                    Button("Confirm and Paste") { onPaste(draft.text) }
                        .primaryButtonStyle()
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(draft.isBlank)
                        .accessibilityIdentifier("dictationReview.paste")
                }
            }
        }
    }
}
