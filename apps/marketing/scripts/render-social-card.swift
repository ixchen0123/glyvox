// Render the 1200 x 630 sharing image in each website language, using the
// existing app icon: social-card.png (English) and social-card-<code>.png.
// Uses the website's neutral chrome/island colors and its typeface, DM Sans, with
// the system's Chinese and Japanese faces. Run `pnpm install` first.
// No model output, user data, price, or distribution claim appears in the card.
// From the repository root:
// swift apps/marketing/scripts/render-social-card.swift
import AppKit

let repository = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
let publicDirectory = repository.appendingPathComponent("apps/marketing/public")
var width = 1200
var height = 630

struct Card {
    let file: String
    let lines: [String]
    let tagline: String
    let size: CGFloat
}

// Each card's words match that language's og:image:alt (src/lib/seo.ts).
let cards = [
    Card(file: "social-card.png",
         lines: ["Dictation for you", "and your AI agents."],
         tagline: "Free and open source · Local or cloud models", size: 64),
    Card(file: "social-card-zh-tw.png",
         lines: ["你用它聽寫，", "AI agent 也能用。"],
         tagline: "免費開源 · 本機或雲端模型", size: 60),
    Card(file: "social-card-zh-cn.png",
         lines: ["你用它听写，", "AI 智能体也能用。"],
         tagline: "免费开源 · 本地或云端模型", size: 60),
    Card(file: "social-card-es.png",
         lines: ["Dictado para ti", "y tus agentes de IA."],
         tagline: "Gratis y de código abierto · En tu Mac o en la nube", size: 58),
    Card(file: "social-card-ja.png",
         lines: ["あなたと AI エージェントの", "音声入力。"],
         tagline: "無料・オープンソース · ローカルまたはクラウド", size: 50),
]

guard let icon = NSImage(contentsOf: publicDirectory.appendingPathComponent("glyvox-icon.png")) else {
    fatalError("The existing app icon is required.")
}

// The website's own font file (src/layouts/Layout.astro).
let fontFile = repository.appendingPathComponent(
    "apps/marketing/node_modules/@fontsource-variable/dm-sans/files/dm-sans-latin-opsz-normal.woff2")
guard let fontData = try? Data(contentsOf: fontFile),
      let typeface = (CTFontManagerCreateFontDescriptorsFromData(fontData as CFData) as? [CTFontDescriptor])?.first else {
    fatalError("DM Sans is missing: run pnpm install.")
}

/// Each card's own Chinese or Japanese face: punctuation sits differently in each, and the
/// system would choose by this Mac's language.
var eastAsian = "PingFang TC"

func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let fallback = NSFontDescriptor(fontAttributes: [
        .family: eastAsian,
        .traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue],
    ])
    let number: CGFloat = weight == .semibold ? 600 : weight == .medium ? 500 : 400
    let axes: [NSNumber: NSNumber] = [
        0x77676874: NSNumber(value: Double(number)), // wght
        0x6f70737a: NSNumber(value: Double(min(max(size, 9), 40))), // opsz
    ]
    let descriptor = CTFontDescriptorCreateCopyWithAttributes(typeface, [
        kCTFontVariationAttribute: axes,
        kCTFontCascadeListAttribute: [fallback],
    ] as CFDictionary)
    return CTFontCreateWithFontDescriptor(descriptor, size, nil) as NSFont
}

func frame(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: CGFloat(height) - top - h, width: w, height: h)
}

func text(_ value: String, x: CGFloat, top: CGFloat, width: CGFloat,
          size: CGFloat, weight: NSFont.Weight, gray: CGFloat = 0.133) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byClipping
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font(size, weight),
        .foregroundColor: NSColor(white: gray, alpha: 1),
        .paragraphStyle: paragraph,
        .kern: size >= 50 ? -0.8 : 0,
    ]
    precondition((value as NSString).size(withAttributes: attributes).width <= width,
                 "Sharing image text exceeds the available width: \(value)")
    (value as NSString).draw(
        in: frame(x, top, width, size * 1.45),
        withAttributes: attributes
    )
}

/// The lettering of the website's wordmark (src/assets/wordmark.svg) without its bars,
/// which the app icon beside it already shows. Its baseline sits on `baseline` and its
/// lowercase letters are `xHeight` tall. AppKit rasterizes an SVG at its declared size,
/// so that size is set in pixels first.
func lettering(x: CGFloat, baseline: CGFloat, xHeight: CGFloat, hex: String, pixelScale: CGFloat = 1, place: (CGFloat, CGFloat, CGFloat, CGFloat) -> NSRect) {
    let source = try! String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../src/assets/wordmark.svg"), encoding: .utf8)
    let scale = xHeight / 47.2
    let w = 244.4 * scale, h = 102.1 * scale
    let sized = source.replacingOccurrences(of: "<svg ", with: "<svg width=\"\(w * pixelScale)\" height=\"\(h * pixelScale)\" ")
        .replacingOccurrences(of: "viewBox=\"0 0 ", with: "viewBox=\"97.15 0 ").replacingOccurrences(of: "\"97.15 0 341.55 ", with: "\"97.15 0 244.4 ")
        .replacingOccurrences(of: "currentColor", with: hex)
    NSImage(data: Data(sized.utf8))!.draw(in: place(x, baseline - 70.8 * scale, w, h))
}

// The repository preview uses GitHub's 2:1 canvas, separately from website cards.
let repositoryCard = Card(file: "github-preview.png",
    lines: cards[0].lines, tagline: "Free Mac dictation · Swift · GPL-3.0-only", size: 64)
for card in cards + [repositoryCard] {
let isRepository = card.file == repositoryCard.file
eastAsian = card.file.contains("zh-cn") ? "PingFang SC" : card.file.contains("ja") ? "Hiragino Sans" : "PingFang TC"
width = isRepository ? 1280 : 1200
height = isRepository ? 640 : 630
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: width * 4,
    bitsPerPixel: 32
), let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
else {
    fatalError("The bitmap context is required.")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = graphics
graphics.imageInterpolation = .high

NSColor(white: 0.95, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: width, height: height).fill()

let island = NSBezierPath(roundedRect: frame(18, 18, CGFloat(width - 36), CGFloat(height - 36)), xRadius: 28, yRadius: 28)
NSColor(white: 0.90, alpha: 1).setFill()
island.fill()
NSColor(white: 0.78, alpha: 0.5).setStroke()
island.lineWidth = 1
island.stroke()

lettering(x: 78, baseline: 104, xHeight: 20, hex: "#222222", place: frame)
// Two lines sit where the middle of three would, centred beside the icon.
let firstLine = 162 + CGFloat(3 - card.lines.count) * 38
for (index, line) in card.lines.enumerated() {
    text(line, x: 76, top: firstLine + CGFloat(index) * 76, width: 710,
         size: card.size, weight: .semibold)
}
text(card.tagline, x: 79, top: 430,
     width: 720, size: 25, weight: .regular, gray: 0.36)
text(isRepository ? "github.com/ixchen0123/glyvox" : "glyvox.com", x: 79, top: 527, width: 650, size: 22, weight: .medium, gray: 0.36)

icon.draw(in: frame(isRepository ? 849 : 785, 154, 340, 340))
NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode the sharing image.")
}
let folder = isRepository ? repository.appendingPathComponent("apps/marketing/readme") : publicDirectory
let output = folder.appendingPathComponent(card.file)
try png.write(to: output)
print("Wrote \(output.path) (\(width) x \(height))")
}
