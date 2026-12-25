#if DEBUG
import AppKit
import GlyvoxCore
import SwiftUI

/// AD-378: `--render-hud <png>` with `GLYVOX_RENDER_HUD_IGNORED_PRESS=states` draws the recording
/// window before and after an ignored press and every message about one, and `styles` draws the
/// label in each visible style. Light desktop on the left, dark on the right.
enum IgnoredPressRender {
    @MainActor
    static func render(_ choice: String, to url: URL) {
        let environment = ProcessInfo.processInfo.environment
        let isFlat = environment["GLYVOX_RENDER_INTERFACE_STYLE"] != InterfaceStyle.neumorphism.rawValue
        let levels = (0..<DictationPipeline.levelHistoryLength).map { Float(0.04 + 0.21 * abs(sin(Double($0) * 0.9))) }
        func processing(_ state: PipelineState, notRecording: Bool = true) -> HUDSnapshot {
            HUDSnapshot(state: state, levels: levels, elapsed: 7.4, notRecording: notRecording)
        }
        func message(_ state: PipelineState) -> HUDSnapshot { HUDSnapshot(state: state, levels: [], elapsed: 0) }
        let explanation = DictationPipeline.ignoredPressNotice
        let failure = FailureText.reason(URLError(.notConnectedToInternet))
        let rows: [(HUDStyle, HUDSnapshot)]
        switch choice {
        case "states":
            rows = [processing(.transcribing, notRecording: false), processing(.transcribing), processing(.inserting),
                    message(.notice(explanation, requiresAttention: true)),
                    message(.failed(failure + "\n" + explanation)),
                    message(.notice(TextInserter.copiedNotice + "\n" + explanation, requiresAttention: true)),
                    message(.notice(DictationPipeline.reviewWaitsNotice, requiresAttention: true))].map { (.classic, $0) }
        case "styles": rows = HUDStyle.visibleStyles.map { ($0, processing(.transcribing)) }
        default: preconditionFailure("GLYVOX_RENDER_HUD_IGNORED_PRESS takes states or styles, not \(choice)")
        }
        let sheet = HStack(spacing: 0) {
            ForEach([ColorScheme.light, .dark], id: \.self) { scheme in
                VStack(spacing: 16) {
                    ForEach(rows.indices, id: \.self) { index in
                        IndicatorView(snapshot: rows[index].1, style: rows[index].0)
                    }
                }
                .padding(24)
                .background(Color(white: scheme == .light ? 0.93 : 0.12))
                .environment(\.colorScheme, scheme)
            }
        }
        .environment(\.layoutDirection, DebugRender.appLayoutDirection)
        guard let image = DebugRender.hudRenderer(sheet, flat: isFlat).cgImage,
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            preconditionFailure("The ignored-press sheet could not be drawn")
        }
        do { try png.write(to: url) } catch { preconditionFailure("\(error)") }
        print("PASS: ignored press \(choice), \(image.width) x \(image.height)")
    }
}
#endif
