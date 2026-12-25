#if DEBUG
import GlyvoxCore
import SwiftUI

/// AD-384: `--render-hud <png>` with `GLYVOX_RENDER_HUD_CANCEL=states` draws what the recording
/// window says about Esc, alone and beside the timer and the countdown, and `styles` draws the hint
/// and the end in each visible style.
enum CancelKeyRender {
    @MainActor
    static func render(_ choice: String, to url: URL) {
        func recording(_ elapsed: TimeInterval = 7.4, remaining: Int? = nil, badge: String? = HUDCancelText.hint, isDiscarded: Bool = false) -> HUDSnapshot {
            HUDSnapshot(state: .recording, levels: IgnoredPressRender.levels, elapsed: elapsed,
                        countdown: remaining.map { .init(remaining: $0, lead: 30) }, badge: badge, isDiscarded: isDiscarded)
        }
        let left = HUDTimerOptions(isEnabled: true, position: .left), right = HUDTimerOptions(isEnabled: true, position: .right)
        switch choice {
        case "states":
            IgnoredPressRender.draw([
                (.classic, HUDTimerOptions(), recording(badge: nil)), (.classic, HUDTimerOptions(), recording()),
                (.classic, left, recording()), (.classic, right, recording()),
                (.classic, HUDTimerOptions(), recording(576, remaining: 24)), (.classic, HUDTimerOptions(), recording(593, remaining: 7)),
                (.classic, HUDTimerOptions(), recording(isDiscarded: true)), (.classic, left, recording(isDiscarded: true)),
                (.classic, HUDTimerOptions(), HUDSnapshot(state: .transcribing, levels: IgnoredPressRender.levels, elapsed: 7.4, isDiscarded: true)),
            ], to: url)
        case "styles":
            IgnoredPressRender.draw(HUDStyle.visibleStyles.flatMap { style in
                [(style, HUDTimerOptions(), recording()), (style, HUDTimerOptions(), recording(isDiscarded: true))]
            }, to: url)
        default: preconditionFailure("GLYVOX_RENDER_HUD_CANCEL takes states or styles, not \(choice)")
        }
    }
}
#endif
