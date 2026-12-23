import AppKit
@testable import GlyvoxCore
import SwiftUI
import XCTest

/// AD-265: the recording window counts down before a recording stops by itself.
final class RecordingLimitCountdownTests: XCTestCase {
    /// 30 seconds or a quarter of the limit, whichever is shorter; nothing below five.
    func testLeadFollowsTheLimit() {
        let expected: [(limit: TimeInterval, lead: Int?)] = [
            (600, 30), (300, 30), (120, 30), (60, 15), (30, 7), (20, 5),
            (19.9, nil), (19, nil), (10, nil), (0, nil), (-1, nil), (.infinity, nil),
        ]
        for (limit, lead) in expected {
            XCTAssertEqual(RecordingLimitCountdown(limit: limit)?.lead, lead, "limit \(limit)")
        }
        XCTAssertNil(RecordingLimitCountdown(limit: nil))
    }

    /// Nothing before the countdown, then each whole second once, and 1 until the stop.
    func testReadingsAtFixedTimes() throws {
        let expected: [(limit: TimeInterval, elapsed: TimeInterval, remaining: Int?)] = [
            (600, 0, nil), (600, 569.9, nil), (600, 570, 30), (600, 570.5, 30), (600, 571, 29),
            (600, 589.5, 11), (600, 590, 10), (600, 599, 1), (600, 599.9, 1), (600, 600, 1), (600, 601, 1),
            (60, 44.9, nil), (60, 45, 15), (60, 50, 10), (60, 59.5, 1),
            (30, 22.9, nil), (30, 23, 7), (30, 29, 1),
            (20, 14.9, nil), (20, 15, 5), (20, 19, 1),
            // Kept recordings can leave a limit that is not a whole second.
            (47.3, 36.2, nil), (47.3, 36.3, 11), (47.3, 46.3, 1),
        ]
        for (limit, elapsed, remaining) in expected {
            let countdown = try XCTUnwrap(RecordingLimitCountdown(limit: limit))
            XCTAssertEqual(countdown.reading(after: elapsed)?.remaining, remaining, "limit \(limit), elapsed \(elapsed)")
        }
    }

    /// The highlight starts at ten seconds; a short limit is highlighted from its first second.
    func testLastTenSecondsAreUrgent() throws {
        let long = try XCTUnwrap(RecordingLimitCountdown(limit: 600))
        XCTAssertEqual(long.reading(after: 589)?.isUrgent, false)
        XCTAssertEqual(long.reading(after: 590)?.isUrgent, true)
        let short = try XCTUnwrap(RecordingLimitCountdown(limit: 30))
        XCTAssertEqual(short.reading(after: 23)?.isUrgent, true)
    }

    /// The window wakes at the start and once a second, and every wake shows a new number.
    /// Real dates carry rounding, so this walks them instead of whole numbers.
    func testEveryScheduledMomentShowsTheNextNumber() throws {
        for limit in [600, 60, 30, 20, 47.3, 123.456] {
            let countdown = try XCTUnwrap(RecordingLimitCountdown(limit: limit))
            let start = Date(timeIntervalSinceReferenceDate: 820_000_000.123456)
            let moments = countdown.changes(from: start)
            XCTAssertEqual(moments.first, start)
            XCTAssertEqual(moments, moments.sorted())
            let readings = moments.map { countdown.reading(after: $0.timeIntervalSince(start)) }
            XCTAssertNil(readings[0], "limit \(limit)")
            // The closing date is the limit itself, which still reads 1.
            XCTAssertEqual(readings.dropFirst().map { $0?.remaining }, (1...countdown.lead).reversed().map { $0 } + [1], "limit \(limit)")
            XCTAssertEqual(moments[moments.count - 1].timeIntervalSince(start), limit, accuracy: 0.001)
            XCTAssertTrue(readings.dropFirst().allSatisfy { $0?.lead == countdown.lead })
        }
    }

    /// Every style shows the countdown with the timer off or on, on either side, and the
    /// capsule keeps one size from the first number to the last.
    @MainActor
    func testCapsuleKeepsOneSizeInEveryStyleAndTimerPosition() {
        func size(_ snapshot: HUDSnapshot, _ style: HUDStyle, _ timer: HUDTimerOptions) -> CGSize {
            NSHostingView(rootView: IndicatorView(snapshot: snapshot, style: style, timer: timer)).fittingSize
        }
        func recording(_ remaining: Int?) -> HUDSnapshot {
            HUDSnapshot(state: .recording, levels: [], elapsed: 590, countdown: remaining.map { .init(remaining: $0, lead: 30) })
        }
        var widths: Set<CGFloat> = []
        for style in HUDStyle.visibleStyles {
            XCTAssertEqual(size(recording(nil), style, HUDTimerOptions()), CGSize(width: 94, height: 34), "Nothing is reserved before the countdown")
            for enabled in [false, true] {
                for position in HUDTimerOptions.Position.allCases {
                    for remaining in [30, 11, 10, 1] {
                        let size = size(recording(remaining), style, HUDTimerOptions(isEnabled: enabled, position: position))
                        XCTAssertEqual(size.height, 34)
                        widths.insert(size.width)
                    }
                }
            }
        }
        XCTAssertEqual(widths.count, 1, "\(widths)")
        XCTAssertGreaterThan(widths.first ?? 0, 94)
    }

    /// VoiceOver hears the reason once, after the microphone is off, and only for a
    /// recording that stopped by itself. No recording window opens here.
    @MainActor
    func testReasonIsSpokenOnceAndNeverWhileRecording() {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        let pipeline = fixture.container.pipeline
        var spoken: [String] = []
        let panel = IndicatorPanelController(pipeline: pipeline, style: { .none }, messagePasteboard: clipboard,
                                             announce: { text, _ in spoken.append(text) })
        panel.update(for: .recording)
        panel.update(for: .transcribing)
        XCTAssertEqual(spoken, [], "The user stopped this one")

        panel.update(for: .recording)
        pipeline.limitStop = (pipeline.generation, "Reason")
        XCTAssertEqual(pipeline.hudLimit.stopNotice, "Reason")
        panel.update(for: .recording, isStateChange: false)
        XCTAssertEqual(spoken, [])
        panel.update(for: .transcribing)
        panel.update(for: .transcribing, isStateChange: false)
        panel.update(for: .refining)
        XCTAssertEqual(spoken, ["Reason"])

        pipeline.limitStop = (UUID(), "Older recording")
        XCTAssertNil(pipeline.hudLimit.stopNotice)
        pipeline.limitStop = nil
    }

    /// The label changes only for a recording that stopped by itself, and only while transcribing.
    @MainActor
    func testStopLabelShowsOnlyWhileTranscribing() {
        func width(_ state: PipelineState, stopped: Bool) -> CGFloat {
            NSHostingView(rootView: IndicatorView(snapshot: HUDSnapshot(state: state, levels: [], elapsed: 600, stoppedAtLimit: stopped))).fittingSize.width
        }
        XCTAssertGreaterThan(width(.transcribing, stopped: true), width(.transcribing, stopped: false))
        XCTAssertEqual(width(.refining, stopped: true), width(.refining, stopped: false))
        XCTAssertEqual(width(.recording, stopped: true), width(.recording, stopped: false))
    }
}
