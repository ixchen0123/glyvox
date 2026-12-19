import GlyvoxCore
import SwiftUI

extension AppSettings {
    var effectiveInterfaceStyle: InterfaceStyle {
        RenderMode.value("INTERFACE_STYLE").flatMap(InterfaceStyle.init(rawValue:)) ?? interfaceStyle
    }
}

extension InterfaceStyle {
    var title: String {
        switch self {
        case .neumorphism: String(localized: "Neumorphism")
        case .flat: String(localized: "Flat")
        }
    }
}

/// Both samples show the same miniature switch in their own material,
/// regardless of which style is currently active in the rest of the window.
struct InterfaceStylePreview: View {
    let style: InterfaceStyle
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            if style == .flat { FlatPalette(scheme).page } else { Theme.islandBackground }
            SoftInsetTrack(shape: Capsule())
                .frame(width: 56, height: 28)
                .overlay(alignment: .trailing) {
                    SoftThumb().frame(width: 22, height: 22).padding(3)
                }
        }
        .environment(\.usesFlatSurfaces, style == .flat)
        .accessibilityHidden(true)
    }
}
