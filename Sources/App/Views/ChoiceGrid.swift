import SwiftUI

/// Which choices a collapsed `ChoiceGrid` shows: one row that always includes the
/// selected choice, so a saved setting is never hidden behind Show All.
enum CollapsedChoices {
    static let count = 3

    /// `current` is the row already on screen. It stays while it holds the selection,
    /// so choosing another tile never moves the tiles under the pointer.
    static func visible<Choice: Equatable>(_ choices: [Choice], selected: Choice, keeping current: [Choice] = []) -> [Choice] {
        if current.contains(selected) { return current }
        let first = Array(choices.prefix(count))
        guard !first.contains(selected), choices.contains(selected) else { return first }
        return Array(first.dropLast()) + [selected]
    }
}

/// Preview tiles in three columns for a stacked setting row. Opens with one row;
/// Show All lists every choice, Show Less returns to the row. Not remembered.
struct ChoiceGrid<Choice: Identifiable & Equatable, Tile: View>: View {
    /// Names the setting for VoiceOver, since a page holds several Show All buttons.
    private let title: String
    private let choices: [Choice]
    private let selected: Choice
    private let identifier: String
    private let tile: (Choice) -> Tile

    /// `GLYVOX_RENDER_ALL_CHOICES=1` renders the expanded state.
    @State private var showsAll = RenderMode.value("ALL_CHOICES") == "1"
    @State private var row: [Choice]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(_ title: LocalizedStringResource, choices: [Choice], selected: Choice, identifier: String,
         @ViewBuilder tile: @escaping (Choice) -> Tile) {
        self.title = String(localized: title)
        self.choices = choices
        self.selected = selected
        self.identifier = identifier
        self.tile = tile
        _row = State(initialValue: CollapsedChoices.visible(choices, selected: selected))
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(HUDPreview.tileWidth), spacing: 10), count: CollapsedChoices.count), spacing: 12) {
                ForEach(showsAll ? choices : CollapsedChoices.visible(choices, selected: selected, keeping: row)) { tile($0) }
            }
            .frame(width: HUDPreview.tileWidth * 3 + 20)
            if choices.count > CollapsedChoices.count {
                Button(label) {
                    if showsAll { row = CollapsedChoices.visible(choices, selected: selected) }
                    withAnimation(reduceMotion ? nil : .snappy) { showsAll.toggle() }
                }
                .buttonStyle(SoftButtonStyle())
                .accessibilityLabel(Text(verbatim: "\(label), \(title)"))
                .accessibilityIdentifier(identifier)
            }
        }
        .onChange(of: selected) { _, selected in
            row = CollapsedChoices.visible(choices, selected: selected, keeping: row)
        }
    }

    private var label: String {
        showsAll ? String(localized: "Show Less") : String(localized: "Show All (\(choices.count))")
    }
}
