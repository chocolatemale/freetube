import XCTest
@testable import FreeTube

final class InnerTubePlayerContextTests: XCTestCase {
    func testCurrentContextPreservesAccountRoutingAndNestedJSON() throws {
        let context = try InnerTubePlayerContext(html: Self.page)
        let request = try context.playerRequest(videoID: "SwqNq2i0CAQ", cookies: "SAPISID=test; SID=test", signatureTimestamp: 20711)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let client = try XCTUnwrap((body["context"] as? [String: Any])?["client"] as? [String: Any])
        XCTAssertEqual(client["clientName"] as? String, "WEB")
        XCTAssertEqual(client["clientVersion"] as? String, "2.20260918.00.00")
        XCTAssertEqual(client["visitorData"] as? String, "fresh-visitor")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-Visitor-Id"), "fresh-visitor")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-AuthUser"), "2")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-PageId"), "brand-page")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "SAPISID=test; SID=test")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("SAPISIDHASH ") == true)
        let playback = (body["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any]
        XCTAssertEqual(playback?["signatureTimestamp"] as? Int, 20711)
        XCTAssertEqual(context.signatureTimestamp, 20711)
        XCTAssertEqual(context.scriptURL?.path, "/s/player/test/base.js")
    }

    func testRejectsForeignScriptsAndNonWebContexts() throws {
        XCTAssertNil(try InnerTubePlayerContext(html: Self.page.replacingOccurrences(of: "/s/player/test/base.js", with: "https://evil.invalid/base.js")).scriptURL)
        XCTAssertThrowsError(try InnerTubePlayerContext(html: Self.page.replacingOccurrences(of: "\"WEB\"", with: "\"IOS\"")))
        XCTAssertThrowsError(try InnerTubePlayerContext(html: "<html>consent required</html>"))
    }

    func testMultipleConfigBlocksAndQuotedBraces() throws {
        let page = Self.page.replacingOccurrences(of: "\"STS\":20711,", with: "")
            + #"<script>ytcfg.set({"STS":20712,"note":"a } and \" quote"});</script>"#
        XCTAssertEqual(try InnerTubePlayerContext(html: page).signatureTimestamp, 20712)
    }

    func testExtractsTimestampFromCurrentScript() {
        XCTAssertEqual(InnerTubePlayerContext.signatureTimestamp(in: "x={signatureTimestamp:20713,z:1}"), 20713)
        XCTAssertEqual(InnerTubePlayerContext.signatureTimestamp(in: "x={sts:20714}"), 20714)
        XCTAssertNil(InnerTubePlayerContext.signatureTimestamp(in: "unrelated:20714"))
    }


    func testBrandAccountDataSyncRoutesAndBindsAuthorization() throws {
        let page = Self.page.replacingOccurrences(of: "\"DELEGATED_SESSION_ID\":\"brand-page\"", with: "\"DATASYNC_ID\":\"brand-page||user-id\"")
        let request = try InnerTubePlayerContext(html: page).playerRequest(videoID: "SwqNq2i0CAQ", cookies: "SAPISID=test", signatureTimestamp: 20711)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-PageId"), "brand-page")
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasSuffix("_u") == true)
    }

    nonisolated static let page = #"""
    <script>ytcfg.set({"STS":20711,"PLAYER_JS_URL":"/s/player/test/base.js",
    "SESSION_INDEX":2,"DELEGATED_SESSION_ID":"brand-page",
    "INNERTUBE_CONTEXT_CLIENT_NAME":1,
    "INNERTUBE_CONTEXT":{"client":{"clientName":"WEB","clientVersion":"2.20260918.00.00",
    "visitorData":"fresh-visitor","configInfo":{"appInstallData":"nested"}}}});</script>
    """#
}
