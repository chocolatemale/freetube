import XCTest
@testable import FreeTube

final class CaptionOverlayPlacementTests: XCTestCase {
    func testPortraitClearsTheTimelineWhenControlsAreVisible() {
        let padding = CaptionOverlayPlacement.bottomPadding(
            controlsVisible: true,
            timelineBottomPadding: 8
        )

        XCTAssertEqual(padding, 58)
        XCTAssertGreaterThan(padding, 44, "the old fixed inset sat on the scrubber")
    }

    func testLandscapeUsesTheSameOverflowLiftAsTheTimeline() {
        let overflowLift: CGFloat = 102
        let visible = CaptionOverlayPlacement.bottomPadding(
            controlsVisible: true,
            timelineBottomPadding: overflowLift
        )
        let hidden = CaptionOverlayPlacement.bottomPadding(
            controlsVisible: false,
            timelineBottomPadding: overflowLift
        )

        XCTAssertEqual(visible, 152)
        XCTAssertEqual(hidden, 112)
        XCTAssertGreaterThan(hidden, overflowLift, "hidden captions must stay in the visible frame")
    }
}
