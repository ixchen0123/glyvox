import GlyvoxCore
import XCTest

/// Settings' style pickers open with one row of three that always shows the selection.
final class CollapsedChoicesTests: XCTestCase {
    func testOneRowAlwaysHoldsTheSelection() {
        let styles = HUDStyle.allCases
        XCTAssertEqual(CollapsedChoices.visible(styles, selected: .classic), [.classic, .cube, .sonic])
        XCTAssertEqual(CollapsedChoices.visible(styles, selected: .sonic), [.classic, .cube, .sonic])
        // A saved choice from a later row takes the last place.
        XCTAssertEqual(CollapsedChoices.visible(styles, selected: .silk), [.classic, .cube, .silk])
        XCTAssertEqual(CollapsedChoices.visible(styles, selected: .none), [.classic, .cube, .none])

        for style in LiveTextOptions.Style.allCases {
            let row = CollapsedChoices.visible(LiveTextOptions.Style.allCases, selected: style)
            XCTAssertEqual(row.count, 3)
            XCTAssertTrue(row.contains(style))
        }
        for reveal in LiveTextOptions.Reveal.allCases {
            let row = CollapsedChoices.visible(LiveTextOptions.Reveal.allCases, selected: reveal)
            XCTAssertEqual(row.count, 3)
            XCTAssertTrue(row.contains(reveal))
        }
    }

    func testChoosingWithinTheRowKeepsTheTilesInPlace() {
        let styles = HUDStyle.allCases
        let row = CollapsedChoices.visible(styles, selected: .silk)
        XCTAssertEqual(CollapsedChoices.visible(styles, selected: .classic, keeping: row), row)
        // A choice made elsewhere, outside the row, still becomes visible.
        XCTAssertEqual(CollapsedChoices.visible(styles, selected: .orbit, keeping: row), [.classic, .cube, .orbit])
    }

    func testShortListsAreShownWhole() {
        XCTAssertEqual(CollapsedChoices.visible([1, 2], selected: 2), [1, 2])
    }
}
