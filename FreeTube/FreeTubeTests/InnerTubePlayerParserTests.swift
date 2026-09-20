import XCTest
@testable import FreeTube

final class InnerTubePlayerParserTests: XCTestCase {
    func testBotGateIsSignInNotABrokenStream() throws {
        let result = InnerTubePlayerParser.parse(Data("""
        {
          "playabilityStatus": {
            "status": "LOGIN_REQUIRED",
            "reason": "Sign in to confirm you’re not a bot"
          }
        }
        """.utf8))

        XCTAssertEqual(result.playability, "LOGIN_REQUIRED")
        XCTAssertNil(result.hlsURL)
        guard case .notAuthenticated = InnerTubePlayerParser.playbackError(result) else {
            return XCTFail("unsigned bot-gate must ask the user to sign in")
        }
        guard case .streamExtractionFailed = InnerTubePlayerParser.playbackError(result, hasSession: true) else {
            return XCTFail("signed-in bot-gate must not look like a missing login")
        }
    }

    func testOKHLSIsPlayable() throws {
        let result = InnerTubePlayerParser.parse(Data("""
        {
          "playabilityStatus": { "status": "OK" },
          "streamingData": {
            "hlsManifestUrl": "https://manifest.googlevideo.com/master.m3u8",
            "formats": [{ "url": "https://rr1.googlevideo.com/prog.mp4", "mimeType": "video/mp4" }]
          }
        }
        """.utf8))

        XCTAssertEqual(result.hlsURL?.absoluteString, "https://manifest.googlevideo.com/master.m3u8")
        XCTAssertNil(InnerTubePlayerParser.playbackError(result))
    }

    func testErrorWithoutStreamsIsExtractionFailure() {
        let result = InnerTubePlayerParser.parse(Data("""
        { "playabilityStatus": { "status": "ERROR", "reason": "YouTube is no longer supported in this application or device." } }
        """.utf8))

        guard case .streamExtractionFailed = InnerTubePlayerParser.playbackError(result) else {
            return XCTFail("dead client without streams is extraction failure")
        }
    }
    func testBlockedResponseCannotSmuggleAPlayableURL() {
        let result = InnerTubePlayerParser.parse(Data("""
        {"playabilityStatus":{"status":"UNPLAYABLE"},
         "streamingData":{"hlsManifestUrl":"https://manifest.googlevideo.com/master.m3u8"}}
        """.utf8))
        XCTAssertNotNil(InnerTubePlayerParser.playbackError(result, hasSession: true))
    }

    func testVideoOnlyFormatIsNotAProgressivePlaybackCandidate() {
        let result = InnerTubePlayerParser.parse(Data("""
        {"playabilityStatus":{"status":"OK"},"streamingData":{"formats":[
          {"url":"https://rr1.googlevideo.com/videoplayback","mimeType":"video/mp4; codecs=\\\"avc1.42001E\\\"","height":360}
        ]}}
        """.utf8))
        XCTAssertNil(result.progressiveURL)
    }

    func testWrongVideoAndForeignMediaAreRejected() {
        let body = InnerTubePlayerServiceTests.playable
        XCTAssertNil(InnerTubePlayerParser.parse(Data(body.utf8), videoID: "aaaaaaaaaaa").hlsURL)
        XCTAssertNil(InnerTubePlayerParser.parse(Data(body.replacingOccurrences(of: "manifest.googlevideo.com", with: "googlevideo.com.evil.invalid").utf8)).hlsURL)
        XCTAssertNil(InnerTubePlayerParser.parse(Data(body.replacingOccurrences(of: "https:", with: "http:").utf8)).hlsURL)
    }

    func testProgressiveSelectionHonorsQualityAndAudio() {
        let body = #"""
        {"playabilityStatus":{"status":"OK"},"streamingData":{"formats":[
          {"url":"https://rr1.googlevideo.com/high","height":1080,"mimeType":"video/mp4; codecs=\"avc1.640028, mp4a.40.2\""},
          {"url":"https://rr1.googlevideo.com/low","height":360,"mimeType":"video/mp4; codecs=\"avc1.42001E, mp4a.40.2\""}
        ]}}
        """#
        XCTAssertEqual(InnerTubePlayerParser.parse(Data(body.utf8), heightCap: 720).progressiveURL?.path, "/low")
        XCTAssertNil(InnerTubePlayerParser.parse(Data(body.utf8), heightCap: 240).progressiveURL)
    }

    func testErrorWithoutVideoDetailsKeepsServerStatusForDiagnostics() {
        let result = InnerTubePlayerParser.parse(Data(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED"}}"#.utf8), videoID: "SwqNq2i0CAQ")
        XCTAssertEqual(result.playability, "LOGIN_REQUIRED")
        XCTAssertNil(result.hlsURL)
    }

}
