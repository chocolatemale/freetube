import XCTest
import WebKit
@testable import FreeTube

@MainActor
final class LoginCaptureCancellationTests: XCTestCase {
    func testDismissingLoginCannotCommitAReadyCookieSnapshot() async throws {
        var signedIn = false
        let coordinator = LoginCoordinator { _ in signedIn = true }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        for name in ["SAPISID", "SID"] {
            let cookie = HTTPCookie(properties: [.name: name, .value: "test-only", .domain: ".youtube.com", .path: "/"])!
            await configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        }
        coordinator.handleNavigation(to: URL(string: "https://www.youtube.com/"), in: webView)
        coordinator.cancelCapture()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(signedIn)
        XCTAssertEqual(coordinator.state, .idle)
    }
}
