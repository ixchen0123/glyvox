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

    var options: [(DictationReviewDraft.Choice, String)] {
        let edit = (DictationReviewDraft.Choice.edit, String(localized: "Edit"))
        if !hasDifferentWording {
            return [(.keep, String(localized: "Keep as Is")), edit]
        }
        return [(.keep, String(localized: "Keep Suggestion")), (.restore, String(localized: "Use Original")), edit]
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

    func context(at index: Int) -> Context? {
        guard let span = ranges[index], let range = Range(span, in: text) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -16, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: 16, limitedBy: text.endIndex) ?? text.endIndex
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
    @State private var seenThrough = 0
    @State private var showsOriginal = false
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

    var body: some View {
        VStack(spacing: 0) {
            header
            if canReplace {
                comparisonScroll
            } else {
                fullReview
            }
            actions
        }
        .background { PageSurface(fallback: Theme.islandBackground) }
        .focusEffectDisabled()
        .accessibilityIdentifier("dictationReview")
    }

    private var comparisonScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                if items.indices.contains(index) {
                    comparison(items[index])
                }
                DisclosureGroup("Text to paste") {
                    transcript(draft.text).padding(.top, Theme.controlSpacing)
                }
                .settingsDisclosure()
            }
            .padding(.horizontal, Theme.pagePadding)
            .padding(.vertical, Theme.cardPadding)
        }
        .id(index)
    }

    // Give short references their natural height before the editor expands.
    // Long references scroll independently of the explanation and insertion point.
    private var fullReview: some View {
        VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .vertical) {
                reference.fixedSize(horizontal: false, vertical: true)
                ScrollView { reference }
                    .padding(.bottom, Theme.sectionTitleSpacing)
            }
            .id(index)
            .layoutPriority(1)
            HStack(alignment: .firstTextBaseline, spacing: Theme.controlSpacing) {
                Text("Text to paste").appFont(.body, weight: .medium).fixedSize()
                if exceedsItemLimit {
                    Text("Too many changes to list. Check the full text below.").supportingText()
                } else {
                    Text("The exact change is unclear. Edit the full text below.").supportingText()
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.pagePadding)
            .padding(.bottom, Theme.sectionTitleSpacing)
            GeometryReader { proxy in
                fullEditor(height: proxy.size.height)
            }
            .frame(minHeight: 60 * scale)
            .padding(.horizontal, Theme.pagePadding)
            .padding(.bottom, Theme.cardPadding)
        }
    }

    private var reference: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            if items.indices.contains(index) {
                comparison(items[index])
            }
            if !original.isEmpty && !showOriginalInline {
                // Preserve expansion when the longer reference switches to scrolling.
                DisclosureGroup("Full original transcript", isExpanded: $showsOriginal) {
                    transcript(original).padding(.top, Theme.controlSpacing)
                }
                .settingsDisclosure()
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.vertical, Theme.sectionTitleSpacing)
    }

    private var showOriginalInline: Bool {
        !canReplace && !items.isEmpty && !original.isEmpty && original.utf16.count <= 160
    }

    private var header: some View {
        HStack(spacing: Theme.controlSpacing) {
            Text("Review before pasting")
                .appFont(.headline)
                .accessibilityAddTraits(.isHeader)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if items.count > 1 {
                step(-1, title: "Previous Change", symbol: "chevron.backward")
                    .keyboardShortcut("[", modifiers: .command)
                Text("\(index + 1) of \(items.count)")
                    .appFont(.detail, weight: .medium)
                    .monospacedDigit()
                    .fixedSize()
                step(1, title: "Next Change", symbol: "chevron.forward")
                    .keyboardShortcut("]", modifiers: .command)
            }
        }
        .frame(minHeight: Theme.sectionTitleMinHeight)
        .padding(.horizontal, Theme.pagePadding)
        .padding(.top, Theme.cardPadding)
    }

    private func step(_ delta: Int, title: LocalizedStringResource, symbol: String) -> some View {
        Button {
            let next = index + delta
            guard items.indices.contains(next) else { return }
            if let playing { onPlay(playing) }
            index = next
            seenThrough = max(seenThrough, next)
        } label: {
            Image(systemName: symbol)
                .appFont(.detail, weight: .semibold)
                .frame(width: SoftControl.height, height: SoftControl.height)
        }
        .buttonStyle(SoftIconButtonStyle())
        .disabled(!items.indices.contains(index + delta))
        .accessibilityLabel(Text(title))
        .help(Text(title))
    }

    private func comparison(_ item: DictationReviewItem) -> some View {
        let snippet = draft.unlocatedContext(at: index)
        return SettingsCard {
            Text(verbatim: item.reason)
                .supportingText()
                .accessibilityIdentifier("dictationReview.reason")
            HStack(spacing: Theme.controlSpacing) {
                if let context = draft.context(at: index) {
                    Text(context.highlighted)
                        .appFont(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("dictationReview.context")
                } else if showOriginalInline {
                    Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
                        if item.original.isEmpty {
                            excerpt("Proposed text", item.proposed)
                        } else {
                            excerpt("Dictated text", item.original)
                        }
                        GridRow(alignment: .firstTextBaseline) {
                            Text("Full original transcript").supportingText()
                            transcript(original)
                        }
                    }
                } else if let snippet {
                    Text(verbatim: snippet)
                        .appFont(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                } else {
                    // Identify the clip without presenting old surrounding text as current.
                    VStack(alignment: .leading, spacing: 4) {
                        if item.original.isEmpty {
                            Text("Proposed text").supportingText()
                            transcript(item.proposed)
                        } else {
                            Text("Dictated text").supportingText()
                            transcript(item.original)
                        }
                    }
                }
                Spacer(minLength: 0)
                playback(item)
            }
            if item.hasDifferentWording && (canReplace || (!showOriginalInline && snippet != nil)) {
                RowDivider()
                Grid(alignment: .leading, horizontalSpacing: Theme.cardPadding, verticalSpacing: 8) {
                    excerpt("Dictated text", item.original)
                    excerpt("Proposed text", item.proposed)
                }
            }
            if canReplace {
                if !item.hasDifferentWording && draft.choice(at: index) == .edit {
                    Grid(alignment: .leading, horizontalSpacing: Theme.cardPadding) {
                        excerpt("Dictated text", item.original)
                    }
                }
                choiceControls(at: index)
            }
        }
    }

    private func playback(_ item: DictationReviewItem) -> some View {
        let active = playing == index
        return VStack(alignment: .trailing, spacing: 4) {
            Button { onPlay(index) } label: {
                if active {
                    Label("Pause", systemImage: "pause.fill")
                } else {
                    Label("Play Clip", systemImage: "play.fill")
                }
            }
            .buttonStyle(SoftButtonStyle())
            .keyboardShortcut("l", modifiers: .command)
            .accessibilityIdentifier("dictationReview.play")
            if item.isApproximate {
                Text("Approximate clip").supportingText()
            }
        }
    }

    private func excerpt(_ title: LocalizedStringResource, _ text: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(title).appFont(.detail, weight: .medium).foregroundStyle(.secondary)
            if text.isEmpty {
                Text("No text").appFont(.transcript).foregroundStyle(.secondary)
            } else {
                Text(verbatim: text)
                    .appFont(.emphasis, weight: .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func transcript(_ text: String) -> some View {
        Text(verbatim: text)
            .appFont(.transcript)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private func choiceControls(at position: Int) -> some View {
        // Capture this item's index, even for a final editor write during navigation.
        let choice = Binding<DictationReviewDraft.Choice>(
            get: { draft.choice(at: position) },
            set: { draft.apply(.choose(position, $0), onChangeDraft: onChangeDraft) }
        )
        SoftSegmentedPicker("Text to use", selection: choice, options: items[position].options)
        if choice.wrappedValue == .edit {
            ProfileTextEditor(title: String(localized: "Replacement text"),
                              text: Binding(get: { draft.replacement(at: position) },
                                            set: { draft.apply(.replace(position, $0), onChangeDraft: onChangeDraft) }),
                              height: 72 * scale, showsTitle: false, placeholder: "")
        }
    }

    private func fullEditor(height: CGFloat) -> some View {
        ProfileTextEditor(title: String(localized: "Text to paste"),
                          text: Binding(get: { draft.text },
                                        set: { draft.apply(.fullText($0), onChangeDraft: onChangeDraft) }),
                          height: height, showsTitle: false, placeholder: "")
    }

    private var actions: some View {
        let pending = seenThrough + 1 < items.count
        return VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            if draft.canRecover {
                HStack(spacing: Theme.controlSpacing) {
                    Button(String(localized: "Restore Previous Draft")) {
                        draft.apply(.recover, onChangeDraft: onChangeDraft)
                    }
                    .buttonStyle(SoftButtonStyle())
                    .fixedSize()
                    .accessibilityIdentifier("dictationReview.restoreDraft")
                    Text(verbatim: draft.textToKeep.trimmingCharacters(in: .whitespacesAndNewlines))
                        .appFont(.detail)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("dictationReview.previousDraft")
                }
            } else if pending {
                Text("Review the next change before pasting.").supportingText()
            }
            HStack(spacing: Theme.controlSpacing) {
                Button {
                    onDraft(draft.textToKeep)
                } label: {
                    if draft.isBlank { Text("Keep Previous Draft") }
                    else { Text("Keep Draft") }
                }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("dictationReview.draft")
                Spacer(minLength: 0)
                Button("Confirm and Paste") { onPaste(draft.text) }
                    .primaryButtonStyle()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(pending || draft.isBlank)
                    .accessibilityIdentifier("dictationReview.paste")
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.bottom, Theme.cardPadding)
    }
}
