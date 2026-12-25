import Foundation
import GlyvoxControl
@testable import GlyvoxCore

/// One thing a person, a command or Glyvox itself does while transcripts have changes that are
/// not saved. The description is the Swift that repeats it.
struct DraftStep: Equatable, Sendable, CustomStringConvertible {
    enum Kind: String, CaseIterable, Sendable {
        // The editor
        case open, typeTitle, typeName, typeText, typeSaved, addSpeaker, assign, assignAll, undo
        case save, discard, loadSaved
        // What takes the editor away
        case leavePage, closeWindow
        // Changes made elsewhere: a finished summary, a command that began earlier, another window
        case summaryArrives, changeElsewhere, changeUnnoticed, sameElsewhere, deleteElsewhere
        // The `glyvox` command
        case commandEdit, commandRename, commandSpeakers, commandDelete, commandCleanup
        case cleanUpHistory, cleanUpAudio, quit
    }
    /// Which transcript, and which speaker or passage in it.
    enum Item: Int, CaseIterable, Sendable { case first, second }

    var kind: Kind
    var item = Item.first
    var place = Item.first

    static func step(_ kind: Kind, _ item: Item = .first, _ place: Item = .first) -> DraftStep { DraftStep(kind: kind, item: item, place: place) }
    var description: String { ".step(.\(kind.rawValue), .\(item), .\(place))" }
}

struct DraftViolation: Error {
    enum Rule: String {
        case typedSurvives = "Typed text never disappears without a word"
        case onlyWhatWasChanged = "Saving writes what was changed and nothing else"
        case conflictsTold = "A change made elsewhere is never replaced in silence"
        case quitAsks = "Quitting asks about unsaved changes, and only then"
        case commandsWait = "A command leaves a transcript with unsaved changes alone, and nothing else"
        case deletedStaysDeleted = "What was deleted never comes back"
        case stepsEnd = "Every step ends"
    }
    let rule: Rule
    let detail: String
}

/// Two transcripts on one Mac. The editor does here what its view does; everything behind it is production code.
@MainActor
final class TranscriptDraftWorld {
    private typealias Rule = DraftViolation.Rule
    private typealias Place = TranscriptDraft.Place
    private typealias Values = [Place: String]
    /// What is on disk, what the changes were last compared with, and the changes themselves.
    private struct Expected {
        var disk: Values
        var seen: Values
        var typed: [Place: (basis: String?, value: String?)] = [:]
        /// Passages of the last batch, while it can be undone.
        var batch: (source: String, destination: String, turns: Set<Int>)?

        func shown(_ place: Place) -> String? { typed[place].map(\.value) ?? seen[place] }
        var conflicts: Set<Place> { Set(typed.filter { $0.value.basis != seen[$0.key] }.keys) }

        mutating func type(_ value: String?, at place: Place) {
            typed[place] = value == seen[place] ? nil : (basis: typed[place].map(\.basis) ?? seen[place], value: value)
            settle()
        }
        mutating func follow() {
            seen = disk
            typed = typed.filter { $0.value.value != seen[$0.key] }
            settle()
        }
        mutating func settle() { if typed.isEmpty { batch = nil } }
    }

    private(set) var done: [DraftStep.Kind: Int] = [:]
    private let fixture: IsolatedContainer
    private let history: HistoryStore
    private var container: AppContainer { fixture.container }
    private var drafts: EditingDrafts { container.navigation.drafts }
    /// By transcript ID, in the order of `DraftStep.Item`.
    private var ids: [String] = []
    private var expected: [String: Expected] = [:]
    /// The version the open editor holds.
    private var editor: TranscriptDocument?
    private var texts = 0

    init() throws {
        fixture = IsolatedContainer(transcriber: { DraftSpeech(id: $0.engineID) })
        guard let history = fixture.container.history else { throw DraftViolation(rule: .stepsEnd, detail: "History is not open") }
        self.history = history
        container.settings.commandLineEnabled = true
        for _ in DraftStep.Item.allCases { try addTranscript() }
    }

    func close() {
        container.controlServer.stop()
        fixture.tearDown()
    }

    var state: String { "open \(editor?.title ?? "none"), page \(container.navigation.page), typed \(expected.mapValues(\.typed))" }

    func run(_ step: DraftStep) async throws {
        if try await perform(step) { done[step.kind, default: 0] += 1 }
        try check()
    }

    // MARK: - Steps

