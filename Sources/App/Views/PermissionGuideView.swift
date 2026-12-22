import AppKit
import SwiftUI

/// Shared by onboarding, permission help, and the panel beside System Settings.
enum AccessibilityInstructions {
    static var pane: LocalizedStringResource {
        if #available(macOS 27.3, *) { return "System & App Protection Override" }
        return "Accessibility"
    }

    static let add: LocalizedStringResource = "Turn on Glyvox. If it’s missing, click + and choose an app. Drag the Glyvox icon into the file picker and click Open."
    static let control: LocalizedStringResource = "For all apps, click “Override System Protections”. This gives Glyvox full control of your Mac. Use “Choose Apps” to limit access."
    static let allow: LocalizedStringResource = "For full access, review and allow each Glyvox request, then click “Allow System & App Protection Override”."
}

struct AccessibilitySteps: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(AccessibilityInstructions.add)
            if #available(macOS 27.3, *) {
                Text(AccessibilityInstructions.control)
                Text(AccessibilityInstructions.allow)
            }
        }
        .supportingText()
    }
}

/// The draggable tile sits between the file picker and the access instructions.
struct PermissionGuideView: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    let guide: PermissionGuide

    private var drags: Bool { guide.permission == .accessibility && !guide.isGranted }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).appFont(.heading)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button { guide.stop() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close")
                .accessibilityIdentifier("permission-guide.close")
            }
            if drags {
                Text(AccessibilityInstructions.add).supportingText()
            }
            tile
            if drags {
                if #available(macOS 27.3, *) {
                    Text(AccessibilityInstructions.control).supportingText()
                    Text(AccessibilityInstructions.allow).supportingText()
                }
            } else if !guide.isGranted {
                Text(caption).supportingText()
            }
        }
        .padding(Theme.cardPadding)
        .frame(width: PermissionGuide.panelWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background { PageSurface(fallback: Theme.islandBackground).clipShape(shape) }
        .overlay { shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1) }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { guide.contentHeight = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var tile: some View {
        let well = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 10) {
            Spacer(minLength: 0)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 44, height: 44)
            Text(verbatim: "Glyvox").appFont(.body, weight: .medium)
            Spacer(minLength: 0)
            if guide.isGranted {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(Color.accentColor)
            } else if !drags {
                switchMark
            }
        }
        // On the edge nearest System Settings, without moving the centered app.
        .overlay(alignment: guide.side == .right ? .leading : .trailing) { if drags { arrow } }
        .padding(.horizontal, 12)
        .frame(height: 54)
        .background {
            if drags { NeumorphicSurface(shape: well, inset: false, depth: 2) }
        }
        .overlay { if drags { AppDragSource(guide: guide) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(caption))
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("permission-guide.app")
        // The arrow points at System Settings, a physical direction in every language.
        .environment(\.layoutDirection, .leftToRight)
    }

    private var arrow: some View {
        Image(systemName: guide.side == .right ? "arrow.left" : guide.side == .left ? "arrow.right" : "arrow.up")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
    }

    private var switchMark: some View {
        ZStack(alignment: .trailing) {
            SoftInsetTrack(shape: Capsule())
            Capsule().fill(Color.accentColor.opacity(0.85)).padding(flatSurfaces ? 0 : 1.5)
            SoftThumb().frame(width: 18, height: 18).padding(2)
        }
        .frame(width: 38, height: 22)
        .clipShape(Capsule())
    }

    private var title: LocalizedStringResource {
        if guide.isGranted { return "Glyvox is allowed" }
        return switch guide.permission {
        case .accessibility: AccessibilityInstructions.pane
        case .microphone: "Turn on Glyvox in the list"
        }
    }

    private var caption: LocalizedStringResource {
        if guide.isGranted { return "Going back to Glyvox." }
        return switch guide.permission {
        case .accessibility: AccessibilityInstructions.add
        case .microphone: "macOS may ask to reopen Glyvox. Nothing is lost."
        }
    }
}

/// Drags this copy of the app as a file, exactly like its icon in Finder.
private struct AppDragSource: NSViewRepresentable {
    let guide: PermissionGuide

    func makeNSView(context: Context) -> DragView { DragView(guide: guide) }
    func updateNSView(_ view: DragView, context: Context) {}

    final class DragView: NSView, NSDraggingSource {
        private let guide: PermissionGuide
        private var pressed: NSPoint?

        init(guide: PermissionGuide) {
            self.guide = guide
            super.init(frame: .zero)
            setAccessibilityElement(false)
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        /// System Settings stays active, so the first click must already start the drag.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) { pressed = convert(event.locationInWindow, from: nil) }
        override func mouseUp(with event: NSEvent) { pressed = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let pressed else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - pressed.x, point.y - pressed.y) >= 3 else { return }
            self.pressed = nil
            let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
            let side: CGFloat = 44
            item.setDraggingFrame(NSRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side),
                                  contents: NSApp.applicationIconImage)
            guide.isDragging = true
            beginDraggingSession(with: [item], event: event, source: self)
        }

        /// Copy and link only: a drop can never move or delete the running app.
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link] : []
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            guide.isDragging = false
        }
    }
}
