import GlyvoxCore
import SwiftUI

/// Observe settings inside the SwiftUI hierarchy, including independent
/// NSHostingViews that AppKit creates just once. Sheets inherit both values.
private struct WindowAppearance: ViewModifier {
    let settings: AppSettings

    func body(content: Content) -> some View {
        content.textSize(from: settings)
            .environment(\.usesFlatSurfaces, settings.effectiveInterfaceStyle == .flat)
    }
}

extension View {
    func windowAppearance(from settings: AppSettings) -> some View {
        modifier(WindowAppearance(settings: settings))
    }
}

extension AppSettings {
    var effectiveInterfaceStyle: InterfaceStyle {
        RenderMode.value("INTERFACE_STYLE").flatMap(InterfaceStyle.init(rawValue:)) ?? interfaceStyle
    }
}

/// The backdrop of the page, its sheets and its panels. Each one names it, so none is left
/// on a system color that matches neither style.
struct PageSurface: View {
    @Environment(\.usesFlatSurfaces) private var flat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        (flat ? FlatPalette(scheme).page : Theme.islandBackground)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
