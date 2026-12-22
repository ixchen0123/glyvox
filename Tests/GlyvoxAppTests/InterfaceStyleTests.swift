import GlyvoxCore
import SwiftUI
import XCTest

final class InterfaceStyleTests: XCTestCase {
    /// A view without a window root (previews, the recording window's first frame) must
    /// draw the style a user who never chose one sees.
    func testViewsWithoutAWindowRootUseTheStandardStyle() {
        XCTAssertEqual(InterfaceStyle.standard, .flat)
        XCTAssertEqual(EnvironmentValues().usesFlatSurfaces, InterfaceStyle.standard == .flat)
    }
}
