import Foundation
import OSLog

/// Persists the YouTube cookie header string in the Keychain. Per CLAUDE.md §2 cookies must
/// never touch disk, `UserDefaults`, plist, or logs — only Keychain in-memory access at runtime.
final class CookieStore {
    static let shared = CookieStore()

    static let keychainKey = "com.leshko.freetube.cookies"

    /// Classic YouTube web names. Logged for diagnostics; login no longer waits for every
    /// one. `LOGIN_INFO` in particular is often written after the first youtube.com paint,
    /// so requiring it left people sitting on "Finishing sign-in…" after Google already
    /// emailed a successful login.
    static let requiredCookieNames: Set<String> = [
        "SAPISID",
        "__Secure-3PAPISID",
        "LOGIN_INFO",
        "SID",
        "HSID",
        "SSID",
        "APISID"
    ]

    /// InnerTube + YouTubeKit actually need a SAPISID (or `__Secure-3PAPISID`) and a SID
    /// family cookie. The rest improve account pages but must not block sign-in.
    static func hasRequiredSessionCookies(_ names: Set<String>) -> Bool {
        let hasSapi = names.contains("SAPISID") || names.contains("__Secure-3PAPISID")
        let hasSid = names.contains("SID")
            || names.contains("__Secure-3PSID")
            || names.contains("__Secure-1PSID")
        return hasSapi && hasSid
    }

    private let log = AppLog(subsystem: "com.leshko.freetube", category: "CookieStore")

    private init() {}

    func storeHeader(_ header: String) {
        do {
            try KeychainHelper.set(header, for: Self.keychainKey)
            log.info("[cookies] keychain write OK (length=\(header.count, privacy: .public))")
        } catch {
            log.error("[cookies] keychain write FAILED: \(String(describing: error), privacy: .public)")
        }
    }

    func loadHeader() -> String? {
        let header = KeychainHelper.string(for: Self.keychainKey)
        log.info("[cookies] keychain read \(header == nil ? "miss" : "hit (length=\(header!.count))", privacy: .public)")
        return header
    }

    func clear() {
        KeychainHelper.delete(Self.keychainKey)
        log.info("[cookies] keychain cleared")
    }

    /// Only cookies applicable to https://www.youtube.com/ may enter the Keychain header.
    /// A Google-only or m.youtube.com-only pair must not complete the YouTube login bounce.
    func makeHeader(from cookies: [HTTPCookie]) -> String? {
        let now = Date()
        let scoped = cookies.filter {
            [".youtube.com", "youtube.com", "www.youtube.com", ".www.youtube.com"].contains($0.domain.lowercased())
                && $0.path == "/" && !$0.value.isEmpty
                && ($0.expiresDate.map { $0 > now } ?? true)
        }
        // Prefer the cross-subdomain cookie to a host-only duplicate.
        func rank(_ cookie: HTTPCookie) -> (Int, Int) {
            let domain = cookie.domain.lowercased()
            return (domain == ".youtube.com" ? 0 : 1, domain.count)
        }
        let grouped = Dictionary(grouping: scoped, by: \.name)
        var chosen: [HTTPCookie] = []
        for (name, duplicates) in grouped {
            guard let best = duplicates.min(by: { rank($0) < rank($1) }) else { continue }
            if duplicates.count > 1 {
                let droppedDomains = duplicates
                    .filter { $0 !== best }
                    .map(\.domain)
                    .sorted()
                    .joined(separator: ",")
                log.info("[cookies] dedupe \(name, privacy: .public): chose domain=\(best.domain, privacy: .public), dropped=[\(droppedDomains, privacy: .public)]")
            }
            chosen.append(best)
        }

        let chosenNames = Set(chosen.map(\.name))
        let missingClassic = Self.requiredCookieNames.subtracting(chosenNames).sorted()
        guard Self.hasRequiredSessionCookies(chosenNames) else {
            log.notice("[cookies] makeHeader: incomplete — missing=[\(missingClassic.joined(separator: ","), privacy: .public)]")
            return nil
        }
        if !missingClassic.isEmpty {
            log.info("[cookies] makeHeader: usable without classic names=[\(missingClassic.joined(separator: ","), privacy: .public)]")
        }
        let dropped = scoped.count - chosen.count
        var pairs = chosen.map { "\($0.name)=\($0.value)" }
        // YouTubeKit's SAPISIDHASH helper only looks for `SAPISID=`. The WEB client often
        // mints `__Secure-3PAPISID` first; alias it so the in-process hash succeeds.
        if !chosenNames.contains("SAPISID"),
           let papisid = chosen.first(where: { $0.name == "__Secure-3PAPISID" }) {
            pairs.append("SAPISID=\(papisid.value)")
        }
        let header = pairs.joined(separator: "; ")

        // Sanity-check the auth-critical names so we can confirm dedup didn't accidentally drop
        // them. We log presence + the domain we kept (not the value).
        let critical = ["SAPISID", "SID", "__Secure-1PSID", "__Secure-3PSID", "LOGIN_INFO"]
        for name in critical {
            if let cookie = chosen.first(where: { $0.name == name }) {
                log.info("[cookies] kept \(name, privacy: .public) domain=\(cookie.domain, privacy: .public) length=\(cookie.value.count, privacy: .public)")
            }
        }

        log.info("[cookies] makeHeader: built — kept=\(chosen.count, privacy: .public) dropped=\(dropped, privacy: .public) duplicates, header length=\(header.count, privacy: .public)")
        return header
    }
}
