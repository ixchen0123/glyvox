#if DEBUG || STANDALONE_FIXTURE
import AppKit
import ObjectiveC

/// Keeps a fixture's windows away from the person at the Mac: each one opens past the corner of
/// the rightmost screen, where the compositor still draws it, and the process never comes to the
/// front. One transparent-to-clicks point stays on the screen, because AppKit scrolls nothing in a
/// window that is on none.
/// `GLYVOX_RENDER_OFFSCREEN=1` turns it on for `--render-window`; the scripts that compile a few
/// views on their own add this file to their sources.
@MainActor
enum OffscreenWindows {
    static func start() {
        typealias Order = @convention(c) (NSWindow, Selector, Int, Int) -> Void
        typealias Front = @convention(c) (NSWindow, Selector, AnyObject?) -> Void
        typealias FrontRegardless = @convention(c) (NSWindow, Selector) -> Void

        let order = #selector(NSWindow.order(_:relativeTo:))
        let originalOrder = unsafeBitCast(NSWindow.instanceMethod(for: order), to: Order.self)
        let orderAway: @convention(block) (NSWindow, Int, Int) -> Void = { window, place, other in
            MainActor.assumeIsolated {
                if place != NSWindow.OrderingMode.out.rawValue { moveAway(window) }
                originalOrder(window, order, place, other)
            }
        }
        replace(NSWindow.self, order, orderAway)
        for selector in [#selector(NSWindow.orderFront(_:)), #selector(NSWindow.orderBack(_:)),
                         #selector(NSWindow.makeKeyAndOrderFront(_:))] {
            let original = unsafeBitCast(NSWindow.instanceMethod(for: selector), to: Front.self)
            let away: @convention(block) (NSWindow, AnyObject?) -> Void = { window, sender in
                MainActor.assumeIsolated { moveAway(window); original(window, selector, sender) }
            }
            replace(NSWindow.self, selector, away)
        }
        let regardless = #selector(NSWindow.orderFrontRegardless)
        let originalRegardless = unsafeBitCast(NSWindow.instanceMethod(for: regardless), to: FrontRegardless.self)
        let regardlessAway: @convention(block) (NSWindow) -> Void = { window in
            MainActor.assumeIsolated { moveAway(window); originalRegardless(window, regardless) }
        }
        replace(NSWindow.self, regardless, regardlessAway)

        // AppKit otherwise pulls a titled window back onto the nearest screen.
        let unconstrained: @convention(block) (NSWindow, NSRect, NSScreen?) -> NSRect = { _, frame, _ in frame }
        replace(NSWindow.self, #selector(NSWindow.constrainFrameRect(_:to:)), unconstrained)
        let nothing: @convention(block) (AnyObject) -> Void = { _ in }
        let nothingWith: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        replace(NSApplication.self, #selector(NSApplication.activate as (NSApplication) -> () -> Void), nothing)
        replace(NSApplication.self, NSSelectorFromString("activateIgnoringOtherApps:"), nothingWith)
    }

    /// Told where AppKit would show a popover, which then stays transparent as well.
    static var onPopover: ((NSRect) -> Void)?

    static func moveAway(_ window: NSWindow) {
        if let onPopover, window.className.contains("Popover") {
            window.alphaValue = 0
            onPopover(window.frame)
        }
        window.animationBehavior = .none
        window.hasShadow = false
        window.ignoresMouseEvents = true
        guard let screen = NSScreen.screens.max(by: { $0.frame.maxX < $1.frame.maxX })?.frame else { return }
        window.setFrameOrigin(NSPoint(x: screen.maxX - 1, y: screen.minY + 1 - window.frame.height))
    }

    private static func replace(_ type: AnyClass, _ selector: Selector, _ block: Any) {
        method_setImplementation(class_getInstanceMethod(type, selector)!, imp_implementationWithBlock(block))
    }
}
#endif
