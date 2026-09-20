import XCTest
@testable import FreeTube

final class LoginNavigationTests: XCTestCase {
    func testYouTubeHostsIncludeConsent() {
        XCTAssertTrue(LoginNavigation.isYouTubeDestination(URL(string: "https://www.youtube.com/")!))
        XCTAssertTrue(LoginNavigation.isYouTubeDestination(URL(string: "https://m.youtube.com/signin")!))
        XCTAssertTrue(LoginNavigation.isYouTubeDestination(URL(string: "https://consent.youtube.com/ml")!))
    }

    func testPostSignInGoogleLandingIsDetected() {
        XCTAssertTrue(LoginNavigation.isPostSignInGoogleURL(URL(string: "https://myaccount.google.com/")!))
        XCTAssertTrue(LoginNavigation.isPostSignInGoogleURL(URL(string: "https://accounts.google.com/RotateCookies")!))
        XCTAssertTrue(LoginNavigation.isPostSignInGoogleURL(URL(string: "https://accounts.google.com/signin/continue")!))
    }

    func testInteractiveGoogleSignInIsNotBounced() {
        XCTAssertFalse(LoginNavigation.isPostSignInGoogleURL(URL(string: "https://accounts.google.com/v3/signin/challenge/pwd")!))
        XCTAssertFalse(LoginNavigation.isPostSignInGoogleURL(URL(string: "https://accounts.google.com/ServiceLogin")!))
        XCTAssertFalse(LoginNavigation.isPostSignInGoogleURL(URL(string: "https://accounts.google.com/v3/signin/rejected")!))
    }
}
