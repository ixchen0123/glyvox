import AppKit
@testable import GlyvoxCore
import SwiftUI
import XCTest

/// AD-378: the recording window says that a press during processing records nothing.
final class IgnoredPressWindowTests: XCTestCase {
    /// The capsule widens once, for the label, and then keeps its size through every stage.
    @MainActor
    func testCapsuleKeepsOneSizeUntilTheEarlierDictationEnds() {
        func size(_ state: PipelineState, _ style: HUDStyle, _ timer: HUDTimerOptions, notRecording: Bool, stopped: Bool = false) -> CGSize {
            let snapshot = HUDSnapshot(state: state, levels: [], elapsed: 7, stoppedAtLimit: stopped, notRecording: notRecording)
            return NSHostingView(rootView: IndicatorView(snapshot: snapshot, style: style, timer: timer)).fittingSize
        }
        var sizes: Set<CGFloat> = []
        for style in HUDStyle.visibleStyles {
            for enabled in [false, true] {
                for position in HUDTimerOptions.Position.allCases {
                    let timer = HUDTimerOptions(isEnabled: enabled, position: position)
                    for state in [PipelineState.preparingModel, .transcribing, .refining, .inserting] {
                        let shown = size(state, style, timer, notRecording: true)
                        XCTAssertEqual(shown.height, 34)
                        XCTAssertGreaterThan(shown.width, size(state, style, timer, notRecording: false).width)
                        sizes.insert(shown.width)
                    }
                    sizes.insert(size(.transcribing, style, timer, notRecording: true, stopped: true).width)
                }
            }
        }
        XCTAssertEqual(sizes.count, 1, "\(sizes)")
    }

    /// VoiceOver hears each part once. No recording window opens here.
    @MainActor
    func testEachPartIsSpokenOnce() {
        let fixture = IsolatedContainer()
        defer { fixture.tearDown() }
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        var spoken: [String] = []
        let panel = IndicatorPanelController(pipeline: fixture.container.pipeline, style: { .none }, messagePasteboard: clipboard,
                                             announce: { text, _ in spoken.append(text) })
        panel.update(for: .transcribing)
        panel.ignoredPress(.notRecording)
        panel.update(for: .refining)
        panel.ignoredPress(.explained("Explanation"))
        XCTAssertEqual(spoken, [HUDNotRecordingLabel.text, "Explanation"])
    }
}
