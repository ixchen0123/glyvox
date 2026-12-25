import AppKit

/// Draws the menu-bar icon. Every image is a template, so the menu bar gives it its own
/// light, dark and highlighted color, and carries VoiceOver's name itself: `MenuBarExtra`
/// passes on an image's description but not a SwiftUI accessibility label.
enum MenuBarIcon {
    static func symbol(_ name: String, label: String) -> NSImage {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: label) ?? NSImage()
        image.isTemplate = true
        return image
    }

    /// The idle microphone at its usual size with an exclamation badge at the lower
    /// right: something needs attention before dictation works (AD-276).
    static func attention(label: String) -> NSImage { badged(label: label, radius: 3.5, exclamation: true) }

    /// The same microphone with a small plain dot: a newer version is waiting (AD-362).
    static func update(label: String) -> NSImage { badged(label: label, radius: 2.5, exclamation: false) }

    private static func badged(label: String, radius: CGFloat, exclamation: Bool) -> NSImage {
        let microphone = symbol("mic", label: label)
        let size = microphone.size
        // Room at the right and below leaves enough of the microphone's right arm above the
        // badge to read as an arm; the whole icon stays within 20 points.
        let origin = NSPoint(x: 2, y: 1), trailing: CGFloat = 4, gap: CGFloat = 1
        let image = NSImage(size: NSSize(width: origin.x + size.width + trailing, height: size.height + origin.y * 2), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current else { return false }
            func disc(_ radius: CGFloat, at center: NSPoint) {
                NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
            }
            microphone.draw(in: NSRect(origin: origin, size: size))
            let center = NSPoint(x: bounds.maxX - radius, y: radius)
            NSColor.black.setFill()
            context.compositingOperation = .clear
            disc(radius + gap, at: center)
            context.compositingOperation = .sourceOver
            disc(radius, at: center)
            guard exclamation else { return true }
            context.compositingOperation = .clear
            // Whole points, so the mark stays sharp on a display that is not Retina.
            NSRect(x: center.x - 0.5, y: center.y - 0.5, width: 1, height: 3).fill()
            NSRect(x: center.x - 0.5, y: center.y - 2.5, width: 1, height: 1).fill()
            context.compositingOperation = .sourceOver
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
