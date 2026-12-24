import AppKit
@testable import GlyvoxCore
import XCTest

/// What the interface review of 2026-12-25 found on Models and in the import sheet (AD-345).
@MainActor
final class ModelsReviewTests: XCTestCase {
    private var cloudModels: [(preset: EndpointPreset.Speech, model: SpeechModelInfo)] {
        EndpointPreset.asr.flatMap { preset in SpeechModelInfo.models(for: preset.kind).map { (preset, $0) } }
    }

    private func info(_ preset: EndpointPreset.Speech, _ model: SpeechModelInfo) -> ModelInfo {
        var config = ASRConfig()
        config.select(preset.kind)
        config.selectModel(model.id)
        let id = "\(preset.id)/\(model.id)"
        return ModelInfo(preset: preset, model: model, languages: .make(id: id, title: model.title, config: config))
    }

    // MARK: - Names

    func testShortHyphenatedNamesStayInOnePieceAndLongOnesMayBreak() {
        XCTAssertEqual("Qwen3-ASR 1.7B".keepingHyphenatedWords, "Qwen3-\u{2060}ASR 1.7B")
        XCTAssertEqual("GigaAM v3 E2E-RNN-T".keepingHyphenatedWords, "GigaAM v3 E2E-\u{2060}RNN-\u{2060}T")
        XCTAssertEqual("MOSS-Transcribe-Diarize".keepingHyphenatedWords, "MOSS-Transcribe-Diarize")
        XCTAssertEqual("Whisper Large v3".keepingHyphenatedWords, "Whisper Large v3")
        XCTAssertEqual("Qwen3-ASR 1.7B".keepingHyphenatedWords.spoken, "Qwen3-ASR 1.7B")
    }

    /// A piece wider than the column would break between two letters.
    func testEveryNameFitsTheNarrowestColumnAtLargerText() {
        let narrowest: CGFloat = 124
        let font = NSFont.systemFont(ofSize: TextStyle.scaled(TextStyle.body.size, by: 1.24), weight: .medium)
        for title in ModelCatalogue.entries.map(\.title) + cloudModels.map(\.model.title) {
            let pieces = title.keepingHyphenatedWords.replacingOccurrences(of: "-\u{2060}", with: "\u{2011}")
                .replacingOccurrences(of: "-", with: "- ").split(separator: " ")
            for piece in pieces {
                let text = piece.replacingOccurrences(of: "\u{2011}", with: "-")
                let width = (text as NSString).size(withAttributes: [.font: font]).width
                XCTAssertLessThanOrEqual(width, narrowest, "\(title): \(text)")
            }
        }
    }

    // MARK: - Details

    func testDetailsNameTheLanguagesOnceAndKeepRetirementApart() {
        let strength = String(localized: "Strength"), languages = String(localized: "Languages")
        var repeated = 0, retiring = 0
        for (preset, model) in cloudModels {
            let info = info(preset, model)
            let values = Dictionary(grouping: info.facts, by: \.label).mapValues { $0.map(\.value) }
            XCTAssertEqual(values[languages], [info.languages.label], model.id)
            if model.quality == info.languages.label {
                repeated += 1
                XCTAssertNil(values[strength], "\(model.id) says \(model.quality) twice")
            } else {
                XCTAssertEqual(values[strength], [model.quality], model.id)
            }
            guard let retirement = SpeechModelRetirement.of(preset.kind, model: model.id) else {
                XCTAssertNil(info.retirement, model.id)
                continue
            }
            retiring += 1
            XCTAssertEqual(info.retirement, ModelRetirementTag.label(retirement) + "\n" + ModelRetirementTag.detail(retirement))
            XCTAssertFalse(info.notes.contains { $0.contains(ModelRetirementTag.label(retirement)) }, model.id)
        }
        XCTAssertGreaterThan(repeated, 0, "No model lists its languages as its strength any more")
        XCTAssertGreaterThan(retiring, 0, "No listed model is being retired any more")
    }

    func testEveryDetailIsALineOfItsOwn() {
        for info in ModelCatalogue.entries.map({ ModelInfo(entry: $0) }) + cloudModels.map({ info($0.preset, $0.model) }) {
            XCTAssertFalse(info.notes.isEmpty, info.id)
            XCTAssertEqual(Set(info.notes).count, info.notes.count, "\(info.id) repeats a line")
            for note in info.notes { XCTAssertEqual(note, note.withoutLoneStop, info.id) }
        }
    }

