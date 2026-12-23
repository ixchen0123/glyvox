// THESIS: The app icon's silver capsule becomes the place where installation happens.
// OWN-WORLD: Cool silver, slate ink, the existing outlined wordmark, a violet-blue arrow.
// STORY: Welcome, drag the real app into Applications, then open the installed copy.
// FIRST VIEWPORT: A 760 × 560 canvas with bottom bleed; branding above two 112 pt icons
// at (220,270) and (540,270), inside one recessed capsule; instructions below.
// FORM: The user's two-icon DMG reference, expanded with Glyvox's established geometry.
// FINISH: unreviewed and undocumented is unfinished; this build ends with the finish
// review, the verdict, DESIGN.md, and every shipping raster carrying its provenance.
// Usage: swift scripts/render-dmg-background.swift <output-directory>
import AppKit
import SwiftUI

struct Layout: Decodable {
    let width: CGFloat
    let height: CGFloat
    let iconSize: CGFloat
    let textSize: CGFloat
    let appPosition: [CGFloat]
    let applicationsPosition: [CGFloat]
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let layout = try JSONDecoder().decode(Layout.self, from: Data(contentsOf: root.appendingPathComponent("scripts/dmg-layout.json")))
let output = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "dist/dmg-artwork", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

// AppKit rasterizes an SVG at its declared size, so declare four times the size shown before
// SwiftUI receives the image. The size comes from the file: a new wordmark must not turn blurry.
let wordmarkBox = CGSize(width: 126, height: 28)
let wordmark: NSImage = try {
    let file = root.appendingPathComponent("Sources/App/Assets.xcassets/SidebarWordmark.imageset/wordmark.svg")
    let svg = try XMLDocument(contentsOf: file)
    func length(_ name: String) -> CGFloat? {
        svg.rootElement()?.attribute(forName: name)?.stringValue.flatMap(Double.init).map { CGFloat($0) }
    }
    guard let width = length("width"), let height = length("height"), width > 0, height > 0 else {
        fatalError("\(file.path) needs a width and a height in plain numbers")
    }
    let scale = 4 * min(wordmarkBox.width / width, wordmarkBox.height / height)
    let size = CGSize(width: width * scale, height: height * scale)
    svg.rootElement()?.attribute(forName: "width")?.stringValue = "\(size.width)"
    svg.rootElement()?.attribute(forName: "height")?.stringValue = "\(size.height)"
    guard let image = NSImage(data: svg.xmlData), abs(image.size.width - size.width) < 1, abs(image.size.height - size.height) < 1 else {
        fatalError("\(file.path) could not be drawn at \(size)")
    }
    return image
}()

func color(_ hex: UInt32) -> Color {
    Color(.sRGB, red: Double((hex >> 16) & 255) / 255,
          green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255, opacity: 1)
}

struct InstallArrow: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.move(to: CGPoint(x: rect.maxX - 8, y: rect.midY - 8))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX - 8, y: rect.midY + 8))
        return path
    }
}

struct InstallerBackground: View {
    let ink = color(0x263146)
    let muted = color(0x505C73)
    let shadow = color(0x8F9BB1)

    var body: some View {
        ZStack {
            LinearGradient(colors: [color(0xF1F4F9), color(0xE6EAF1), color(0xDCE1E9)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)

            // Oversized concentric contours carry the capsule shape to the window edges.
            // These are precise brand geometry, not an illustration or generated texture.
            ForEach(0..<4) { index in
                Capsule()
                    .stroke(.white.opacity(0.48 - Double(index) * 0.08), lineWidth: 1)
                    .shadow(color: shadow.opacity(0.14), radius: 1, y: 1)
                    .frame(width: 620 + CGFloat(index) * 116, height: 228 + CGFloat(index) * 116)
                    .position(x: layout.width / 2, y: 278)
            }

            // Upper-left light, a contact shadow and a broad offset shadow match the app icon.
            Capsule()
                .fill(LinearGradient(colors: [color(0xF5F7FA), color(0xE2E7EE)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 574, height: 194)
                .shadow(color: shadow.opacity(0.28), radius: 20, x: 6, y: 16)
                .shadow(color: color(0x5F6C87).opacity(0.18), radius: 2, y: 2)
                .position(x: layout.width / 2, y: 278)

            Capsule()
                .fill(color(0xE6EAF1)
                    .shadow(.inner(color: shadow.opacity(0.40), radius: 10, x: 5, y: 7))
                    .shadow(.inner(color: .white.opacity(0.95), radius: 8, x: -5, y: -6)))
                .frame(width: 544, height: 164)
                .position(x: layout.width / 2, y: 278)

            Image(nsImage: wordmark)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(ink)
                .frame(width: wordmarkBox.width, height: wordmarkBox.height)
                .position(x: layout.width / 2, y: 51)

            Text("Welcome to Glyvox.")
                .font(.system(size: 30, weight: .medium))
                .tracking(-0.6)
                .foregroundStyle(ink)
                .position(x: layout.width / 2, y: 110)

            InstallArrow()
                .stroke(color(0x6879A5), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 54, height: 20)
                .position(x: layout.width / 2, y: layout.appPosition[1] - 6)

            Text("Drag \(Text("Glyvox").fontWeight(.semibold)) to \(Text("Applications").fontWeight(.semibold)) to install.")
                .font(.system(size: 16))
                .foregroundStyle(ink)
                .position(x: layout.width / 2, y: 414)

            Text("Then open Glyvox from Applications.")
                .font(.system(size: 13))
                .foregroundStyle(muted)
                .position(x: layout.width / 2, y: 443)
        }
        .frame(width: layout.width, height: layout.height)
        .clipped()
        .environment(\.colorScheme, .light)
    }
}

@MainActor func render() throws {
    var representations: [NSBitmapImageRep] = []
    for scale in [1, 2] {
        let renderer = ImageRenderer(content: InstallerBackground())
        renderer.scale = CGFloat(scale)
        guard let image = renderer.cgImage else { fatalError("DMG artwork rendering failed") }
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = NSSize(width: layout.width, height: layout.height)
        try rep.representation(using: .png, properties: [:])!.write(
            to: output.appendingPathComponent(scale == 1 ? "background.png" : "background@2x.png"))
        representations.append(rep)
    }
    // Finder reads the point size and chooses a native-resolution representation on Retina.
    guard let tiff = NSBitmapImageRep.representationOfImageReps(in: representations, using: .tiff,
                                                               properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw.rawValue])
    else { fatalError("Could not encode multi-resolution TIFF") }
    try tiff.write(to: output.appendingPathComponent("background.tiff"))
    try "Generated by scripts/render-dmg-background.swift from Glyvox's existing icon geometry and vector wordmark. No generated or third-party imagery.\n".write(
        to: output.appendingPathComponent("provenance.txt"), atomically: true, encoding: .utf8)
    print("Rendered DMG artwork at 1x and 2x: \(output.path)")
}

try MainActor.assumeIsolated { try render() }
