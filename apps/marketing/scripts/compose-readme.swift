// Composes the README's images from native window renders: a light and dark
// banner with the app icon, and each page render framed as a rounded window
// with a soft shadow on a transparent canvas (so it sits on GitHub's light
// and dark backgrounds), converted to grayscale like the website's renders.
// Run by apps/marketing/scripts/render-readme.sh; not meant to be run alone:
//   swift compose-readme.swift <renders-dir> <icons-dir> <output-dir>
import AppKit

let arguments = CommandLine.arguments
guard arguments.count == 4 else {
    fatalError("usage: compose-readme.swift <renders-dir> <icons-dir> <output-dir>")
}
let renders = URL(fileURLWithPath: arguments[1])
let icons = URL(fileURLWithPath: arguments[2])
let output = URL(fileURLWithPath: arguments[3])

struct Shot {
    let page: String
    /// Rendered window height to keep, in pixels; nil keeps all of it.
    let crop: Int?
    /// Fraction of the kept height that fades out at the bottom.
    let fade: CGFloat
}

// Every window is scaled to the main window's 1568-pixel (784-point) width, and
// the two windows of each README row keep the same height, so their captions line up.
let windowWidth = 1568
let shots = [
    Shot(page: "home", crop: 620, fade: 0.2),
    Shot(page: "models", crop: nil, fade: 0.2),
    Shot(page: "profiles", crop: nil, fade: 0.2),
    Shot(page: "history", crop: 1840, fade: 0.12),
    Shot(page: "configuration", crop: 1840, fade: 0.12),
    Shot(page: "meetings", crop: 1320, fade: 0.16),
    Shot(page: "media-editor", crop: 1320, fade: 0.16),
]

let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
let gray = CGColorSpaceCreateDeviceGray()

func load(_ url: URL) -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        fatalError("Missing render \(url.path)")
    }
    return image
}

func context(_ width: Int, _ height: Int) -> CGContext {
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: rgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        fatalError("Bitmap context unavailable")
    }
    context.interpolationQuality = .high
    return context
}

func write(_ image: CGImage, _ name: String) {
    let url = output.appendingPathComponent(name)
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        fatalError("Cannot write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { fatalError("Cannot write \(url.path)") }
    print("Wrote \(name) (\(image.width) x \(image.height))")
}

/// The top `height` pixels of a render scaled to `width`, in grayscale.
func grayscale(_ image: CGImage, width: Int, height: Int) -> CGImage {
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
        fatalError("Gray context unavailable")
    }
    context.interpolationQuality = .high
    let scaledHeight = CGFloat(image.height) * CGFloat(width) / CGFloat(image.width)
    context.draw(image, in: CGRect(x: 0, y: CGFloat(height) - scaledHeight,
                                   width: CGFloat(width), height: scaledHeight))
    return context.makeImage()!
}

func frame(_ shot: Shot, dark: Bool) {
    let appearance = dark ? "dark" : "light"
    let source = load(renders.appendingPathComponent("\(shot.page)-\(appearance).png"))
    let scaledHeight = source.height * windowWidth / source.width
    let height = min(shot.crop ?? scaledHeight, scaledHeight)
    let window = grayscale(source, width: windowWidth, height: height)
    let width = windowWidth
    let radius: CGFloat = 28
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)

    // The window: rounded corners, a hairline edge, and a fade at the bottom.
    let face = context(width, height)
    let shape = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                       cornerWidth: radius, cornerHeight: radius, transform: nil)
    face.addPath(shape)
    face.clip()
    face.draw(window, in: bounds)
    face.addPath(shape)
    face.setStrokeColor(dark ? CGColor(gray: 1, alpha: 0.12) : CGColor(gray: 0, alpha: 0.10))
    face.setLineWidth(2)
    face.strokePath()
    if shot.fade > 0 {
        let fadeHeight = CGFloat(height) * shot.fade
        let gradient = CGGradient(colorsSpace: rgb, colors: [
            CGColor(red: 0, green: 0, blue: 0, alpha: 0),
            CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ] as CFArray, locations: [0, 1])!
        face.resetClip()
        face.setBlendMode(.destinationIn)
        face.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0),
                                end: CGPoint(x: 0, y: fadeHeight),
                                options: [.drawsAfterEndLocation])
    }
    let faded = face.makeImage()!

    // The canvas: transparent, with room for a soft shadow cast downward.
    let margin = 72
    let canvas = context(width + margin * 2, height + margin * 2)
    canvas.setShadow(offset: CGSize(width: 0, height: -18), blur: 56,
                     color: CGColor(gray: 0, alpha: dark ? 0.55 : 0.2))
    canvas.draw(faded, in: CGRect(x: margin, y: margin, width: width, height: height))
    write(canvas.makeImage()!, "\(shot.page)-\(appearance).png")
}

