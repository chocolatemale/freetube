import XCTest
import AVFoundation
import Network
@testable import FreeTube

final class PlaybackMediaLoaderTests: XCTestCase {
    func testHLSRewritePreservesSignedQueryExactly() {
        let raw = "https://rr1.googlevideo.com/videoplayback?id=abc&sig=a%2Cb&n=1"
        let rewritten = HLSResourceLoaderDelegate.rewrite(URL(string: raw)!)
        XCTAssertEqual(
            rewritten?.absoluteString,
            "freetubehls+https://rr1.googlevideo.com/videoplayback?id=abc&sig=a%2Cb&n=1"
        )
    }

    func testPrepareUsesCustomSchemeAndLoaderForHLS() {
        let url = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/expire/1/master.m3u8?sig=a%2Cb")!
        let prepared = PlaybackMediaLoader.prepare(url)
        XCTAssertTrue(prepared.asset.url.absoluteString.hasPrefix("freetubehls+https://"))
        XCTAssertTrue(prepared.asset.url.absoluteString.contains("sig=a%2Cb"))
        XCTAssertNotNil(prepared.loader)
    }

    func testPrepareLeavesLocalFilesAlone() {
        let url = URL(fileURLWithPath: "/tmp/video.mp4")
        let prepared = PlaybackMediaLoader.prepare(url)
        XCTAssertEqual(prepared.asset.url, url)
        XCTAssertNil(prepared.loader)
    }

    func testProofOfOriginIsAppendedOnceWithoutReencoding() {
        let raw = "https://rr1.googlevideo.com/videoplayback?id=abc&sig=a%2Cb"
        XCTAssertEqual(
            PlaybackMediaLoader.applyingProofOfOrigin(raw, token: "TOKEN"),
            raw + "&pot=TOKEN"
        )
        XCTAssertEqual(PlaybackMediaLoader.applyingProofOfOrigin(raw + "&pot=TOKEN", token: "OTHER"), raw + "&pot=TOKEN")
    }

    func testPlaylistRewriteStampsPotOnEveryMediaURL() {
        let playlist = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,URI="https://rr1.googlevideo.com/videoplayback?sig=a%2Cb"
        https://rr1.googlevideo.com/videoplayback?id=1&sig=a%2Cb
        """
        let rewritten = HLSResourceLoaderDelegate.rewritePlaylist(playlist, proofOfOrigin: "TOKEN")
        XCTAssertTrue(rewritten.contains("freetubehls+https://rr1.googlevideo.com/videoplayback?sig=a%2Cb&pot=TOKEN"))
        XCTAssertTrue(rewritten.contains("freetubehls+https://rr1.googlevideo.com/videoplayback?id=1&sig=a%2Cb&pot=TOKEN"))
        XCTAssertFalse(rewritten.contains("sig=a,b"))
    }

    func testMediaRequestCarriesWEBClientHeadersWithoutCookies() {
        let request = PlaybackMediaLoader.urlRequest(URL(string: "https://rr1.googlevideo.com/videoplayback")!)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), InnerTubePlayerContext.userAgent)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), InnerTubePlayerContext.origin)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Origin"), InnerTubePlayerContext.origin)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "\(InnerTubePlayerContext.origin)/")
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
    }

    func testWEBHeadersUnlockLocalHLSThatRejectsBareRequests() async throws {
        let server = HeaderGateServer(requiredUserAgent: InnerTubePlayerContext.userAgent)
        let url = try await server.start()
        defer { server.stop() }

        let bare = try await URLSession.shared.data(for: URLRequest(url: url))
        XCTAssertEqual((bare.1 as? HTTPURLResponse)?.statusCode, 403)

        let authed = try await URLSession.shared.data(for: PlaybackMediaLoader.urlRequest(url))
        XCTAssertEqual((authed.1 as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(String(data: authed.0, encoding: .utf8)?.hasPrefix("#EXTM3U") == true)
    }
}

/// Serves a one-line HLS playlist. Requests without the WEB User-Agent get 403, matching
/// googlevideo's rejection of AVPlayer's default `AppleCoreMedia` client.
private final class HeaderGateServer: @unchecked Sendable {
    private let requiredUserAgent: String
    private var listener: NWListener?

    init(requiredUserAgent: String) {
        self.requiredUserAgent = requiredUserAgent
    }

    func start() async throws -> URL {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        listener.newConnectionHandler = { [requiredUserAgent] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, _ in
                let text = String(data: data ?? Data(), encoding: .utf8) ?? ""
                let allowed = text.localizedCaseInsensitiveContains("user-agent: \(requiredUserAgent)")
                let body = allowed ? "#EXTM3U\n#EXT-X-ENDLIST\n" : "forbidden"
                let status = allowed ? "200 OK" : "403 Forbidden"
                let mime = allowed ? "application/vnd.apple.mpegurl" : "text/plain"
                let response = "HTTP/1.1 \(status)\r\nContent-Type: \(mime)\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                })
            }
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let lock = NSLock()
            var settled = false
            listener.stateUpdateHandler = { state in
                lock.lock()
                defer { lock.unlock() }
                guard !settled else { return }
                switch state {
                case .ready:
                    settled = true
                    continuation.resume()
                case .failed(let error):
                    settled = true
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: .global())
        }
        guard let port = listener.port?.rawValue,
              let url = URL(string: "http://127.0.0.1:\(port)/master.m3u8") else {
            throw URLError(.cannotConnectToHost)
        }
        return url
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }
}
