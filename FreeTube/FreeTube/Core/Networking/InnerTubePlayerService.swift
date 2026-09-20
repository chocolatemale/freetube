import Foundation
import OSLog

protocol InnerTubePlayerServicing: Sendable {
    func resolve(videoID: String, quality: VideoQuality) async throws -> URL
}

/// Cookie authentication is supported by WEB, not IOS. Load a Safari watch-page snapshot and
/// replay its real WEB context/STS instead of attaching browser cookies to native clients.
/// All requests use one cookie snapshot; nothing writes cookies, HTML or stream URLs to disk.
nonisolated final class InnerTubePlayerService: InnerTubePlayerServicing, @unchecked Sendable {
    @MainActor static let shared = InnerTubePlayerService()
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let cookies: @Sendable () -> String
    private let transport: Transport
    @MainActor private let log = AppLog(subsystem: "com.leshko.freetube", category: "InnerTubePlayer")

    @MainActor init(
        cookies: @escaping @Sendable () -> String = { YouTubeKitClient.shared.cookies },
        transport: Transport? = nil
    ) {
        self.cookies = cookies
        if let transport {
            self.transport = transport
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieStorage = nil
            config.httpCookieAcceptPolicy = .never
            config.urlCache = nil
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 30
            let session = URLSession(configuration: config, delegate: PlayerRedirectPolicy(), delegateQueue: nil)
            self.transport = { try await session.data(for: $0) }
        }
    }

    @MainActor func resolve(videoID: String, quality: VideoQuality) async throws -> URL {
        guard videoID.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil,
              let watchURL = URL(string: "\(InnerTubePlayerContext.origin)/watch?v=\(videoID)&hl=en") else {
            throw YouTubeServiceError.streamExtractionFailed
        }
        let snapshot = cookies()
        // An unsigned bot wall must not be turned into a request to sign out or erase cookies.
        // The anonymous extractor and yt-dlp remain independent fallback strategies.
        guard !snapshot.isEmpty else { throw YouTubeServiceError.streamExtractionFailed }
        try Task.checkCancellation()
        let page = try await fetch(InnerTubePlayerContext.pageRequest(url: watchURL, cookies: snapshot), stage: "watch")
        guard let html = String(data: page, encoding: .utf8) else { throw YouTubeServiceError.streamExtractionFailed }
        let context = try InnerTubePlayerContext(html: html)
        if let initial = context.initialPlayer {
            let parsed = InnerTubePlayerParser.parse(initial, videoID: videoID, heightCap: quality.heightCap ?? 1080)
            if let url = candidate(parsed, quality: quality) {
                log.info("[player] WEB watch \(videoID, privacy: .public) → stream")
                return url
            }
        }
        var sts = context.signatureTimestamp
        if sts == nil, let scriptURL = context.scriptURL {
            // Player scripts are public; do not send account cookies to asset requests.
            let script = try await fetch(InnerTubePlayerContext.pageRequest(url: scriptURL, cookies: ""), stage: "script")
            sts = String(data: script, encoding: .utf8).flatMap(InnerTubePlayerContext.signatureTimestamp(in:))
        }
        guard let sts else {
            log.notice("[player] WEB missing current player STS")
            throw YouTubeServiceError.streamExtractionFailed
        }
        let request = try context.playerRequest(videoID: videoID, cookies: snapshot, signatureTimestamp: sts)
        let data = try await fetch(request, stage: "player")
        let parsed = InnerTubePlayerParser.parse(data, videoID: videoID, heightCap: quality.heightCap ?? 1080)
        if let url = candidate(parsed, quality: quality) {
            log.info("[player] WEB \(videoID, privacy: .public) → stream sts=\(sts, privacy: .public)")
            return url
        }
        // Only classify fixed, non-sensitive signals. Server text can contain URLs/user details.
        let reload = parsed.reason?.localizedCaseInsensitiveContains("reload") == true
        log.notice("[player] WEB \(videoID, privacy: .public) rejected status=\(parsed.playability, privacy: .public) reload=\(reload, privacy: .public) sts=\(sts, privacy: .public)")
        throw YouTubeServiceError.streamExtractionFailed
    }

    private func candidate(_ parsed: InnerTubePlayerParser.Result, quality: VideoQuality) -> URL? {
        guard parsed.playability == "OK" else { return nil }
        return parsed.hlsURL ?? (quality == .audioOnly ? nil : parsed.progressiveURL)
    }

    @MainActor private func fetch(_ request: URLRequest, stage: String) async throws -> Data {
        try Task.checkCancellation()
        do {
            let (data, response) = try await transport(request)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else { throw YouTubeServiceError.streamExtractionFailed }
            guard (200..<300).contains(http.statusCode) else {
                log.notice("[player] WEB \(stage, privacy: .public) HTTP \(http.statusCode, privacy: .public)")
                if http.statusCode == 429 { throw YouTubeServiceError.rateLimited }
                throw YouTubeServiceError.streamExtractionFailed
            }
            return data
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }
}

/// Never forward a manually supplied Cookie header through a redirect (including consent/login).
nonisolated private final class PlayerRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
