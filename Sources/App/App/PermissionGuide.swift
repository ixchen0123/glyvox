import AppKit
import GlyvoxCore
import Observation
import SwiftUI

/// The small panel beside System Settings while the user grants a permission. For
/// Accessibility it holds Glyvox itself, ready to drag into the file picker; macOS lists
/// microphone access only by switch, so there it names the switch.
///
/// It reads only the bounds and owner of System Settings' window, which need no
/// permission, follows that window, hides behind other apps and leaves by itself once
/// macOS reports the grant. It never prompts and never operates System Settings.
@MainActor @Observable
final class PermissionGuide {
    enum Permission: String, CaseIterable {
        case accessibility, microphone

        var settingsURL: URL {
            let anchor = switch self {
            case .accessibility: "Privacy_Accessibility"
            case .microphone: "Privacy_Microphone"
            }
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
        }
    }

    /// Where the panel sits relative to System Settings, for its arrow.
    enum Side: Equatable { case right, left, inside }

    /// The system around the panel. Tests and fixtures replace it.
    struct Surroundings {
        var open: (URL) -> Void
        var settingsIsRunning: () -> Bool
        var settingsIsFrontmost: () -> Bool
        /// System Settings' window in AppKit screen coordinates.
        var settingsFrame: () -> NSRect?
        /// The usable area of the screen showing most of a window.
        var visibleFrame: (NSRect) -> NSRect?
        var primaryButtonDown: () -> Bool = { false }
    }

    private enum Phase: Equatable {
        case idle
        case waiting(since: TimeInterval)
        case guiding(since: TimeInterval)
        case granted(at: TimeInterval)
    }

    static let panelWidth: CGFloat = 232
    static let gap: CGFloat = 12
    /// How long the confirmation stays before the panel leaves.
    static let confirmationSeconds: TimeInterval = 1.4
    /// System Settings never opened, or the user left it open and moved on.
    static let openingTimeout: TimeInterval = 20
    static let guidingTimeout: TimeInterval = 600

    private(set) var permission: Permission = .accessibility
    private(set) var side: Side = .right
    private(set) var isGranted = false
    /// macOS allows Glyvox to control only some apps, which is not enough.
    private(set) var isPartial = false
    /// Where the panel belongs now; nil while it is hidden.
    private(set) var frame: NSRect?
    var isActive: Bool { phase != .idle }

    @ObservationIgnored var isDragging = false {
        didSet { nextFrameCheck = 0 }
    }
    @ObservationIgnored var contentHeight: CGFloat = 170 {
        didSet { if contentHeight != oldValue { nextFrameCheck = 0 } }
    }
    @ObservationIgnored private var nextFrameCheck: TimeInterval = 0
    @ObservationIgnored private var phase: Phase = .idle
    @ObservationIgnored private var lastCheck: TimeInterval = 0
    @ObservationIgnored private let surroundings: Surroundings
    @ObservationIgnored private let check: (Permission) -> Bool
    @ObservationIgnored private let onGranted: (Permission) -> Void
    @ObservationIgnored private let readPartial: () -> Bool
    @ObservationIgnored private let presenter: PermissionGuidePresenting?

    /// `check` reads the live permission; `onGranted` runs after the confirmation.
    init(surroundings: Surroundings = .system, presenter: PermissionGuidePresenting? = nil,
         check: @escaping (Permission) -> Bool, isPartial: @escaping () -> Bool = { false },
         onGranted: @escaping (Permission) -> Void) {
        self.surroundings = surroundings
        self.presenter = presenter
        self.check = check
        readPartial = isPartial
        self.onGranted = onGranted
    }

    func start(_ permission: Permission, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        surroundings.open(permission.settingsURL)
        stop()
        self.permission = permission
        guard !check(permission) else { return }
        isGranted = false
        isPartial = permission == .accessibility && readPartial()
        lastCheck = now
        phase = .waiting(since: now)
        presenter?.begin(self)
    }

    func stop() {
        phase = .idle
        frame = nil
        isDragging = false
        presenter?.end()
    }

