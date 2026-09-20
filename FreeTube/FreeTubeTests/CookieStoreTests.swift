import XCTest
@testable import FreeTube

final class CookieStoreTests: XCTestCase {
    func testHeaderSucceedsWithoutLOGIN_INFOWhenSAPISIDAndSIDExist() {
        let cookies = [
            cookie("SAPISID", domain: ".youtube.com"),
            cookie("__Secure-3PAPISID", domain: ".youtube.com"),
            cookie("SID", domain: ".youtube.com"),
            cookie("HSID", domain: ".youtube.com"),
        ]

        let header = CookieStore.shared.makeHeader(from: cookies)

        XCTAssertNotNil(header)
        XCTAssertTrue(header?.contains("SAPISID=") == true)
        XCTAssertTrue(header?.contains("SID=") == true)
    }

    func testHeaderAliasesSecurePAPISIDWhenClassicSAPISIDIsMissing() {
        let cookies = [
            cookie("__Secure-3PAPISID", domain: ".youtube.com", value: "papi"),
            cookie("__Secure-3PSID", domain: ".youtube.com"),
        ]

        let header = CookieStore.shared.makeHeader(from: cookies)

        XCTAssertNotNil(header)
        XCTAssertTrue(header?.contains("SAPISID=papi") == true, "YouTubeKit still looks for SAPISID=")
    }

    func testHeaderRejectsGoogleOnlySessionWithoutSIDFamily() {
        let cookies = [
            cookie("SAPISID", domain: ".google.com"),
            cookie("NID", domain: ".google.com"),
        ]

        XCTAssertNil(CookieStore.shared.makeHeader(from: cookies))
    }

    func testUsableSessionAcceptsSecureSIDPair() {
        XCTAssertTrue(
            CookieStore.hasRequiredSessionCookies(["__Secure-3PAPISID", "__Secure-3PSID"])
        )
        XCTAssertFalse(
            CookieStore.hasRequiredSessionCookies(["LOGIN_INFO", "HSID"])
        )
    }


    func testGooglePairCannotFinishYouTubeLogin() {
        XCTAssertNil(CookieStore.shared.makeHeader(from: [cookie("SAPISID", domain: ".google.com"), cookie("SID", domain: ".google.com")]))
        XCTAssertNil(CookieStore.shared.makeHeader(from: [cookie("SAPISID", domain: ".youtube.com"), cookie("SID", domain: ".google.com")]))
    }

    func testMobileOnlyAndLookalikeDomainsCannotAuthenticateWWW() {
        for domain in ["m.youtube.com", ".notyoutube.com"] {
            XCTAssertNil(CookieStore.shared.makeHeader(from: [cookie("SAPISID", domain: domain), cookie("SID", domain: domain)]))
        }
    }

    func testEmptyOrExpiredSIDCannotFinishLogin() {
        XCTAssertNil(CookieStore.shared.makeHeader(from: [cookie("SAPISID", domain: ".youtube.com"), cookie("SID", domain: ".youtube.com", value: "")]))
        let expired = HTTPCookie(properties: [.name: "SID", .value: "expired", .domain: ".youtube.com", .path: "/", .expires: Date(timeIntervalSince1970: 1)])!
        XCTAssertNil(CookieStore.shared.makeHeader(from: [cookie("SAPISID", domain: ".youtube.com"), expired]))
    }

    func testGoogleCookiesAreNeverForwardedToYouTube() {
        let header = CookieStore.shared.makeHeader(from: [cookie("SAPISID", domain: ".youtube.com"), cookie("SID", domain: ".youtube.com"), cookie("GOOGLE_ONLY", domain: ".google.com")])
        XCTAssertNotNil(header)
        XCTAssertFalse(header?.contains("GOOGLE_ONLY=") == true)
    }

    private func cookie(_ name: String, domain: String, value: String = "x") -> HTTPCookie {
        HTTPCookie(properties: [
            .name: name,
            .value: value,
            .domain: domain,
            .path: "/",
        ])!
    }
}
