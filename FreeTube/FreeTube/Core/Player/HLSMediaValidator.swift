import Foundation

/// Proves an HLS master is more than a 200 menu: the first media playlist must also load.
@available(iOS 17.0, *)
nonisolated enum HLSMediaValidator: Sendable {
    static func canPlay(_ url: URL, proofOfOrigin: String? = nil) async -> Bool {
        let masterURL = PlaybackMediaLoader.applyingProofOfOrigin(url, token: proofOfOrigin)
        guard let master = try? await text(masterURL), master.hasPrefix("#EXTM3U") else { return false }
        if !master.contains("#EXT-X-STREAM-INF") { return true }
        guard let variant = firstPlaylistURL(in: master),
              let variantURL = URL(string: PlaybackMediaLoader.applyingProofOfOrigin(variant, token: proofOfOrigin)) else {
            return false
        }
        guard let body = try? await text(variantURL) else { return false }
        return body.hasPrefix("#EXTM3U")
    }

    static func firstPlaylistURL(in playlist: String) -> String? {
        for line in playlist.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("https://") || trimmed.hasPrefix("http://") { return String(trimmed) }
            if let marker = trimmed.range(of: "URI=\"") {
                let rest = trimmed[marker.upperBound...]
                if let end = rest.firstIndex(of: "\"") {
                    let value = String(rest[..<end])
                    if value.hasPrefix("http") { return value }
                }
            }
        }
        return nil
    }

    private static func text(_ url: URL) async throws -> String {
        let request = PlaybackMediaLoader.urlRequest(url)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            throw URLError(.badServerResponse)
        }
        return text
    }
}
