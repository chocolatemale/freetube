import XCTest
@testable import FreeTube

final class CaptionControlAvailabilityTests: XCTestCase {
    func testMusicHidesTheControl() {
        XCTAssertEqual(
            CaptionControlAvailability.resolve(
                isAudioOnly: true,
                hasCurrentVideo: true,
                didLoadTracks: true,
                trackCount: 2
            ),
            .audioOnly
        )
    }

    func testUnfetchedVideoIsLoading() {
        XCTAssertEqual(
            CaptionControlAvailability.resolve(
                isAudioOnly: false,
                hasCurrentVideo: true,
                didLoadTracks: false,
                trackCount: 0
            ),
            .loading
        )
    }

    func testFinishedEmptyListIsEmptyNotHidden() {
        XCTAssertEqual(
            CaptionControlAvailability.resolve(
                isAudioOnly: false,
                hasCurrentVideo: true,
                didLoadTracks: true,
                trackCount: 0
            ),
            .empty
        )
    }

    func testTracksReady() {
        XCTAssertEqual(
            CaptionControlAvailability.resolve(
                isAudioOnly: false,
                hasCurrentVideo: true,
                didLoadTracks: true,
                trackCount: 3
            ),
            .ready
        )
    }
}