    private func perform(_ step: DraftStep) async throws -> Bool {
        let id = ids[step.item.rawValue]
        switch step.kind {
        case .open:
            guard editor == nil, let saved = try history.document(id: id) else { return false }
            container.navigation.page = .meetings
            editor = saved
            try readSaved()
        case .typeTitle: return type(.title, fresh()) { $0.title = $1 }
        case .typeName:
            let speaker = ["1", "2"][step.place.rawValue]
            return type(.speakerName(speaker), fresh()) { $0.setSpeakerName($1, for: speaker) }
        case .typeText:
            let turn = step.place.rawValue
            return type(.text(turn), fresh()) { $0.turns[turn].editedText = $1 }
        case .typeSaved:
            // Typed back to what is saved, which is no change.
            guard let editor, let place = [Place.title, .text(0)].first(where: { expected[editor.id]?.typed[$0] != nil }) else { return false }
            let value = expected[editor.id]?.seen[place] ?? ""
            return type(place, value) { if place == .title { $0.title = $1 } else { $0.turns[0].editedText = $1 } }
        case .addSpeaker:
            guard let editor, expected[editor.id]?.shown(.speakerName("3")) == nil else { return false }
            return type(.speakerName("3"), "") { $0.setSpeakerName($1, for: "3") }
        case .assign:
            guard let editor, let shown = expected[editor.id]?.shown(.speaker(0)) else { return false }
            let new = shown == "1" ? "2" : "1"
            drafts.changeTranscript(editor) { document, reassignment in
                reassignment?.exclude(document.turns[0].id)
                if reassignment?.count == 0 { reassignment = nil }
                document.turns[0].speaker = new
            }
            expected[editor.id]?.batch?.turns.remove(0)
            if expected[editor.id]?.batch?.turns.isEmpty == true { expected[editor.id]?.batch = nil }
            expected[editor.id]?.type(new, at: .speaker(0))
        case .assignAll:
            guard let editor, let all = expected[editor.id] else { return false }
            let source = ["1", "2"][step.place.rawValue], destination = source == "1" ? "2" : "1"
            let turns = Set((0..<4).filter { all.shown(.speaker($0)) == source })
            guard turns.count > 1 else { return false }
            drafts.changeTranscript(editor) { document, reassignment in
                reassignment = SpeakerReassignment.apply(from: source, to: destination, expectedCount: turns.count, in: &document) ?? reassignment
            }
            expected[editor.id]?.batch = (source, destination, turns)
            for turn in turns { retype(destination, at: .speaker(turn), in: editor.id) }
            expected[editor.id]?.settle()
        case .undo:
            guard let editor, let batch = expected[editor.id]?.batch else { return false }
            guard drafts.transcripts[editor.id]?.reassignment != nil else { throw broken(.typedSurvives, "The batch cannot be undone any more") }
            drafts.changeTranscript(editor) { document, reassignment in
                reassignment?.undo(in: &document)
                reassignment = nil
            }
            for turn in batch.turns where expected[editor.id]?.shown(.speaker(turn)) == batch.destination { retype(batch.source, at: .speaker(turn), in: editor.id) }
            expected[editor.id]?.batch = nil
        case .save:
            guard let editor, let before = expected[editor.id], !before.typed.isEmpty else { return false }
            try save(editor, before)
        case .discard:
            guard let editor, expected[editor.id]?.typed.isEmpty == false else { return false }
            drafts.discardTranscript(editor.id)
            expected[editor.id]?.typed = [:]
            expected[editor.id]?.batch = nil
            self.editor = nil
        case .loadSaved:
            guard let editor, let conflicts = expected[editor.id]?.conflicts, !conflicts.isEmpty else { return false }
            drafts.loadSavedTranscript(editor.id)
            for place in conflicts { expected[editor.id]?.typed[place] = nil }
            expected[editor.id]?.settle()

        case .leavePage:
            guard editor != nil else { return false }
            // A blocked dictation shows Home; the menu, ⌘, and `glyvox open` any page. Not through
            // them: they would bring the test to the front.
            container.navigation.page = step.place == .first ? .home : .history
            editor = nil
        case .closeWindow:
            guard editor != nil else { return false }
            editor = nil

        case .summaryArrives:
            guard var saved = try history.document(id: id) else { return false }
            saved.summary = fresh()
            try history.updateDocument(saved)
            try notice()
        case .changeElsewhere, .changeUnnoticed:
            let turn = step.place.rawValue
            try change(id, .text(turn), fresh())
            try change(id, .title, step.place == .first ? fresh() : expected[id]?.disk[.title] ?? "")
            if step.kind == .changeElsewhere { try notice() }
        case .sameElsewhere:
            guard let typed = expected[id]?.typed, let place = [Place.title, .text(0), .text(1)].first(where: { typed[$0] != nil }) else { return false }
            try change(id, place, typed[place]?.value ?? "")
            try notice()
        case .deleteElsewhere:
            // As the window does it after its question.
            guard let document = try history.document(id: id) else { return false }
            try await container.deleteTranscript(document)
            try replace(id)

        case .commandEdit:
            let value = fresh()
            if try await command("transcripts edit", on: id, ["passage": .string(String(step.place.rawValue)), "text": .string(value)]) {
                expected[id]?.disk[.text(step.place.rawValue)] = value
            }
            try notice()
        case .commandRename:
            let value = fresh()
            if try await command("transcripts rename", on: id, ["title": .string(value)]) { expected[id]?.disk[.title] = value }
            try notice()
        case .commandSpeakers:
            let value = fresh()
            if try await command("transcripts speakers", on: id, ["rename": [.string("1=\(value)")]]) { expected[id]?.disk[.speakerName("1")] = value }
            try notice()
        case .commandDelete:
            if try await command("transcripts delete", on: id, ["yes": true], list: true) { try replace(id) }
        case .commandCleanup:
            if let problem = await failure("cleanup request", ["scope": "audio"]) { throw broken(.commandsWait, "“cleanup request” was refused: \(problem)") }
            container.navigation.requestedCleanup = nil
            editor = nil
        case .cleanUpHistory, .cleanUpAudio:
            let removes = step.kind == .cleanUpHistory
            editor = nil
            await container.performCleanup(removes ? .history : .audio)
            if let problem = container.cleanup.error { throw broken(.stepsEnd, "Cleanup stopped: \(problem)") }
            if removes {
                if drafts.hasUnsavedTranscripts { throw broken(.deletedStaysDeleted, "Changes to deleted transcripts are still there") }
                for id in ids { try replace(id) }
            }
        case .quit:
            QuitReview.finishEditing(in: container)
            let asks = QuitReview.pending(in: container).contains(.unsavedTranscripts)
            if asks != expected.values.contains(where: { !$0.typed.isEmpty }) {
                throw broken(.quitAsks, asks ? "Quitting asks about nothing" : "Quitting loses changes without asking")
            }
        }
        return true
    }