/// The lettering of the website's wordmark (src/assets/wordmark.svg) without its bars,
/// which the app icon beside it already shows. Its baseline sits on `baseline` and its
/// lowercase letters are `xHeight` tall. AppKit rasterizes an SVG at its declared size,
/// so that size is set in pixels first.
func lettering(x: CGFloat, baseline: CGFloat, xHeight: CGFloat, hex: String, pixelScale: CGFloat = 1, place: (CGFloat, CGFloat, CGFloat, CGFloat) -> NSRect) {
    let source = try! String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../src/assets/wordmark.svg"), encoding: .utf8)
    let scale = xHeight / 47.2
    let w = 255.4 * scale, h = 102.1 * scale
    let sized = source.replacingOccurrences(of: "<svg ", with: "<svg width=\"\(w * pixelScale)\" height=\"\(h * pixelScale)\" ")
        .replacingOccurrences(of: "viewBox=\"0 0 ", with: "viewBox=\"97.15 0 ").replacingOccurrences(of: "\"97.15 0 352.55 ", with: "\"97.15 0 255.4 ")
        .replacingOccurrences(of: "currentColor", with: hex)
    NSImage(data: Data(sized.utf8))!.draw(in: place(x, baseline - 70.8 * scale, w, h))
}

func banner(dark: Bool) {
    let scale: CGFloat = 2
    let size = CGSize(width: 880, height: 360)
    let width = Int(size.width * scale)
    let height = Int(size.height * scale)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: width * 4, bitsPerPixel: 32),
        let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else {
        fatalError("Bitmap context unavailable")
    }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphics
    graphics.imageInterpolation = .high
    graphics.cgContext.scaleBy(x: scale, y: scale)

    // Point rectangle measured from the top, like the app's layout.
    func rect(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x, y: size.height - top - h, width: w, height: h)
    }
    func text(_ value: String, x: CGFloat, top: CGFloat, size: CGFloat,
              weight: NSFont.Weight, secondary: Bool = false) {
        let primary: CGFloat = dark ? 0.93 : 0.133
        let muted: CGFloat = dark ? 0.62 : 0.4
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(white: secondary ? muted : primary, alpha: 1),
            .kern: size >= 30 ? -0.9 : 0,
        ]
        (value as NSString).draw(in: rect(x, top, 560, size * 1.4), withAttributes: attributes)
    }

    // The window's chrome and its darker content island (Theme values).
    let chrome = NSBezierPath(roundedRect: rect(0, 0, size.width, size.height), xRadius: 24, yRadius: 24)
    NSColor(white: dark ? 0.21 : 0.95, alpha: 1).setFill()
    chrome.fill()
    let island = NSBezierPath(roundedRect: rect(10, 10, size.width - 20, size.height - 20),
                              xRadius: 16, yRadius: 16)
    NSColor(white: dark ? 0.15 : 0.90, alpha: 1).setFill()
    island.fill()
    NSColor(white: dark ? 0.3 : 0.78, alpha: 0.5).setStroke()
    island.lineWidth = 0.5
    island.stroke()

    lettering(x: 52, baseline: 70, xHeight: 13, hex: dark ? "#EDEDED" : "#222222", pixelScale: scale, place: rect)
    for (index, line) in ["Dictation for you", "and your AI agents."].enumerated() {
        text(line, x: 51, top: 104 + CGFloat(index) * 48, size: 38, weight: .semibold)
    }
    text("Hold a key, speak in any app, and clean text lands at your cursor.",
         x: 52, top: 224, size: 15, weight: .regular, secondary: true)
    text("Free and open source · On your Mac or services you choose",
         x: 52, top: 248, size: 15, weight: .regular, secondary: true)

    let iconName = dark ? "AppIconNightWave.imageset" : "AppIconCarvedWave.imageset"
    guard let icon = NSImage(contentsOf: icons.appendingPathComponent("\(iconName)/icon_1024.png")) else {
        fatalError("Missing \(iconName)")
    }
    icon.draw(in: rect(580, 50, 260, 260))
    NSGraphicsContext.restoreGraphicsState()
    write(bitmap.cgImage!, "banner-\(dark ? "dark" : "light").png")
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for dark in [false, true] {
    banner(dark: dark)
    if arguments[1] != "--banner-only" {
        for shot in shots { frame(shot, dark: dark) }
    }
}
