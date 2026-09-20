import Foundation

/// InnerTube HTTP failures never expire the Keychain session.
///
/// 401, 403, `LOGIN_REQUIRED`, and "Sign in to confirm you’re not a bot" are client,
/// bot-wall, or rate-limit answers. Treating any of them as `cookieExpired` is what
/// signed the user out after a few days and again when they tapped a video.
/// Only Sign out / Reset session wipe cookies.
enum InnerTubeHTTP: Sendable {
    static func sessionError(statusCode _: Int, body _: Data) -> YouTubeServiceError? {
        nil
    }
}