    /// What the view does when it opens and after `historyEntriesChanged`.
    private func readSaved() throws {
        guard let open = editor else { return }
        guard let found = try history.document(id: open.id) else { throw broken(.stepsEnd, "The open transcript is gone") }
        editor = found
        drafts.followTranscript(found)
        expected[found.id]?.follow()
    }
    private func notice() throws { try readSaved() }

    private func type(_ place: Place, _ value: String, _ change: (inout TranscriptDocument, String) -> Void) -> Bool {
        guard let editor else { return false }
        drafts.changeTranscript(editor) { document, _ in change(&document, value) }
        expected[editor.id]?.type(value, at: place)
        return true
    }
    /// One passage of a batch: whether anything is left to undo is settled after the last.
    private func retype(_ value: String, at place: Place, in id: String) {
        guard var one = expected[id] else { return }
        let batch = one.batch
        one.type(value, at: place)
        one.batch = batch
        expected[id] = one
    }

    private func save(_ editor: TranscriptDocument, _ before: Expected) throws {
        var after = before
        after.follow()
        let isTold = after.conflicts.isSubset(of: before.conflicts)
        let result = try drafts.saveTranscript(editor.id, to: history)
        if after.typed.isEmpty {
            if result == nil { throw broken(.stepsEnd, "Saving what is saved already failed") }
        } else if isTold {
            if result == nil { throw broken(.stepsEnd, "Saving was refused although the person knew") }
            for (place, typed) in after.typed { after.disk[place] = typed.value }
            after.typed = [:]
            after.follow()
        } else if result != nil {
            throw broken(.conflictsTold, "Saving replaced a change that nobody was told about")
        }
        expected[editor.id] = after
        try readSaved()
    }

    // MARK: - Transcripts

    private func addTranscript(at index: Int? = nil) throws {
        let asset = try history.saveRecording(samples: [Float](repeating: 0.1, count: 1_600), source: .imported)
        var document = try history.createDocument(asset: asset, title: fresh(), configuration: MediaConfiguration(identifySpeakers: true))
        // A pause between them makes each its own passage.
        document.words = (0..<4).map { index -> TranscriptWord in
            let start = Double(index * 5)
            return TranscriptWord(start: start, end: start + 1, text: "Passage \(index)", speaker: index < 3 ? "1" : "2")
        }
        document.rebuildTurns()
        document.speakerNames = ["1": "Ana", "2": "Ben"]
        document.stage = .completed
        document.transcriptionComplete = true
        document = try history.updateDocument(document)
        guard document.turns.map(\.id) == [0, 1, 2, 3] else { throw broken(.stepsEnd, "The example has \(document.turns.count) passages") }
        if let index { ids[index] = document.id } else { ids.append(document.id) }
        let values = Self.values(document)
        expected[document.id] = Expected(disk: values, seen: values)
    }

