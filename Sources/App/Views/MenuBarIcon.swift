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
    static func attention(label: String) -> NSImage {
        let microphone = symbol("mic", label: label)
        let size = microphone.size
        // The same room on both sides keeps the microphone centered where it was.
        let margin: CGFloat = 3, radius: CGFloat = 3.6, gap: CGFloat = 0.9
        let image = NSImage(size: NSSize(width: size.width + margin * 2, height: size.height), flipped: false) { bounds in
            guard let context = NSGraphicsContext.current else { return false }
            func disc(_ radius: CGFloat, at center: NSPoint) {
                NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)).fill()
            }
            microphone.draw(in: NSRect(origin: NSPoint(x: margin, y: 0), size: size))
            let center = NSPoint(x: bounds.maxX - radius - 0.1, y: radius + 0.1)
            NSColor.black.setFill()
            context.compositingOperation = .clear
            disc(radius + gap, at: center)
            context.compositingOperation = .sourceOver
            disc(radius, at: center)
            context.compositingOperation = .clear
            NSBezierPath(roundedRect: NSRect(x: center.x - 0.65, y: center.y - 0.5, width: 1.3, height: 2.7), xRadius: 0.65, yRadius: 0.65).fill()
            disc(0.75, at: NSPoint(x: center.x, y: center.y - 1.8))
            context.compositingOperation = .sourceOver
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = label
        return image
    }
}
