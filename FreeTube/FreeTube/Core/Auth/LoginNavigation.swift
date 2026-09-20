import Foundation

/// URL heuristics for the WKWebView login bounce. Google often accepts the password (and
/// emails "new sign-in") without ever sending the `continue=` redirect to YouTube, which
/// is the only place `LOGIN_INFO` / YouTube-scoped `SAPISID` get minted.
enum LoginNavigation: Sendable {
    static func isYouTubeDestination(_ url: URL) -> Bool {
        url.host?.localizedCaseInsensitiveContains("youtube.com") == true
    }

    static func isPostSignInGoogleURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if host == "myaccount.google.com" { return true }
        guard host == "accounts.google.com" else { return false }
        let path = url.path.lowercased()
        if path.contains("signin/rejected") || path.contains("v3/signin") { return false }
        return path.contains("manageaccount")
            || path.contains("checkcookie")
            || path.contains("rotatecookies")
            || path.contains("signin/continue")
            || path.contains("serviceloginauth")
            || path.contains("/b/")
    }
}