    // MARK: - Full stops

    func testOnlyALoneSentenceLosesItsFullStop() {
        for (text, expected) in [
            ("Supports 30 languages.", "Supports 30 languages"),
            ("Nova-3 costs $0.258 per hour.", "Nova-3 costs $0.258 per hour"),
            ("Admite 30 idiomas.", "Admite 30 idiomas"),
            ("30 言語に対応しています。", "30 言語に対応しています"),
            ("支援 30 種語言。", "支援 30 種語言"),
            ("One. Two.", "One. Two."),
            ("Is it on? Turn it on.", "Is it on? Turn it on."),
            ("第一句。第二句。", "第一句。第二句。"),
            ("要開啟嗎？請開啟。", "要開啟嗎？請開啟。"),
            ("Loading...", "Loading..."),
            ("No stop", "No stop"),
            ("", ""),
        ] {
            XCTAssertEqual(text.withoutLoneStop, expected)
        }
    }

    // MARK: - Where the table opens

    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    func testTheTableOpensAtTheModelInUseAndFollowsRowsThatLoadLate() {
        var opening = ModelTableOpening()
        XCTAssertEqual(opening.target(.init(id: "used", position: 7), now: start)?.id, "used")
        let later = opening.target(.init(id: "used", position: 12), now: start.addingTimeInterval(2))
        XCTAssertEqual(later?.position, 12)
        XCTAssertNil(opening.target(.init(id: "used", position: 20), now: start.addingTimeInterval(ModelTableOpening.settleSeconds + 1)),
                     "A list that has been open for a while never moves")
    }

    /// OpenRouter's list loads after the table opened.
    func testAModelListedLaterIsShownOnceItIsThere() {
        var opening = ModelTableOpening()
        XCTAssertNil(opening.target(.init(id: "used", position: nil), now: start))
        XCTAssertEqual(opening.target(.init(id: "used", position: 9), now: start.addingTimeInterval(2))?.position, 9)
    }

    func testTheTableStaysAtTheTopWhenNothingIsHiddenAboveIt() {
        var first = ModelTableOpening()
        XCTAssertNil(first.target(.init(id: "used", position: 0), now: start))
        var none = ModelTableOpening()
        XCTAssertNil(none.target(nil, now: start))
        XCTAssertNil(none.target(.init(id: "chosen", position: 9), now: start.addingTimeInterval(1)),
                     "A model chosen after the list opened must not move it")
    }

    func testChoosingAModelOrScrollingNeverMovesTheTable() {
        var opening = ModelTableOpening()
        XCTAssertNotNil(opening.target(.init(id: "used", position: 7), now: start))
        XCTAssertNil(opening.target(.init(id: "chosen", position: 3), now: start.addingTimeInterval(1)))
        XCTAssertNotNil(opening.target(.init(id: "used", position: 7), now: start.addingTimeInterval(1)))
        opening.personScrolled()
        XCTAssertNil(opening.target(.init(id: "used", position: 8), now: start.addingTimeInterval(1.5)))
    }

    // MARK: - The import sheet

    func testATimedImportExplainsItselfInTwoLines() {
        for engine in [MediaConfiguration.Engine.local, .soniox] {
            for speakers in [true, false, nil] {
                let configuration = MediaConfiguration(engine: engine, identifySpeakers: speakers == true)
                let notes = MediaImportSheet.timedNotes(for: configuration, speakers: speakers)
                XCTAssertTrue((1...2).contains(notes.count), "\(engine) \(String(describing: speakers)): \(notes)")
                XCTAssertEqual(notes.contains { $0.contains("Soniox") }, engine == .soniox, "Where the audio goes must stay")
                XCTAssertEqual(notes.contains { $0.contains("stays on this Mac") }, engine == .local)
                XCTAssertEqual(notes.contains { $0.contains("Experimental features") }, speakers == nil)
                XCTAssertEqual(notes.contains { $0.contains("Speaker labels may be wrong") }, engine == .local && speakers == true)
            }
        }
    }

    func testOnlyAChosenNumberOfSpeakersAsksToCountThem() {
        XCTAssertNil(MediaImportSheet.speakerCountHint(nil))
        XCTAssertNotNil(MediaImportSheet.speakerCountHint(2))
    }
}