    /// One step of following System Settings; the presenter calls it on a timer.
    func tick(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard phase != .idle else { return }
        if case .granted(let at) = phase {
            guard now - at >= Self.confirmationSeconds else { return place(now: now) }
            let finished = permission
            stop()
            onGranted(finished)
            return
        }
        if now - lastCheck >= 0.5 {
            lastCheck = now
            if check(permission), !isDragging {
                isGranted = true
                phase = .granted(at: now)
                nextFrameCheck = 0
                return place(now: now)
            }
            // Choosing only some apps explains itself while System Settings is still open.
            let partial = permission == .accessibility && readPartial()
            if partial != isPartial, !isDragging { isPartial = partial }
        }
        switch phase {
        case .waiting(let since):
            guard let settings = surroundings.settingsFrame() else {
                if now - since > Self.openingTimeout { stop() }
                return
            }
            phase = .guiding(since: now)
            return place(now: now, openingFrame: settings)
        case .guiding(let since):
            // Closing System Settings' window quits it: the user is done or gave up.
            if !isDragging, now - since > Self.guidingTimeout ||
                (now >= nextFrameCheck && !surroundings.settingsIsRunning()) { return stop() }
        case .idle, .granted: break
        }
        place(now: now)
    }

    private func hide() {
        nextFrameCheck = 0
        guard frame != nil else { return }
        frame = nil
        presenter?.update(self)
    }

    private func place(now: TimeInterval, openingFrame: NSRect? = nil) {
        // A drag keeps the panel in place: hiding its window would end the drag.
        if isDragging { return }
        guard surroundings.settingsIsFrontmost() else { return hide() }
        // Keep following drags and app switches at the normal cadence. Only the
        // expensive window list and screen lookup back off after a stable frame.
        guard now >= nextFrameCheck || surroundings.primaryButtonDown() else { return }
        guard let settings = openingFrame ?? surroundings.settingsFrame(),
              let visible = surroundings.visibleFrame(settings) else { return hide() }
        let placed = Self.placement(size: NSSize(width: Self.panelWidth, height: contentHeight), beside: settings, in: visible)
        guard frame != placed.frame || side != placed.side else {
            nextFrameCheck = now + 0.2
            return
        }
        nextFrameCheck = 0
        side = placed.side
        frame = placed.frame
        presenter?.update(self)
    }

    /// Beside the window, level with its middle: right, then left, and over its lower
    /// trailing corner when neither side has room.
    static func placement(size: NSSize, beside settings: NSRect, in visible: NSRect) -> (frame: NSRect, side: Side) {
        func clamped(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(value, max(low, high))) }
        let middle = clamped(settings.midY - size.height / 2, visible.minY + gap, visible.maxY - size.height - gap)
        let right = settings.maxX + gap
        if right + size.width <= visible.maxX {
            return (NSRect(x: max(right, visible.minX), y: middle, width: size.width, height: size.height), .right)
        }
        let left = settings.minX - gap - size.width
        if left >= visible.minX {
            return (NSRect(x: left, y: middle, width: size.width, height: size.height), .left)
        }
        let x = clamped(min(settings.maxX, visible.maxX) - size.width - gap, visible.minX, visible.maxX - size.width)
        let y = clamped(max(settings.minY, visible.minY) + gap, visible.minY, visible.maxY - size.height)
        return (NSRect(x: x, y: y, width: size.width, height: size.height), .inside)
    }

    /// Core Graphics measures down from the primary screen's top edge, AppKit up from its bottom.
    nonisolated static func appKitFrame(_ bounds: CGRect, primaryHeight: CGFloat) -> NSRect {
        NSRect(x: bounds.minX, y: primaryHeight - bounds.maxY, width: bounds.width, height: bounds.height)
    }
}

extension PermissionGuide.Surroundings {
    private static let settingsID = "com.apple.systempreferences"

