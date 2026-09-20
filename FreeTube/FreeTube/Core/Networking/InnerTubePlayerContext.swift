import Foundation
import CryptoKit

/// A single watch-page snapshot. Never cached or persisted: visitor/account routing belongs to
/// the cookies used for that page, and the player STS must match its currently deployed script.
nonisolated struct InnerTubePlayerContext: @unchecked Sendable {
    static let origin = "https://www.youtube.com"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Safari/605.1.15"

    private let config: [String: Any]
    private let context: [String: Any]
    let initialPlayer: Data?

    init(html: String) throws {
        var config: [String: Any] = [:]
        for object in Self.objects(in: html, after: #"ytcfg\.set\s*\(\s*"#) {
            config.merge(object) { _, new in new }
        }
        guard let context = config["INNERTUBE_CONTEXT"] as? [String: Any],
              let client = context["client"] as? [String: Any],
              client["clientName"] as? String == "WEB",
              let version = client["clientVersion"] as? String, !version.isEmpty else {
            throw YouTubeServiceError.streamExtractionFailed
        }
        self.config = config
        self.context = context
        self.initialPlayer = Self.objects(in: html, after: #"(?:var\s+ytInitialPlayerResponse|window\["ytInitialPlayerResponse"\]|ytInitialPlayerResponse)\s*=\s*"#)
            .first.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    }

    var signatureTimestamp: Int? {
        guard let value = config["STS"] as? Int, value > 0 else { return nil }
        return value
    }

    var scriptURL: URL? {
        guard let value = config["PLAYER_JS_URL"] as? String,
              let base = URL(string: Self.origin),
              let url = URL(string: value, relativeTo: base)?.absoluteURL,
              url.scheme == "https", url.host == "www.youtube.com",
              url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              url.path.hasPrefix("/s/player/"), url.path.hasSuffix(".js") else { return nil }
        return url
    }

    static func signatureTimestamp(in script: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(?:signatureTimestamp|sts)\s*:\s*([0-9]{5})"#),
              let match = regex.firstMatch(in: script, range: NSRange(script.startIndex..., in: script)),
              let range = Range(match.range(at: 1), in: script) else { return nil }
        return Int(script[range])
    }

    func playerRequest(videoID: String, cookies: String, signatureTimestamp: Int) throws -> URLRequest {
        guard let url = URL(string: "\(Self.origin)/youtubei/v1/player?prettyPrint=false"),
              var client = context["client"] as? [String: Any], signatureTimestamp > 0 else {
            throw YouTubeServiceError.streamExtractionFailed
        }
        client["userAgent"] = Self.userAgent
        var updatedContext = context
        updatedContext["client"] = client
        let body: [String: Any] = [
            "context": updatedContext,
            "videoId": videoID,
            "contentCheckOk": true,
            "racyCheckOk": true,
            "playbackContext": ["contentPlaybackContext": [
                "signatureTimestamp": signatureTimestamp,
                "html5Preference": "HTML5_PREF_WANTS"
            ]]
        ]
        var request = Self.pageRequest(url: url, cookies: cookies)
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.origin, forHTTPHeaderField: "Origin")
        request.setValue(Self.origin, forHTTPHeaderField: "X-Origin")
        request.setValue("\(Self.origin)/watch?v=\(videoID)", forHTTPHeaderField: "Referer")
        request.setValue("1", forHTTPHeaderField: "X-Youtube-Client-Name")
        request.setValue(client["clientVersion"] as? String, forHTTPHeaderField: "X-Youtube-Client-Version")
        request.setValue(client["visitorData"] as? String, forHTTPHeaderField: "X-Goog-Visitor-Id")
        if !cookies.isEmpty {
            let index = (config["SESSION_INDEX"] as? String) ?? (config["SESSION_INDEX"] as? Int).map(String.init) ?? "0"
            request.setValue(index, forHTTPHeaderField: "X-Goog-AuthUser")
            let sync = (config["DATASYNC_ID"] as? String)?.components(separatedBy: "||") ?? []
            let secondary = sync.count == 2 && !sync[1].isEmpty
            let delegated = config["DELEGATED_SESSION_ID"] as? String ?? (secondary ? sync[0] : nil)
            let userSession = config["USER_SESSION_ID"] as? String ?? (secondary ? sync[1] : sync.first)
            request.setValue(delegated, forHTTPHeaderField: "X-Goog-PageId")
            request.setValue(Self.authorization(cookies: cookies, userSession: userSession), forHTTPHeaderField: "Authorization")
            if config["LOGGED_IN"] as? Bool == true {
                request.setValue("true", forHTTPHeaderField: "X-Youtube-Bootstrap-Logged-In")
            }
        }
        return request
    }

    static func pageRequest(url: URL, cookies: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if !cookies.isEmpty { request.setValue(cookies, forHTTPHeaderField: "Cookie") }
        return request
    }

    private static func authorization(cookies: String, userSession: String?) -> String? {
        let pairs = cookies.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        func value(_ name: String) -> String? {
            pairs.first(where: { $0.hasPrefix("\(name)=") }).map { String($0.dropFirst(name.count + 1)) }
        }
        guard let sapisid = value("SAPISID") ?? value("__Secure-3PAPISID"), !sapisid.isEmpty else { return nil }
        let timestamp = Int(Date().timeIntervalSince1970)
        // Modern WEB accepts the origin-bound first/third-party variants as well.
        return [("SAPISIDHASH", sapisid), ("SAPISID1PHASH", value("__Secure-1PAPISID")),
                ("SAPISID3PHASH", value("__Secure-3PAPISID"))].compactMap { scheme, secret in
            guard let secret, !secret.isEmpty else { return nil }
            let boundUser = userSession.flatMap { $0.isEmpty ? nil : $0 }
            let input = [boundUser, String(timestamp), secret, Self.origin].compactMap { $0 }.joined(separator: " ")
            let hash = Insecure.SHA1.hash(data: Data(input.utf8))
                .map { String(format: "%02x", $0) }.joined()
            return "\(scheme) \(timestamp)_\(hash)\(boundUser == nil ? "" : "_u")"
        }.joined(separator: " ")
    }

    /// Balanced JSON extraction handles nested objects and escaped quotes/braces in strings.
    /// A non-greedy regex alone truncates ytcfg at the first nested closing brace.
    private static func objects(in text: String, after pattern: String) -> [[String: Any]] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text), range.upperBound < text.endIndex,
                  text[range.upperBound] == "{" else { return nil }
            let start = range.upperBound
            var depth = 0, quoted = false, escaped = false
            for index in text[start...].indices {
                let char = text[index]
                if quoted {
                    if escaped { escaped = false }
                    else if char == "\\" { escaped = true }
                    else if char == "\"" { quoted = false }
                } else if char == "\"" { quoted = true }
                else if char == "{" { depth += 1 }
                else if char == "}" {
                    depth -= 1
                    if depth == 0 {
                        return (try? JSONSerialization.jsonObject(with: Data(text[start...index].utf8))) as? [String: Any]
                    }
                }
            }
            return nil
        }
    }
}
