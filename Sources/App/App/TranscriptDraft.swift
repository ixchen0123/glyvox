import GlyvoxCore

/// Changes to one transcript version that are not saved yet (AD-363). It keeps what was changed
/// apart from the saved version, so a change saved elsewhere meanwhile is neither lost nor
/// replaced in silence.
struct TranscriptDraft {
    /// One thing a person can change. A passage keeps its ID for as long as the version exists.
    enum Place: Hashable {
        case title, speakerName(String), text(Int), speaker(Int)
    }

    /// The saved version as last read.
    private(set) var saved: TranscriptDocument
    /// What the editor shows: the saved version with the changes.
    private(set) var document: TranscriptDocument
    /// The last batch of reassigned passages, which can be undone.
    private(set) var reassignment: SpeakerReassignment?
    /// Changed places whose saved value was changed meanwhile too. Saving replaces it, so the
    /// editor says so first.
    private(set) var conflicts: [Place] = []
    /// The saved value that each changed place had when it was changed.
    private var edits: [Place: Basis] = [:]
    private struct Basis { let value: String? }

    init(_ saved: TranscriptDocument) {
        self.saved = saved
        document = saved
    }

    var isEdited: Bool { !edits.isEmpty }

    mutating func change(_ change: (inout TranscriptDocument, inout SpeakerReassignment?) -> Void) {
        change(&document, &reassignment)
        compare()
    }

    /// Takes over a version saved meanwhile, as by a command or a finished summary, and keeps the changes.
    mutating func follow(_ new: TranscriptDocument) {
        let changed = edits.keys.map { ($0, value(at: $0, in: document)) }
        saved = new
        document = new
        for (place, value) in changed { set(value, at: place) }
        compare()
    }

    /// Gives up only the changes that would replace someone else's.
    mutating func loadSaved() {
        for place in conflicts { set(value(at: place, in: saved), at: place) }
        compare()
    }

    // MARK: - Comparing

    /// Text typed back to the saved one is no change. The shown version always comes from the
    /// saved one, so both list the same passages in the same order.
    private mutating func compare() {
        let before = edits
        edits = [:]
        conflicts = []
        func note(_ place: Place, saved: String?) {
            let basis = before[place] ?? Basis(value: saved)
            edits[place] = basis
            if basis.value != saved { conflicts.append(place) }
        }
        if document.title != saved.title { note(.title, saved: saved.title) }
        let names = Set(document.speakerNames.keys).union(saved.speakerNames.keys)
        for id in names.sorted() where document.speakerNames[id] != saved.speakerNames[id] {
            // An emptied field names nobody, unless the empty name is what adds the speaker.
            if saved.speakerNames[id] == nil, document.speakerNames[id] == "", SpeakerRoster(saved).ids.contains(id) {
                document.speakerNames[id] = nil
            } else {
                note(.speakerName(id), saved: saved.speakerNames[id])
            }
        }
        for (index, old) in saved.turns.enumerated() {
            if document.turns[index].text != old.text {
                note(.text(old.id), saved: old.text)
            } else if document.turns[index].editedText != old.editedText {
                document.turns[index].editedText = old.editedText
            }
            if document.turns[index].speaker != old.speaker { note(.speaker(old.id), saved: old.speaker) }
        }
        if edits.isEmpty { reassignment = nil }
    }

    private func value(at place: Place, in document: TranscriptDocument) -> String? {
        switch place {
        case .title: document.title
        case .speakerName(let id): document.speakerNames[id]
        case .text(let id): document.turns.first { $0.id == id }?.text
        case .speaker(let id): document.turns.first { $0.id == id }?.speaker
        }
    }

    private mutating func set(_ value: String?, at place: Place) {
        switch place {
        case .title: document.title = value ?? ""
        case .speakerName(let id): document.speakerNames[id] = value
        case .text(let id):
            guard let index = document.turns.firstIndex(where: { $0.id == id }) else { return }
            document.turns[index].editedText = value == document.turns[index].originalText ? nil : value
        case .speaker(let id):
            guard let index = document.turns.firstIndex(where: { $0.id == id }) else { return }
            document.turns[index].speaker = value
        }
    }
}
