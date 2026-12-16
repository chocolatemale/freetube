import AVFoundation
import Foundation

/// Builds AVPlayer assets and URLSession requests that keep YouTube media on the same WEB
/// client context used to obtain the signed URL. `AVURLAssetHTTPHeaderFieldsKey` only covers
/// the first playlist GET; AVPlayer then fetches variants and segments as `AppleCoreMedia`,
/// which googlevideo answers with HTTP 403. HLS therefore goes through
/// `HLSResourceLoaderDelegate`. Cookies stay off googlevideo.
@available(iOS 17.0, *)
nonisolated enum PlaybackMediaLoader: Sendable {
    static let webHeaders: [String: String] = [
        "User-Agent": InnerTubePlayerContext.userAgent,
        "Origin": InnerTubePlayerContext.origin,
        "X-Origin": InnerTubePlayerContext.origin,
        "Referer": "\(InnerTubePlayerContext.origin)/",
        "Accept-Language": "en-US,en;q=0.9"
    ]

    struct Prepared: Sendable {
        let asset: AVURLAsset
        let loader: HLSResourceLoaderDelegate?
    }

    static func isHLS(_ url: URL) -> Bool {
        if url.isFileURL { return false }
        let path = url.path.lowercased()
        if path.hasSuffix(".m3u8") || path.contains("/manifest/") { return true }
        let mime = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "mime" }?.value?.lowercased() ?? ""
        return mime.contains("mpegurl")
    }

    static func applyingProofOfOrigin(_ url: URL, token: String?) -> URL {
        guard let rewritten = URL(string: applyingProofOfOrigin(url.absoluteString, token: token)) else {
            return url
        }
        return rewritten
    }

    /// Appends `pot=` without parsing the URL, so a signed query is not re-encoded.
    static func applyingProofOfOrigin(_ urlString: String, token: String?) -> String {
        guard let token, !token.isEmpty else { return urlString }
        if urlString.contains("/pot/") || urlString.contains("?pot=") || urlString.contains("&pot=") {
            return urlString
        }
        let separator = urlString.contains("?") ? "&" : "?"
        return urlString + separator + "pot=" + token
    }

    static func prepare(_ url: URL, proofOfOrigin: String? = nil) -> Prepared {
        if url.isFileURL {
            return Prepared(asset: AVURLAsset(url: url), loader: nil)
        }
        let media = applyingProofOfOrigin(url, token: proofOfOrigin)
        if isHLS(media), let rewritten = HLSResourceLoaderDelegate.rewrite(media) {
            let loader = HLSResourceLoaderDelegate(proofOfOrigin: proofOfOrigin)
            let asset = AVURLAsset(url: rewritten)
            asset.resourceLoader.setDelegate(loader, queue: loader.queue)
            return Prepared(asset: asset, loader: loader)
        }
        let asset = AVURLAsset(url: media, options: ["AVURLAssetHTTPHeaderFieldsKey": webHeaders])
        return Prepared(asset: asset, loader: nil)
    }

    static func urlRequest(_ url: URL, proofOfOrigin: String? = nil, timeout: TimeInterval = 30) -> URLRequest {
        var request = URLRequest(
            url: applyingProofOfOrigin(url, token: proofOfOrigin),
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpShouldHandleCookies = false
        for (name, value) in webHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}
