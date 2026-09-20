import XCTest
@testable import FreeTube

@MainActor
final class InnerTubePlayerServiceTests: XCTestCase {
    func testAuthenticatedWEBRequestUsesFreshSTSAndReturnsHLS() async throws {
        let service = InnerTubePlayerService(cookies: { "SAPISID=test; SID=test" }, transport: { request in
            if request.url?.path == "/watch" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "SAPISID=test; SID=test")
                XCTAssertFalse(request.httpShouldHandleCookies)
                return Self.response(request, InnerTubePlayerContextTests.page)
            }
            XCTAssertEqual(request.url?.path, "/youtubei/v1/player")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            let client = (body["context"] as? [String: Any])?["client"] as? [String: Any]
            XCTAssertEqual(client?["clientName"] as? String, "WEB")
            let playback = (body["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any]
            XCTAssertEqual(playback?["signatureTimestamp"] as? Int, 20711)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Goog-AuthUser"), "2")
            return Self.response(request, Self.playable)
        })
        let url = try await service.resolve(videoID: "SwqNq2i0CAQ", quality: .p1080)
        XCTAssertEqual(url.host, "manifest.googlevideo.com")
    }

    func testInitialResponseSkipsPlayerAPIButChecksVideoIdentity() async throws {
        let service = InnerTubePlayerService(cookies: { "SID=test" }, transport: { request in
            XCTAssertEqual(request.url?.path, "/watch")
            return Self.response(request, InnerTubePlayerContextTests.page + "<script>var ytInitialPlayerResponse = " + Self.playable + ";</script>")
        })
        let url = try await service.resolve(videoID: "SwqNq2i0CAQ", quality: .audioOnly)
        XCTAssertEqual(url.host, "manifest.googlevideo.com")
    }

    func testScriptFallbackGetsCurrentSTSWithoutCookies() async throws {
        let service = InnerTubePlayerService(cookies: { "SAPISID=test; SID=test" }, transport: { request in
            switch request.url?.path {
            case "/watch":
                return Self.response(request, InnerTubePlayerContextTests.page.replacingOccurrences(of: "\"STS\":20711,", with: ""))
            case "/s/player/test/base.js":
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                return Self.response(request, "x={signatureTimestamp:20715}")
            default:
                let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
                let playback = (body["playbackContext"] as? [String: Any])?["contentPlaybackContext"] as? [String: Any]
                XCTAssertEqual(playback?["signatureTimestamp"] as? Int, 20715)
                return Self.response(request, Self.playable)
            }
        })
        _ = try await service.resolve(videoID: "SwqNq2i0CAQ", quality: .p720)
    }

    func testBotWallDoesNotBecomeExpiredSession() async throws {
        let service = InnerTubePlayerService(cookies: { "SID=test" }, transport: { request in
            Self.response(request, request.url?.path == "/watch" ? InnerTubePlayerContextTests.page : #"{"playabilityStatus":{"status":"LOGIN_REQUIRED"}}"#)
        })
        do {
            _ = try await service.resolve(videoID: "SwqNq2i0CAQ", quality: .p1080)
            XCTFail("Bot-gated response must fail")
        } catch YouTubeServiceError.streamExtractionFailed { }
    }

    func testCancelledRequestDoesNotFallThroughToAnotherClient() async throws {
        let service = InnerTubePlayerService(cookies: { "SID=test" }, transport: { _ in throw URLError(.cancelled) })
        do {
            _ = try await service.resolve(videoID: "SwqNq2i0CAQ", quality: .p1080)
            XCTFail("Cancellation must escape")
        } catch is CancellationError { }
    }

    nonisolated private static func response(_ request: URLRequest, _ body: String) -> (Data, URLResponse) {
        (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }

    nonisolated static let playable = #"{"playabilityStatus":{"status":"OK"},"videoDetails":{"videoId":"SwqNq2i0CAQ"},"streamingData":{"hlsManifestUrl":"https://manifest.googlevideo.com/master.m3u8"}}"#
}