    /// It was deleted; another one takes its place, so later steps have something to work with.
    private func replace(_ id: String) throws {
        guard let index = ids.firstIndex(of: id) else { return }
        if try history.document(id: id) != nil { throw broken(.deletedStaysDeleted, "“\(id)” is still there") }
        if drafts.isEdited(transcript: id) { throw broken(.deletedStaysDeleted, "Changes to a deleted transcript are still there") }
        if editor?.id == id { editor = nil }
        expected[id] = nil
        try addTranscript(at: index)
    }

    private func change(_ id: String, _ place: Place, _ value: String) throws {
        guard var saved = try history.document(id: id) else { return }
        switch place {
        case .title: saved.title = value
        case .text(let turn): saved.turns[turn].editedText = value
        default: return
        }
        try history.updateDocument(saved)
        expected[id]?.disk[place] = value
    }

    private static func values(_ document: TranscriptDocument) -> Values {
        var values: Values = [.title: document.title]
        for (id, name) in document.speakerNames { values[.speakerName(id)] = name }
        for turn in document.turns {
            values[.text(turn.id)] = turn.text
            values[.speaker(turn.id)] = turn.speaker
        }
        return values
    }

    private func fresh() -> String {
        texts += 1
        return "Field notes \(texts)"
    }

    // MARK: - The command

    private func failure(_ id: String, _ arguments: [String: JSONValue]) async -> ControlError? {
        let staging = ControlStaging(directory: ControlPaths(dataDirectory: container.dataDirectory).staging)
        let reply = await ControlRouter(container: container, staging: staging)
            .perform(ControlRequest(v: ControlProtocol.version, command: id, args: arguments), cancellation: ControlCancellation()) { _ in }
        if case .failure(let error) = reply { return error }
        return nil
    }

    /// Whether it changed the transcript. It must not while there are unsaved changes, and must otherwise.
    private func command(_ id: String, on transcript: String, _ arguments: [String: JSONValue], list: Bool = false) async throws -> Bool {
        var arguments = arguments
        arguments["transcript"] = list ? .strings([transcript]) : .string(transcript)
        let isEdited = expected[transcript]?.typed.isEmpty == false
        let problem = await failure(id, arguments)
        if isEdited, problem?.code != .busy { throw broken(.commandsWait, "“\(id)” went past unsaved changes: \(problem?.message ?? "it ran")") }
        if !isEdited, let problem { throw broken(.commandsWait, "“\(id)” was refused: \(problem.message)") }
        return problem == nil
    }

    // MARK: - Checks

    private func broken(_ rule: Rule, _ detail: String) -> DraftViolation { DraftViolation(rule: rule, detail: "\(detail)\n  \(state)") }

    private func check() throws {
        for id in ids {
            guard let wanted = expected[id] else { continue }
            guard let saved = try history.document(id: id) else { throw broken(.onlyWhatWasChanged, "“\(id)” is gone") }
            let disk = Self.values(saved)
            if disk != wanted.disk { throw broken(.onlyWhatWasChanged, Self.differences(wanted.disk, disk)) }
            let draft = drafts.transcripts[id]
            if (draft != nil) != !wanted.typed.isEmpty || drafts.isEdited(transcript: id) != !wanted.typed.isEmpty {
                throw broken(.typedSurvives, wanted.typed.isEmpty ? "Something counts as unsaved that is not" : "The changes are gone")
            }
            guard let draft else { continue }
            var shown = wanted.seen
            for (place, typed) in wanted.typed { shown[place] = typed.value }
            if Self.values(draft.document) != shown { throw broken(.typedSurvives, Self.differences(shown, Self.values(draft.document))) }
            if Set(draft.conflicts) != wanted.conflicts { throw broken(.conflictsTold, "Told about \(draft.conflicts), not \(wanted.conflicts)") }
            if (draft.reassignment != nil) != (wanted.batch != nil) { throw broken(.typedSurvives, "Undo is \(draft.reassignment == nil ? "gone" : "still there")") }
        }
        if let editor, drafts.transcripts[editor.id] == nil, let wanted = expected[editor.id], Self.values(editor) != wanted.seen {
            throw broken(.typedSurvives, "The editor shows an old version: \(Self.differences(wanted.seen, Self.values(editor)))")
        }
    }

    private static func differences(_ wanted: Values, _ found: Values) -> String {
        Set(wanted.keys).union(found.keys).filter { wanted[$0] != found[$0] }
            .map { "\($0): expected \(wanted[$0] ?? "none"), found \(found[$0] ?? "none")" }.sorted().joined(separator: "\n  ")
    }
}

/// Once a cleanup ends, the app prepares its speech model as at launch.
struct DraftSpeech: Transcriber {
    let id: String
    func prepare() async throws {}
    func transcribe(samples: [Float], hints: TranscriptionHints) async throws -> Transcript { throw CancellationError() }
}