    static var system: Self {
        Self(
            open: { NSWorkspace.shared.open($0) },
            settingsIsRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).isEmpty },
            settingsIsFrontmost: { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == settingsID },
            settingsFrame: {
                let owners = Set(NSRunningApplication.runningApplications(withBundleIdentifier: settingsID).map(\.processIdentifier))
                guard !owners.isEmpty, let primary = NSScreen.screens.first,
                      let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                        as? [[String: Any]] else { return nil }
                // Bounds, layer and owner are readable without Screen Recording; titles are
                // not, and are not needed. The main window is the largest normal one.
                return windows.compactMap { window -> CGRect? in
                    guard let owner = window[kCGWindowOwnerPID as String] as? pid_t, owners.contains(owner),
                          window[kCGWindowLayer as String] as? Int == 0,
                          let dictionary = window[kCGWindowBounds as String] as? NSDictionary,
                          let bounds = CGRect(dictionaryRepresentation: dictionary),
                          bounds.width >= 400, bounds.height >= 300 else { return nil }
                    return bounds
                }
                .max { $0.width * $0.height < $1.width * $1.height }
                .map { PermissionGuide.appKitFrame($0, primaryHeight: primary.frame.height) }
            },
            visibleFrame: { window in
                func shared(_ screen: NSScreen) -> CGFloat {
                    let overlap = screen.frame.intersection(window)
                    return overlap.isNull ? 0 : overlap.width * overlap.height
                }
                return NSScreen.screens.max { shared($0) < shared($1) }?.visibleFrame
            },
            primaryButtonDown: { NSEvent.pressedMouseButtons & 1 != 0 })
    }
}

/// Shows the guide. Separate so tests follow its decisions without a window or a timer.
@MainActor
protocol PermissionGuidePresenting: AnyObject {
    func begin(_ guide: PermissionGuide)
    func update(_ guide: PermissionGuide)
    func end()
}

@MainActor
final class PermissionGuidePanel: PermissionGuidePresenting {
    private let settings: AppSettings
    private var panel: NSPanel?
    private var timer: Timer?
    /// Looks rarely while hidden and closely while following a visible window.
    private var skipped = 0

    init(settings: AppSettings) { self.settings = settings }

    func begin(_ guide: PermissionGuide) {
        let host = NSHostingView(rootView: PermissionGuideView(guide: guide).windowAppearance(from: settings))
        host.sizingOptions = []
        let panel = GuidePanel(contentRect: NSRect(x: 0, y: 0, width: PermissionGuide.panelWidth, height: guide.contentHeight),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.contentView = host
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = settings.effectiveInterfaceStyle != .flat
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.title = String(localized: "Set Up Glyvox")
        self.panel = panel
        skipped = 0
        // Common modes keep following while a menu or a window drag is tracking.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak guide] _ in
            MainActor.assumeIsolated {
                guard let self, let guide else { return }
                self.skipped += 1
                guard self.panel?.isVisible == true || self.skipped >= 4 else { return }
                self.skipped = 0
                guide.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func update(_ guide: PermissionGuide) {
        guard let panel else { return }
        guard let frame = guide.frame else { return panel.orderOut(nil) }
        let shadow = settings.effectiveInterfaceStyle != .flat
        if panel.hasShadow != shadow { panel.hasShadow = shadow }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                panel.animator().alphaValue = 1
            }
        }
    }

    func end() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    /// Takes clicks and drags while System Settings stays the active app.
    private final class GuidePanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }
}

/// macOS ties a grant to the copy it was given to. A copy opened from the disk image,
/// or one macOS runs from a temporary location, loses it when that location goes away.
enum AppInstallLocation {
    static func isTemporary(path: String, volumeIsReadOnly: Bool) -> Bool {
        path.contains("/AppTranslocation/") || (path.hasPrefix("/Volumes/") && volumeIsReadOnly)
    }

    static let runsFromTemporaryCopy: Bool = {
        let url = Bundle.main.bundleURL
        let readOnly = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly
        return isTemporary(path: url.path, volumeIsReadOnly: readOnly ?? false)
    }()
}

#if DEBUG
extension PermissionGuide {
    /// A resting panel for renders and the accessibility audit; it opens and follows nothing.
    static func preview(_ permission: Permission, side: Side = .right, granted: Bool = false,
                        partial: Bool = false) -> PermissionGuide {
        let guide = PermissionGuide(surroundings: Surroundings(open: { _ in }, settingsIsRunning: { false }, settingsIsFrontmost: { false },
                                                               settingsFrame: { nil }, visibleFrame: { _ in nil }),
                                    check: { _ in false }, onGranted: { _ in })
        guide.permission = permission
        guide.side = side
        guide.isGranted = granted
        guide.isPartial = partial
        return guide
    }
}
#endif
