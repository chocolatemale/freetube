import XCTest
@testable import FreeTube

final class PlayerSurfaceLayoutTests: XCTestCase {
    func testLandscapeFitsInsideAShortPhoneViewport() {
        let height = PlayerSurfaceLayout.compactHeight(
            width: 852,
            viewportHeight: 393,
            isLandscape: true
        )

        XCTAssertEqual(height, 393)
        XCTAssertLessThan(height, 852 * 9 / 16)
    }

    func testPortraitKeepsFullWidthSixteenByNine() {
        let height = PlayerSurfaceLayout.compactHeight(
            width: 393,
            viewportHeight: 852,
            isLandscape: false
        )

        XCTAssertEqual(height, 393 * 9 / 16)
    }

    func testLandscapeTimelineDoesNotUseCropOverflow() {
        XCTAssertEqual(PlayerSurfaceLayout.timelineBottomPadding(isLandscape: true), 22)
        XCTAssertEqual(PlayerSurfaceLayout.timelineBottomPadding(isLandscape: false), 8)
    }
}
