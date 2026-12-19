import AppKit
import SwiftUI
import XCTest

/// Measure the raster, since equal SwiftUI frames can still round to unequal pixel widths.
@MainActor
final class BarGeometryTests: XCTestCase {
    private func runs(_ view: some View, scale: CGFloat, flat: Bool, scheme: ColorScheme,
                      isBar: (NSColor) -> Bool) throws -> [Range<Int>] {
        let renderer = ImageRenderer(content: view
            .environment(\.displayScale, scale)
            .environment(\.usesFlatSurfaces, flat)
            .environment(\.colorScheme, scheme))
        renderer.scale = scale
        let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
        var result: [Range<Int>] = []
        var start: Int?
        for x in 0..<bitmap.pixelsWide {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            if isBar(color) {
                if start == nil { start = x }
            } else if let left = start {
                result.append(left..<x)
                start = nil
            }
        }
        return result
    }

    func testClassicWaveformPixels() throws {
        for scale: CGFloat in [1, 2] {
            for flat in [false, true] {
                let levels = (0..<22).map { $0.isMultiple(of: 2) ? Float(0.5) : 1 }
                let hud = IndicatorView(snapshot: HUDSnapshot(state: .recording, levels: levels, elapsed: 0))
                let bars = try runs(hud, scale: scale, flat: flat, scheme: .light) { $0.redComponent > 0.6 }
                XCTAssertEqual(bars.map(\.count), Array(repeating: Int(scale) * 2, count: 22))
                XCTAssertEqual(gaps(bars), Array(repeating: scale == 1 ? 1 : 3, count: 21))
            }
        }
    }

    func testSidebarMarkPixels() throws {
        for scale: CGFloat in [1, 2] {
            for flat in [false, true] {
                for scheme in [ColorScheme.dark, .light] {
                    // Alpha isolates the groove from its inner highlight. The capsule
                    // is transparent in Neumorphism and lightly tinted in Flat.
                    let bars = try runs(SidebarBrandMark(), scale: scale, flat: flat, scheme: scheme) {
                        $0.alphaComponent > 0.5
                    }
                    let label = "scale=\(scale) flat=\(flat) scheme=\(scheme) \(bars)"
                    XCTAssertEqual(bars.map(\.count), Array(repeating: Int(scale) * 3, count: 6), label)
                    XCTAssertEqual(gaps(bars), scale == 1 ? [2, 2, 2, 2, 4] : [5, 5, 5, 5, 8], label)
                }
            }
        }
    }

    private func gaps(_ bars: [Range<Int>]) -> [Int] {
        zip(bars, bars.dropFirst()).map { $1.lowerBound - $0.upperBound }
    }
}
