import GlyvoxCore
import SwiftUI
import XCTest

@MainActor
final class PreviewVisibilityTests: XCTestCase {
    func testScrollingTilesStopAndResumeIndependently() {
        var first = PreviewVisibility(isVisible: false)
        var second = PreviewVisibility(isVisible: false)
        func runs(_ tile: PreviewVisibility) -> Bool {
            tile.allowsMotion(scene: .active, reduceMotion: false, rendering: false)
        }
        XCTAssertFalse(runs(first))
        first.isVisible = true
        XCTAssertTrue(runs(first))
        XCTAssertFalse(runs(second))
        second.isVisible = true
        first.isVisible = false
        XCTAssertFalse(runs(first))
        XCTAssertTrue(runs(second))
        first.isVisible = true
        XCTAssertTrue(runs(first))
    }

    func testReturningToViewportStillHonorsOtherPauseReasons() {
        var tile = PreviewVisibility(isVisible: false)
        tile.isVisible = true
        XCTAssertFalse(tile.allowsMotion(scene: .inactive, reduceMotion: false, rendering: false))
        XCTAssertFalse(tile.allowsMotion(scene: .background, reduceMotion: false, rendering: false))
        XCTAssertFalse(tile.allowsMotion(scene: .active, reduceMotion: true, rendering: false))
        XCTAssertFalse(tile.allowsMotion(scene: .active, reduceMotion: false, rendering: true))
        XCTAssertFalse(tile.allowsMotion(scene: .active, reduceMotion: false, rendering: false, frozenTime: 0))
    }

    func testStandalonePreviewsDoNotWaitForScrollEvents() {
        let hud = HUDPreview(style: .cube, reduceMotionOverride: false, renderModeOverride: false)
        let text = LiveTextRevealPreview(options: LiveTextOptions())
        for tile in [hud.visibility, text.visibility] {
            XCTAssertTrue(tile.allowsMotion(scene: .active, reduceMotion: false, rendering: false))
        }
    }
}
