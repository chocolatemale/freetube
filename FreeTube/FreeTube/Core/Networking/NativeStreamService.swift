import Foundation
import OSLog

import FreeTubeStreamKit

/// Resolves short-lived YouTube playback URLs with alexeichhorn/YouTubeKit's local extractor.
/// The extractor's hosted remote fallback is deliberately disabled: all requests and cipher
/// processing happen on the device, and signed URLs are cached in memory for at most 30 minutes.
protocol NativeStreamServicing: Sendable {
    func resolve(video: Video, quality: VideoQuality) async throws -> NativeStreamResult
}

final class NativeStreamService: NativeStreamServicing, @unchecked Sendable {
    private let cache: StreamURLCache
    private let authenticatedPlayer: any InnerTubePlayerServicing
    private let hasAuthenticatedSession: @Sendable () -> Bool
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "NativeStreamService")

    init(
        cache: StreamURLCache = .shared,
        authenticatedPlayer: any InnerTubePlayerServicing = InnerTubePlayerService.shared,
        hasAuthenticatedSession: @escaping @Sendable () -> Bool = { !YouTubeKitClient.shared.cookies.isEmpty }
    ) {
        self.cache = cache
        self.authenticatedPlayer = authenticatedPlayer
        self.hasAuthenticatedSession = hasAuthenticatedSession
    }

    /// Returns an HLS, progressive video, or audio-only URL suitable for `AVPlayer`.
    func resolve(video: Video, quality: VideoQuality) async throws -> NativeStreamResult {
        let videoID = video.id
        // Bump the audio-only key so a cached itag 140 DASH `m4a` (2× duration / silent
        // second half) cannot win over an HLS audio playlist on the next play.
        // v4 drops cached HLS that 403s on media playlists. Public watch-page extracts carry pot.
        let cacheKey = quality == .audioOnly ? "native-audioOnly-v4" : "native-\(quality.rawValue)-v4"
        if let cached = await cache.getEntry(videoID: videoID, formatID: cacheKey) {
            log.debug("Native stream cache hit for \(videoID, privacy: .public)")
            return NativeStreamResult(url: cached.url, storyboard: cached.storyboard, proofOfOrigin: cached.proofOfOrigin)
        }

        let startedAt = Date()
        log.info("Resolving native stream for \(videoID, privacy: .public) at \(quality.rawValue, privacy: .public) live=\(video.isLive, privacy: .public)")
        let extracted = await publicExtraction(videoID: videoID)
        try Task.checkCancellation()
        if let extracted,
           let accepted = try await accepted(
            extracted.url,
            videoID: videoID,
            quality: quality,
            cacheKey: cacheKey,
            startedAt: startedAt,
            proofOfOrigin: extracted.proofOfOrigin,
            source: "public-watch"
           ) {
            return accepted
        }
        // A browser login cannot authenticate IOS. Use the matching WEB session first;
        // anonymous extraction remains useful when the authenticated request is rejected.
        let attemptedAuthentication = hasAuthenticatedSession()
        if attemptedAuthentication {
            do {
                return try await resolveAuthenticated(videoID: videoID, quality: quality, cacheKey: cacheKey, startedAt: startedAt)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                log.notice("Authenticated WEB extraction failed for \(videoID, privacy: .public); trying anonymous extraction")
            }
        }
        let youtube = YouTube(videoID: videoID, methods: [.local])

        do {
            // HLS first, for live and on-demand alike. `livestreams` only reads `hlsManifestUrl`
            // off the InnerTube player response, so it shares the same round-trip `streams` needs
            // but — crucially — never runs the JavaScriptCore signature/n-parameter solver.
            //
            // That solver re-parses the entire ~2.5 MB player.js once per InnerTube client (twice
            // normally, three times when no progressive format turns up), which measured at ~4s of
            // the ~5.4s native resolution. In practice its output was then discarded and this very
            // HLS URL played instead, so the whole pass was dead weight.
            //
            // Audio-only still starts from that master, then prefers its default audio media
            // playlist. Playing the progressive itag 140 DASH `m4a` makes AVPlayer report about
            // twice the real length with a silent second half.
            if let hls = try await hlsManifestURL(from: youtube, videoID: videoID) {
                if quality == .audioOnly {
                    if let audio = try await audioPlaylistURL(from: hls, videoID: videoID),
                       await HLSMediaValidator.canPlay(audio) {
                        let storyboard = await storyboard(from: youtube, videoID: videoID)
                        await cache.set(videoID: videoID, formatID: cacheKey, url: audio, storyboard: storyboard)
                        log.info("Resolved native HLS audio playlist for \(videoID, privacy: .public) in \(Date().timeIntervalSince(startedAt), privacy: .public)s")
                        return NativeStreamResult(url: audio, storyboard: storyboard)
                    }
                    log.notice("Native HLS audio playlist failed media probe for \(videoID, privacy: .public)")
                } else if await HLSMediaValidator.canPlay(hls) {
                    let storyboard = await storyboard(from: youtube, videoID: videoID)
                    await cache.set(videoID: videoID, formatID: cacheKey, url: hls, storyboard: storyboard)
                    log.info("Resolved native HLS for \(videoID, privacy: .public) in \(Date().timeIntervalSince(startedAt), privacy: .public)s")
                    return NativeStreamResult(url: hls, storyboard: storyboard)
                } else {
                    log.notice("Anonymous HLS failed media probe for \(videoID, privacy: .public)")
                }
            }

            let streams = try await youtube.streams
            let selected: FreeTubeStreamKit.Stream?
            if quality == .audioOnly {
                selected = streams
                    .filterAudioOnly()
                    .filter(\.isNativelyPlayable)
                    .highestAudioBitrateStream()
            } else {
                let heightCap = quality.heightCap ?? 1080
                selected = streams
                    .filterVideoAndAudio()
                    .filter(\.isNativelyPlayable)
                    .filter { ($0.videoResolution ?? .max) <= heightCap }
                    .highestResolutionStream()
            }

            if let selected {
                let storyboard = await storyboard(from: youtube, videoID: videoID)
                await cache.set(videoID: videoID, formatID: cacheKey, url: selected.url, storyboard: storyboard)
                log.info("Resolved native progressive stream for \(videoID, privacy: .public) height=\(selected.videoResolution ?? 0, privacy: .public) audioCodec=\(String(describing: selected.audioCodec), privacy: .public) bitrate=\(selected.bitrate ?? 0, privacy: .public) averageBitrate=\(selected.averageBitrate ?? 0, privacy: .public) container=\(selected.fileExtension.rawValue, privacy: .public) in \(Date().timeIntervalSince(startedAt), privacy: .public)s")
                return NativeStreamResult(url: selected.url, storyboard: storyboard)
            }

            log.notice("Native extractor returned no playable stream for \(videoID, privacy: .public) after \(Date().timeIntervalSince(startedAt), privacy: .public)s")
            guard !attemptedAuthentication else { throw YouTubeServiceError.streamExtractionFailed }
            return try await resolveAuthenticated(videoID: videoID, quality: quality, cacheKey: cacheKey, startedAt: startedAt)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as YouTubeServiceError {
            throw error
        } catch {
            log.notice("Native extraction failed for \(videoID, privacy: .public): \(String(describing: error), privacy: .public)")
            guard !attemptedAuthentication else { throw YouTubeServiceError.streamExtractionFailed }
            return try await resolveAuthenticated(videoID: videoID, quality: quality, cacheKey: cacheKey, startedAt: startedAt)
        }
    }

    private func storyboard(from youtube: YouTube, videoID: String) async -> VideoStoryboard? {
        do {
            guard let storyboard = try await youtube.storyboard else {
                log.debug("Native player response contained no storyboard for \(videoID, privacy: .public)")
                return nil
            }
            let result = VideoStoryboard(
                specification: storyboard.specification,
                recommendedLevel: storyboard.recommendedLevel
            )
            log.info("Native storyboard \(result == nil ? "could not be decoded" : "resolved", privacy: .public) for \(videoID, privacy: .public)")
            return result
        } catch {
            log.notice("Native storyboard extraction failed for \(videoID, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Fetches an HLS master and returns its default audio media playlist when one exists.
    private func publicExtraction(videoID: String) async -> YouTubeWebViewHLSExtractor.Extraction? {
        await withTaskCancellationHandler {
            await YouTubeWebViewHLSExtractor.shared.extract(videoID: videoID)
        } onCancel: {
            Task { @MainActor in
                YouTubeWebViewHLSExtractor.shared.cancel()
            }
        }
    }

    private func accepted(
        _ url: URL,
        videoID: String,
        quality: VideoQuality,
        cacheKey: String,
        startedAt: Date,
        proofOfOrigin: String?,
        source: String
    ) async throws -> NativeStreamResult? {
        var playable = url
        if quality == .audioOnly {
            guard let audio = try await audioPlaylistURL(from: url, videoID: videoID, proofOfOrigin: proofOfOrigin) else {
                return nil
            }
            playable = audio
        }
        guard await HLSMediaValidator.canPlay(playable, proofOfOrigin: proofOfOrigin) else {
            log.notice("\(source, privacy: .public) HLS failed media probe for \(videoID, privacy: .public)")
            return nil
        }
        await cache.set(
            videoID: videoID,
            formatID: cacheKey,
            url: playable,
            storyboard: nil,
            proofOfOrigin: proofOfOrigin
        )
        log.info("Resolved \(source, privacy: .public) stream for \(videoID, privacy: .public) in \(Date().timeIntervalSince(startedAt), privacy: .public)s pot=\(proofOfOrigin == nil ? "no" : "yes", privacy: .public)")
        return NativeStreamResult(url: playable, storyboard: nil, proofOfOrigin: proofOfOrigin)
    }

    private func audioPlaylistURL(from masterURL: URL, videoID: String, proofOfOrigin: String? = nil) async throws -> URL? {
        do {
            let request = PlaybackMediaLoader.urlRequest(masterURL, proofOfOrigin: proofOfOrigin, timeout: 15)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200..<300).contains(http.statusCode),
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return HLSMasterParser.preferredAudioURL(playlist: text, baseURL: masterURL)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.notice("Native HLS audio playlist probe failed for \(videoID, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Cookie + SAPISIDHASH `/player` after the anonymous WEB/visionOS extractor comes back empty.
    private func resolveAuthenticated(
        videoID: String,
        quality: VideoQuality,
        cacheKey: String,
        startedAt: Date
    ) async throws -> NativeStreamResult {
        let url = try await authenticatedPlayer.resolve(videoID: videoID, quality: quality)
        guard let accepted = try await accepted(
            url,
            videoID: videoID,
            quality: quality,
            cacheKey: cacheKey,
            startedAt: startedAt,
            proofOfOrigin: nil,
            source: "cookieWEB"
        ) else {
            throw YouTubeServiceError.streamExtractionFailed
        }
        return accepted
    }

    /// Reads the player response's HLS manifest URL without triggering signature deciphering.
    ///
    /// Returns `nil` instead of throwing when the extractor can't produce one, so a video that
    /// genuinely has no HLS variant still falls through to progressive selection rather than
    /// failing the whole resolution. Cancellation is rethrown so a rapid video switch still
    /// unwinds immediately.
    private func hlsManifestURL(from youtube: YouTube, videoID: String) async throws -> URL? {
        do {
            return try await youtube.livestreams.first?.url
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            log.notice("Native HLS probe found nothing for \(videoID, privacy: .public); trying progressive selection")
            return nil
        }
    }
}
