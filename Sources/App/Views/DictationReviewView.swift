import Foundation
import SwiftUI

struct DictationReviewItem: Equatable {
    let original: String
    let proposed: String
    let context: String
    let range: NSRange?
    let isApproximate: Bool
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

    func applying(_ replacement: (Int) -> String) -> String {
        var result = ""
        var cursor = source.startIndex
        for span in ordered {
            result += source[cursor..<span.range.lowerBound]
            result += replacement(span.index)
            cursor = span.range.upperBound
        }
        result += source[cursor...]
        return result
    }
}

struct DictationReviewView: View {
    private enum Choice { case keep, restore, edit }

    private let original: String
    private let proposed: String
    private let items: [DictationReviewItem]
    private let playing: Int?
    private let onPlay: (Int) -> Void
    private let onPaste: (String) -> Void
    private let onDraft: (String) -> Void
    private let spans: ReviewSpans?

    @State private var index = 0
    @State private var seenThrough = 0
    @State private var choices: [Int: Choice] = [:]
    @State private var edits: [Int: String] = [:]
    @State private var fullEdit: String?
    @Environment(\.textScale) private var scale

    init(original: String, proposed: String, items: [DictationReviewItem], playing: Int?,
         onPlay: @escaping (Int) -> Void, onPaste: @escaping (String) -> Void,
         onDraft: @escaping (String) -> Void) {
        self.original = original
        self.proposed = proposed
        self.items = items
        self.playing = playing
        self.onPlay = onPlay
        self.onPaste = onPaste
        self.onDraft = onDraft
        spans = ReviewSpans(proposed, items: items)
    }

    private func replacement(at position: Int) -> String {
        let item = items[position]
        switch choices[position] ?? .keep {
        case .keep: return item.proposed
        case .restore: return item.original
        case .edit: return edits[position] ?? item.proposed
        }
    }

    private var result: String {
        fullEdit ?? spans?.applying(replacement(at:)) ?? proposed
    }

    private var canReplace: Bool {
        spans != nil && fullEdit == nil && items.indices.contains(index) && items[index].range != nil
    }

    // Short originals fit beside the context. Keep long ones out of the way
    // so the editable draft is reachable without scrolling past a transcript.
    private var showOriginalInline: Bool {
        !canReplace && !items.isEmpty && !original.isEmpty && original.utf16.count <= 160
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
                    if items.indices.contains(index) {
                        comparison(items[index])
                    }
                    if !canReplace {
                        fullEditor
                    } else {
                        DisclosureGroup("Text to paste") {
                            transcript(result).padding(.top, Theme.controlSpacing)
                        }
                        .settingsDisclosure()
                    }
                }
                .padding(.horizontal, Theme.pagePadding)
                .padding(.vertical, Theme.cardPadding)
            }
            .id(index)
            actions
        }
        .background { PageSurface(fallback: Theme.islandBackground) }
        .focusEffectDisabled()
        .accessibilityIdentifier("dictationReview")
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
        SettingsCard {
            HStack(spacing: Theme.controlSpacing) {
                if !item.context.isEmpty {
                    Text(verbatim: item.context)
                        .appFont(.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                playback(item)
            }
            if showOriginalInline {
                RowDivider()
                Text("Full original transcript").appFont(.detail, weight: .medium).foregroundStyle(.secondary)
                transcript(original)
            } else if canReplace || item.original != item.proposed {
                RowDivider()
                Grid(alignment: .leading, horizontalSpacing: Theme.cardPadding, verticalSpacing: 8) {
                    excerpt("Dictated text", item.original)
                    excerpt("Proposed text", item.proposed)
                }
            }
            if canReplace {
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
        let choice = Binding<Choice>(
            get: { choices[position] ?? .keep },
            set: { value in
                if value == .edit, edits[position] == nil {
                    edits[position] = replacement(at: position)
                }
                choices[position] = value
            }
        )
        SoftSegmentedPicker("Text to use", selection: choice, options: [
            (.keep, String(localized: "Keep Suggestion")),
            (.restore, String(localized: "Use Original")),
            (.edit, String(localized: "Edit"))
        ])
        if choice.wrappedValue == .edit {
            ProfileTextEditor(title: String(localized: "Replacement text"),
                              text: Binding(get: { edits[position] ?? items[position].proposed },
                                            set: { edits[position] = $0 }),
                              height: 72 * scale, showsTitle: false, placeholder: "")
        }
    }

    // The first free-form change snapshots all earlier choices. From then on,
    // the original offsets are stale and every step edits the same document.
    private var fullEditor: some View {
        VStack(alignment: .leading, spacing: Theme.sectionTitleSpacing) {
            Text("The exact change is unclear. Edit the full text below.").supportingText()
            ProfileTextEditor(title: String(localized: "Text to paste"),
                              text: Binding(get: { result }, set: { fullEdit = $0 }),
                              height: 126 * scale, placeholder: "")
            if !showOriginalInline && !original.isEmpty {
                DisclosureGroup("Full original transcript") {
                    transcript(original).padding(.top, Theme.controlSpacing)
                }
                .settingsDisclosure()
            }
        }
    }

    private var actions: some View {
        let text = result
        let pending = seenThrough + 1 < items.count
        return VStack(alignment: .leading, spacing: Theme.controlSpacing) {
            if pending {
                Text("Review the next change before pasting.").supportingText()
            }
            HStack(spacing: Theme.controlSpacing) {
                Button("Keep Draft") { onDraft(text) }
                    .buttonStyle(SoftButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("dictationReview.draft")
                Spacer(minLength: 0)
                Button("Confirm and Paste") { onPaste(text) }
                    .primaryButtonStyle()
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(pending || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("dictationReview.paste")
            }
        }
        .padding(.horizontal, Theme.pagePadding)
        .padding(.bottom, Theme.cardPadding)
    }
}
