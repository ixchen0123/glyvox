import AppKit
import GlyvoxCore
import SwiftUI

struct AccessibilitySteps: View {
    let access: AccessibilityAccess
    /// Setup turns this off: the panel beside System Settings shows each step where it is needed.
    var showsSteps = true

    static let besideSettings: LocalizedStringResource = "Each step appears beside System Settings."

    static func lines(_ access: AccessibilityAccess, showsSteps: Bool, page: AccessibilityPage = .current) -> [LocalizedStringResource] {
        guard access != .full else { return [] }
        return AccessibilityInstructions.introduction(access, page: page)
            + (showsSteps ? AccessibilityInstructions.steps(access, page: page) : [besideSettings])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.lines(access, showsSteps: showsSteps), id: \.key) { Text($0) }
        }
        .supportingText()
    }
}

/// The draggable tile sits between the file picker and the access instructions.
struct PermissionGuideView: View {
    @Environment(\.usesFlatSurfaces) private var flatSurfaces
    let guide: PermissionGuide

    /// Glyvox is already in the list when only some apps are allowed, so nothing to drag.
    private var drags: Bool { guide.permission == .accessibility && !guide.isGranted && !guide.isPartial }
    /// The first step sits above the tile it asks to drag.
    private var stepsBelowTile: ArraySlice<LocalizedStringResource> {
        guard !guide.isGranted, guide.permission == .accessibility else { return guide.isGranted ? [] : [caption] }
        return AccessibilityInstructions.steps(guide.isPartial ? .someApps : .none).dropFirst(drags ? 1 : 0)
    }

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
                Text(caption).supportingText()
            }
            tile
            ForEach(Array(stepsBelowTile), id: \.key) { Text($0).supportingText() }
        }
        .padding(Theme.cardPadding)
        .frame(width: PermissionGuide.panelWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background { PageSurface().clipShape(shape) }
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
            } else if guide.isPartial {
                // The step names the ⓘ beside Glyvox, not its switch.
                Image(systemName: "info.circle").font(.system(size: 18)).foregroundStyle(.secondary)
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
        case .accessibility: AccessibilityPage.current.title
        case .microphone: "Turn on Glyvox in the list"
        }
    }

    private var caption: LocalizedStringResource {
        if guide.isGranted { return "Going back to Glyvox." }
        return switch guide.permission {
        case .accessibility: AccessibilityInstructions.steps(guide.isPartial ? .someApps : .none)[0]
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
