import Foundation
import Combine
import WebKit
import OSLog

/// Drives the `WKWebView`-based login flow per CLAUDE.md §9.
/// - Loads `accounts.google.com`.
/// - Watches for redirects to `youtube.com` after sign-in.
/// - Reads cookies from the web view's own `websiteDataStore` (ephemeral, not `.default()`).
/// - Accepts a usable SAPISID + SID pair; does not wait for every classic name.
@available(iOS 17.0, *)
@MainActor
final class LoginCoordinator: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case loading
        case awaitingCredentials
        case verifying
        case succeeded
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    func resetState() {
        cancelCapture()
        state = .idle
    }

    /// Closing or restarting login must invalidate any suspended cookie snapshot.
    func cancelCapture() {
        captureTask?.cancel()
        captureTask = nil
        if state != .succeeded { state = .idle }
    }

    private let log = AppLog(subsystem: "com.leshko.freetube", category: "LoginCoordinator")
    private let signIn: @MainActor (String) async -> Void

    init(signIn: @escaping @MainActor (String) async -> Void = { await SessionManager.shared.signIn(with: $0) }) {
        self.signIn = signIn
        super.init()
    }
    private var captureTask: Task<Void, Never>?

    /// Start URL that tells Google "this is a YouTube sign-in" via the `service=youtube` and
    /// `continue=youtube.com/signin?...` parameters. Without these, accounts.google.com just
    /// returns to `myaccount.google.com` after successful login and never visits YouTube — so
    /// no YouTube cookies (SAPISID, LOGIN_INFO, etc.) are ever set in the WKWebView's data
    /// store, and the login flow silently captures nothing. Forcing the post-login bounce to
    /// `youtube.com` is the same trick yt-dlp / NewPipe / Invidious use for browser-based auth.
    static let startURL: URL = {
        var components = URLComponents(string: "https://accounts.google.com/ServiceLogin")!
        components.queryItems = [
            URLQueryItem(name: "service", value: "youtube"),
            URLQueryItem(name: "uilel", value: "3"),
            URLQueryItem(name: "passive", value: "true"),
            URLQueryItem(name: "continue", value: "https://www.youtube.com/signin?action_handle_signin=true&next=%2F")
        ]
        return components.url!
    }()
    static let signedInHostFragment = "youtube.com"

    /// Fallback URL to load if we detect Google sign-in completed but the redirect to YouTube
    /// didn't happen automatically (some accounts land on `myaccount.google.com` after sign-in).
    /// Loading youtube.com directly causes YouTube's edge to set its session cookies (SAPISID,
    /// LOGIN_INFO, …) for the now-authenticated Google session.
    static let youTubeLandingURL = URL(string: "https://www.youtube.com/")!

    func handleNavigation(to url: URL?, in webView: WKWebView) {
        guard let url else {
            log.debug("[login] handleNavigation called with nil url")
            return
        }
        log.info("[login] nav → host=\(url.host ?? "?", privacy: .public) path=\(url.path, privacy: .public)")
        if LoginNavigation.isYouTubeDestination(url) {
            log.info("[login] reached youtube.com — entering verifying state, will read cookies")
            state = .verifying
            startCookieCapture(from: webView)
            return
        }
        if LoginNavigation.isPostSignInGoogleURL(url) {
            log.info("[login] detected post-sign-in Google URL — bouncing to youtube.com to mint YT cookies")
            webView.load(URLRequest(url: Self.youTubeLandingURL))
        }
    }

    private func startCookieCapture(from webView: WKWebView) {
        captureTask?.cancel()
        captureTask = Task { await captureCookies(from: webView) }
    }

    private func captureCookies(from webView: WKWebView) async {
        // Cookies are written to the store asynchronously after navigation commits. Google can
        // also email "signed in" before YouTube has minted SAPISID. Poll for a few seconds
        // instead of requiring another full navigation — YouTube is a SPA after first paint.
        let deadline = Date().addingTimeInterval(8)
        var attempt = 0
        while !Task.isCancelled {
            attempt += 1
            let header = await snapshotHeader(from: webView, attempt: attempt)
            guard !Task.isCancelled else { return }
            if let header {
                log.info("[login] required cookies present, signing in (header length=\(header.count, privacy: .public))")
                await signIn(header)
                state = .succeeded
                log.info("[login] sign-in succeeded — state=.succeeded")
                return
            }
            if Date() >= deadline { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !Task.isCancelled else { return }
        log.notice("[login] still incomplete after polling — dropping overlay, will retry on the next YouTube navigation")
        state = .awaitingCredentials
    }

    private func snapshotHeader(from webView: WKWebView, attempt: Int) async -> String? {
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let ytCookies = cookies.filter { $0.domain.hasSuffix("youtube.com") || $0.domain.hasSuffix(".google.com") }
        let presentNames = Set(ytCookies.map(\.name))
        let missing = CookieStore.requiredCookieNames.subtracting(presentNames).sorted().joined(separator: ",")

        // Count duplicates so we can confirm the dedup logic in CookieStore is actually firing.
        let byName = Dictionary(grouping: ytCookies, by: \.name)
        let duplicateNames = byName.filter { $0.value.count > 1 }
        let duplicateSummary = duplicateNames
            .map { "\($0.key)×\($0.value.count)" }
            .sorted()
            .joined(separator: ",")
        let domainSet = Set(ytCookies.map(\.domain)).sorted().joined(separator: ",")

        log.info("[login] captureCookies attempt=\(attempt, privacy: .public): total=\(cookies.count, privacy: .public) ytScoped=\(ytCookies.count, privacy: .public) presentRequired=\(CookieStore.requiredCookieNames.intersection(presentNames).count, privacy: .public)/\(CookieStore.requiredCookieNames.count, privacy: .public) missing=[\(missing, privacy: .public)] uniqueNames=\(byName.count, privacy: .public)")
        log.info("[login] captureCookies domains: [\(domainSet, privacy: .public)]")
        if !duplicateNames.isEmpty {
            log.info("[login] captureCookies duplicates (will be deduped): [\(duplicateSummary, privacy: .public)]")
        } else {
            log.info("[login] captureCookies: no duplicate names — single-domain capture")
        }

        // Full per-cookie dump — name, domain, path, secure/httpOnly flags, value length.
        // **Cookie values are never logged** (CLAUDE.md §5: cookies are sensitive, value bytes
        // must not touch logs). The length is safe and helps us tell empty / placeholder
        // cookies from real session ones.
        let sorted = cookies.sorted { ($0.domain, $0.name) < ($1.domain, $1.name) }
        if attempt == 1 || attempt % 4 == 0 {
            log.info("[login] === full cookie inventory (\(sorted.count, privacy: .public)) ===")
            for c in sorted {
                let flags: [String] = [
                    c.isSecure ? "secure" : nil,
                    c.isHTTPOnly ? "httpOnly" : nil,
                    c.isSessionOnly ? "session" : nil
                ].compactMap { $0 }
                let flagText = flags.isEmpty ? "" : " flags=[\(flags.joined(separator: ","))]"
                let scope = c.domain.hasSuffix("youtube.com")
                    ? "[yt]"
                    : (c.domain.hasSuffix("google.com") ? "[g]" : "[other]")
                log.info("[login] cookie \(scope, privacy: .public) name=\(c.name, privacy: .public) domain=\(c.domain, privacy: .public) path=\(c.path, privacy: .public) valueLen=\(c.value.count, privacy: .public)\(flagText, privacy: .public)")
            }
            log.info("[login] === end cookie inventory ===")
        }

        return CookieStore.shared.makeHeader(from: cookies)
    }

    /// Wipe WKWebView data store at sign-out time (called from `AccountViewModel.signOut`).
    static func clearWebData() async {
        let types: Set<String> = [
            WKWebsiteDataTypeCookies,
            WKWebsiteDataTypeLocalStorage,
            WKWebsiteDataTypeSessionStorage,
            WKWebsiteDataTypeIndexedDBDatabases,
            WKWebsiteDataTypeWebSQLDatabases
        ]
        await WKWebsiteDataStore.default()
            .removeData(ofTypes: types, modifiedSince: .distantPast)
    }
}
