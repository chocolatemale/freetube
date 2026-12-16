import Foundation
import UIKit
import WebKit
import OSLog

/// Loads a public YouTube watch page and keeps the HLS URL its own player just minted.
///
/// A watch link is HTML, not a media file. Logged-out playback still works in a browser
/// because that page's player calls `/player` and attaches `poToken`. Raw InnerTube and a
/// revoked Keychain session do not. This extractor sends no account cookies: injecting a
/// logged-out session makes YouTube bot-wall a page that would have played anonymously.
///
/// The web view stays off-screen, uses an ephemeral store, and never copies cookies onto
/// `HTTPCookieStorage.shared` or sends them to googlevideo. It must not play media: YouTube
/// prerolls and the watch player present a system video window that escapes an off-screen
/// frame. Only the `/player` response is used.
@available(iOS 17.0, *)
@MainActor
final class YouTubeWebViewHLSExtractor: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    static let shared = YouTubeWebViewHLSExtractor()

    struct Extraction: Sendable {
        let url: URL
        let proofOfOrigin: String
    }

    private let log = AppLog(subsystem: "com.leshko.freetube", category: "WebViewHLS")
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Extraction?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var generation = 0
    private var expectedVideoID: String?
    private var mediaSilencer: Task<Void, Never>?

    func extract(videoID: String, timeout: TimeInterval = 25) async -> Extraction? {
        guard videoID.range(of: #"^[A-Za-z0-9_-]{11}$"#, options: .regularExpression) != nil else {
            return nil
        }
        finish(nil)
        generation &+= 1
        let token = generation
        expectedVideoID = videoID
        log.notice("public extract start \(videoID, privacy: .public)")
        return await withCheckedContinuation { (cont: CheckedContinuation<Extraction?, Never>) in
            continuation = cont
            Task { @MainActor in
                await self.start(videoID: videoID, generation: token, timeout: timeout)
            }
        }
    }

    func cancel() {
        finish(nil)
    }

    private func start(videoID: String, generation: Int, timeout: TimeInterval) async {
        guard let page = URL(string: "\(InnerTubePlayerContext.origin)/watch?v=\(videoID)&hl=en") else {
            finish(nil)
            return
        }
        for _ in 0..<20 where keyWindow() == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let webView = preparedWebView()
        attach(webView)
        await seedConsent(on: webView.configuration.websiteDataStore.httpCookieStore)
        var request = URLRequest(url: page, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        webView.load(request)
        startSilencing(webView, generation: generation)
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, self.generation == generation else { return }
            self.log.notice("public extract timeout \(videoID, privacy: .public)")
            self.finish(nil)
        }
    }

    private func preparedWebView() -> WKWebView {
        if let webView { return webView }
        let controller = WKUserContentController()
        controller.add(self, contentWorld: .page, name: "hlsExtractor")
        controller.addUserScript(WKUserScript(
            source: Self.interceptorJS,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false,
            in: .page
        ))
        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = false
        config.allowsAirPlayForMediaPlayback = false
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: CGRect(x: -2400, y: 0, width: 390, height: 220), configuration: config)
        webView.customUserAgent = InnerTubePlayerContext.userAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = true
        webView.backgroundColor = .black
        webView.alpha = 1
        webView.isUserInteractionEnabled = false
        self.webView = webView
        return webView
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows)
                .first
    }

    private func attach(_ webView: WKWebView) {
        guard let window = keyWindow() else {
            log.notice("public extract has no window")
            return
        }
        webView.frame = CGRect(x: -2400, y: 0, width: 390, height: 220)
        if webView.superview == nil {
            window.addSubview(webView)
        }
    }

    private func seedConsent(on store: WKHTTPCookieStore) async {
        guard let consent = HTTPCookie(properties: [
            .name: "SOCS",
            .value: "CAI",
            .domain: ".youtube.com",
            .path: "/",
            .secure: "TRUE"
        ]) else { return }
        await store.setCookie(consent)
    }

    private func startSilencing(_ webView: WKWebView, generation: Int) {
        mediaSilencer?.cancel()
        mediaSilencer = Task { @MainActor [weak self, weak webView] in
            while !Task.isCancelled {
                guard let self, let webView, self.generation == generation else { return }
                webView.pauseAllMediaPlayback {}
                webView.closeAllMediaPresentations {}
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func finish(_ result: Extraction?) {
        timeoutTask?.cancel()
        timeoutTask = nil
        mediaSilencer?.cancel()
        mediaSilencer = nil
        expectedVideoID = nil
        if let webView {
            webView.pauseAllMediaPlayback {}
            webView.closeAllMediaPresentations {}
            webView.stopLoading()
            webView.removeFromSuperview()
        }
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: result)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping () -> Void
    ) {
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(false)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping (String?) -> Void
    ) {
        completionHandler(nil)
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.name == "hlsExtractor" else { return }
        let body: [String: Any]
        if let text = message.body as? String,
           let data = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            body = parsed
        } else if let parsed = message.body as? [String: Any] {
            body = parsed
        } else {
            return
        }
        if let videoID = body["videoId"] as? String, let expectedVideoID, videoID != expectedVideoID {
            return
        }
        guard let raw = body["hlsManifestUrl"] as? String,
              let url = InnerTubePlayerParser.mediaURL(raw) else { return }
        let pot = (body["poToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.proofOfOrigin(in: raw)
        guard let pot else { return }
        log.notice("public extract ok host=\(url.host ?? "?", privacy: .public) pot=\(pot.count, privacy: .public)")
        finish(Extraction(url: url, proofOfOrigin: pot))
    }

    private static func proofOfOrigin(in urlString: String) -> String? {
        if let range = urlString.range(of: "?pot=") ?? urlString.range(of: "&pot=") {
            let value = urlString[range.upperBound...].prefix(while: { $0 != "&" && $0 != "#" })
            return value.isEmpty ? nil : String(value)
        }
        if let range = urlString.range(of: "/pot/") {
            let value = urlString[range.upperBound...].prefix(while: { $0 != "/" && $0 != "?" && $0 != "#" })
            return value.isEmpty ? nil : String(value)
        }
        return nil
    }

    private static let interceptorJS = #"""
    (function() {
        var sent = false;
        function kill(el) {
            try { el.pause(); el.muted = true; el.volume = 0; } catch (e) {}
        }
        HTMLMediaElement.prototype.play = function() { kill(this); return Promise.resolve(); };
        HTMLMediaElement.prototype.webkitEnterFullscreen = function() {};
        HTMLVideoElement.prototype.webkitEnterFullscreen = function() {};
        Element.prototype.requestFullscreen = function() { return Promise.resolve(); };
        window.open = function() { return null; };
        setInterval(function() {
            var nodes = document.querySelectorAll('video,audio');
            for (var i = 0; i < nodes.length; i++) kill(nodes[i]);
        }, 200);
        function pageVideoId() {
            try {
                var match = window.location.href.match(/[?&]v=([^&]+)/);
                return match ? match[1] : null;
            } catch (e) { return null; }
        }
        function potFrom(url, requestBody, obj) {
            var pot = null;
            try {
                if (requestBody) {
                    var request = JSON.parse(requestBody);
                    if (request && request.serviceIntegrityDimensions)
                        pot = request.serviceIntegrityDimensions.poToken || null;
                }
            } catch (e) {}
            try {
                if (!pot && obj && obj.serviceIntegrityDimensions)
                    pot = obj.serviceIntegrityDimensions.poToken || null;
            } catch (e) {}
            try {
                if (!pot && url) {
                    var match = url.match(/[?&]pot=([^&]+)/) || url.match(/\/pot\/([^\/?#]+)/);
                    if (match) pot = decodeURIComponent(match[1]);
                }
            } catch (e) {}
            return pot;
        }
        function send(hlsUrl, poToken) {
            if (sent || !hlsUrl || !poToken) return;
            sent = true;
            try {
                window.webkit.messageHandlers.hlsExtractor.postMessage(JSON.stringify({
                    hlsManifestUrl: hlsUrl,
                    poToken: poToken,
                    videoId: pageVideoId()
                }));
            } catch (e) {}
        }
        function isPlayer(url) {
            return url && url.toString().indexOf('youtubei/v1/player') !== -1;
        }
        function extract(payload, requestBody) {
            if (sent) return;
            try {
                var obj = typeof payload === 'string' ? JSON.parse(payload) : payload;
                if (!obj || !obj.streamingData || !obj.streamingData.hlsManifestUrl) return;
                var pot = potFrom(obj.streamingData.hlsManifestUrl, requestBody, obj);
                if (!pot) return;
                send(obj.streamingData.hlsManifestUrl, pot);
            } catch (e) {}
        }
        var open = XMLHttpRequest.prototype.open;
        var sendXHR = XMLHttpRequest.prototype.send;
        XMLHttpRequest.prototype.open = function(method, url) {
            this.__ftPlayer = isPlayer(url);
            return open.apply(this, arguments);
        };
        XMLHttpRequest.prototype.send = function(body) {
            if (this.__ftPlayer) {
                var captured = typeof body === 'string' ? body : null;
                this.addEventListener('load', function() { extract(this.responseText, captured); });
            }
            return sendXHR.apply(this, arguments);
        };
        var origFetch = window.fetch;
        window.fetch = function(input, init) {
            var url = typeof input === 'string' ? input : (input && (input.url || input.href)) || '';
            var body = init && typeof init.body === 'string' ? init.body : null;
            var pending = origFetch.apply(this, arguments);
            if (isPlayer(url)) {
                var bodyPromise = Promise.resolve(body);
                if (!body && input && typeof input.clone === 'function') {
                    bodyPromise = input.clone().text().catch(function() { return null; });
                }
                pending.then(function(response) {
                    return bodyPromise.then(function(captured) {
                        return response.clone().text().then(function(text) { extract(text, captured); });
                    });
                }).catch(function() {});
            }
            return pending;
        };
    })();
    """#
}
