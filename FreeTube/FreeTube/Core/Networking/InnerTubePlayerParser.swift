import Foundation

/// Reads only ready-to-use, AVPlayer-compatible streams. Cipher-only formats need a solver.
nonisolated enum InnerTubePlayerParser: Sendable {
    struct Result: Sendable, Equatable {
        var playability: String
        var reason: String?
        var hlsURL: URL?
        var progressiveURL: URL?
        var videoID: String? = nil
    }

    static func parse(_ data: Data, videoID: String? = nil, heightCap: Int = 1080) -> Result {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let play = root["playabilityStatus"] as? [String: Any] ?? [:]
        let streaming = root["streamingData"] as? [String: Any] ?? [:]
        let actualID = (root["videoDetails"] as? [String: Any])?["videoId"] as? String
        let status = play["status"] as? String ?? "UNKNOWN"
        let matches = videoID == nil || actualID == videoID
        let playable = status == "OK" && matches
        let formats = streaming["formats"] as? [[String: Any]] ?? []
        let progressive = formats.filter { format in
            let mime = format["mimeType"] as? String ?? ""
            let height = format["height"] as? Int ?? Int.max
            // AVPlayer cannot combine an adaptive video-only URL with a separate audio URL.
            return mime.hasPrefix("video/mp4") && mime.contains("avc1")
                && mime.contains("mp4a") && height <= heightCap
        }.sorted { ($0["height"] as? Int ?? 0) > ($1["height"] as? Int ?? 0) }
            .compactMap { mediaURL($0["url"] as? String) }.first
        return Result(
            playability: status == "OK" && !matches ? "VIDEO_ID_MISMATCH" : status,
            reason: play["reason"] as? String,
            hlsURL: playable ? mediaURL(streaming["hlsManifestUrl"] as? String) : nil,
            progressiveURL: playable ? progressive : nil,
            videoID: actualID
        )
    }

    static func mediaURL(_ value: String?) -> URL? {
        guard let value, let url = URL(string: value), url.scheme == "https",
              let host = url.host?.lowercased(),
              host == "googlevideo.com" || host.hasSuffix(".googlevideo.com"),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return nil }
        return url
    }

    static func playbackError(_ result: Result, hasSession: Bool = false) -> YouTubeServiceError? {
        if result.playability == "OK", result.hlsURL != nil || result.progressiveURL != nil { return nil }
        if result.playability == "LOGIN_REQUIRED" {
            return hasSession ? .streamExtractionFailed : .notAuthenticated
        }
        return .streamExtractionFailed
    }
}
