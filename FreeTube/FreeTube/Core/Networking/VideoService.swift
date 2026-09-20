import Foundation
import OSLog
import YouTubeKit

struct VideoInfo: Sendable {
    let video: Video
    let descriptionText: String?
    let descriptionParts: [VideoDescriptionPart]
    let likeCount: Int?
    let isLikedByUser: Bool
    let isDislikedByUser: Bool
    let recommended: [Video]
    let recommendedContinuationToken: String?
    let viewCountText: String?
    let uploadDateText: String?
    let chapters: [VideoChapter]
    let storyboard: VideoStoryboard?
    /// Initial token and availability extracted from the same MoreVideoInfosResponse as details.
    /// Keeping them here lets background prefetch avoid issuing that response twice.
    let commentsContinuationToken: String?
    let commentsCountText: String?
    let commentsAvailability: CommentThread.Availability
    /// The HLS playlist URL (if available). Per `VideoInfosResponse` docs, this URL is consumable by
    /// `AVPlayer` directly. Prefer it over per-format URLs unless a specific quality is required.
    let streamingURL: URL?
    /// Formats already provided by `VideoInfosResponse` — combined audio+video streams (in `defaultFormats`)
    /// plus adaptive audio-only/video-only streams (in `downloadFormats`). These come from the iOS-client
    /// player endpoint and have direct URLs (no signature cipher), so they work without the player-JS scrape
    /// that `VideoInfosWithDownloadFormatsResponse` requires.
    let formats: [VideoFormat]
}

struct VideoInfoWithFormats: Sendable {
    let info: VideoInfo
    let formats: [VideoFormat]
}

struct RecommendedVideosPage: Sendable {
    let videos: [Video]
    let continuationToken: String?
}

protocol VideoServicing: Sendable {
    func fetchInfo(id: String) async throws -> VideoInfo
    func fetchInfoWithFormats(id: String) async throws -> VideoInfoWithFormats
    func fetchMoreInfo(id: String) async throws -> VideoInfo
    func fetchRecommendedVideos(continuation: String) async throws -> RecommendedVideosPage
    /// Alternate fetch using the current `TVHTML5` client. The retired
    /// `TVHTML5_SIMPLY_EMBEDDED_PLAYER` client now answers that YouTube is no longer
    /// supported on that device.
    func fetchInfoViaTVHTML5(id: String) async throws -> VideoInfo
}

/// Wraps `VideoInfosResponse`, `VideoInfosWithDownloadFormatsResponse`, `MoreVideoInfosResponse`.
final class VideoService: VideoServicing {
    private let client: YouTubeKitClient
    private let log = AppLog(subsystem: "com.leshko.freetube", category: "VideoService")

    nonisolated init(client: YouTubeKitClient = .shared) {
        self.client = client
    }

    func fetchInfo(id: String) async throws -> VideoInfo {
        log.info("fetchInfo[IOS] start id=\(id, privacy: .public)")
        // `VideoInfosResponse` requires a `visitorData` token. Bootstrap may not have completed yet
        // if the user taps a video immediately on launch; ensureVisitorData no-ops when one's already set.
        await client.ensureVisitorData()
        do {
            let response = try await VideoInfosResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.query: id]
            )
            let info = Self.videoInfo(from: response, id: id, recommended: [])
            log.info("fetchInfo[IOS] ok id=\(id, privacy: .public) hls=\(info.streamingURL != nil, privacy: .public) formats=\(info.formats.count, privacy: .public)")
            return info
        } catch {
            log.error("fetchInfo[IOS] FAILED id=\(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }
    }

    func fetchInfoViaTVHTML5(id: String) async throws -> VideoInfo {
        log.info("fetchInfo[TVHTML5] start id=\(id, privacy: .public)")
        await client.ensureVisitorData()
        do {
            let response = try await VideoInfosResponse.sendThrowingRequest(
                youtubeModel: client.tvHtmlModel,
                data: [.query: id]
            )
            let info = Self.videoInfo(from: response, id: id, recommended: [])
            log.info("fetchInfo[TVHTML5] ok id=\(id, privacy: .public) hls=\(info.streamingURL != nil, privacy: .public) formats=\(info.formats.count, privacy: .public)")
            return info
        } catch {
            log.error("fetchInfo[TVHTML5] FAILED id=\(id, privacy: .public): \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.network(error)
        }
    }

    func fetchInfoWithFormats(id: String) async throws -> VideoInfoWithFormats {
        log.info("Fetching video info+formats \(id, privacy: .public)")
        do {
            let response = try await VideoInfosWithDownloadFormatsResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.query: id]
            )
            let info = Self.videoInfo(from: response.videoInfos, id: id, recommended: [])
            let formats = (response.defaultFormats + response.downloadFormats).map(Mappers.format(from:))
            return VideoInfoWithFormats(info: info, formats: formats)
        } catch {
            log.error("VideoInfosWithDownloadFormatsResponse failed: \(String(describing: error), privacy: .public)")
            throw YouTubeServiceError.streamExtractionFailed
        }
    }

    func fetchMoreInfo(id: String) async throws -> VideoInfo {
        log.info("Fetching more video info \(id, privacy: .public)")
        do {
            let response = try await MoreVideoInfosResponse.sendThrowingRequest(
                youtubeModel: client.model,
                data: [.query: id]
            )
            let recommended = response.recommendedVideos.compactMap { $0 as? YTVideo }.map(Mappers.video(from:))
            let descriptionText = response.videoDescription?.compactMap(\.text).joined()
            let descriptionParts = Self.descriptionParts(from: response.videoDescription ?? [])
            let video = Video(
                id: id,
                title: response.videoTitle ?? "",
                channelID: response.channel?.channelId ?? "",
                channelName: response.channel?.name ?? "",
                channelThumbnailURL: Mappers.bestThumbnailURL(response.channel?.thumbnails ?? []),
                thumbnailURL: nil,
                duration: nil,
                viewCount: nil,
                publishedAt: nil,
                descriptionSnippet: descriptionText,
                isLive: false,
                isShort: false
            )
            return VideoInfo(
                video: video,
                descriptionText: descriptionText,
                descriptionParts: descriptionParts,
                likeCount: response.likesCount.defaultState.flatMap { Int($0) },
                isLikedByUser: response.authenticatedInfos?.likeStatus == .liked,
                isDislikedByUser: response.authenticatedInfos?.likeStatus == .disliked,
                recommended: recommended,
                recommendedContinuationToken: response.recommendedVideosContinuationToken,
                viewCountText: response.viewsCount.fullViewsCount ?? response.viewsCount.shortViewsCount,
                uploadDateText: response.timePosted.postedDate ?? response.timePosted.relativePostedDate,
                chapters: Self.chapters(from: response.chapters ?? []),
                storyboard: nil,
                commentsContinuationToken: response.commentsContinuationToken,
                commentsCountText: response.commentsCount,
                commentsAvailability: response.commentsContinuationToken != nil || response.commentsCount != nil
                    ? .available
                    : .disabled,
                streamingURL: nil,
                formats: []
            )
        } catch {
            throw YouTubeServiceError.network(error)
        }
    }

    func fetchRecommendedVideos(continuation: String) async throws -> RecommendedVideosPage {
        do {
            let response = try await MoreVideoInfosResponse.RecommendedVideosContinuation
                .sendThrowingRequest(youtubeModel: client.model, data: [.continuation: continuation])
            return RecommendedVideosPage(
                videos: response.results.compactMap { $0 as? YTVideo }.map(Mappers.video(from:)),
                continuationToken: response.continuationToken
            )
        } catch {
            throw YouTubeServiceError.network(error)
        }
    }

    // MARK: - Mapping helpers

    private static func videoInfo(from response: VideoInfosResponse, id: String, recommended: [Video]) -> VideoInfo {
        let video = Video(
            id: response.videoId ?? id,
            title: response.title ?? "",
            channelID: response.channel?.channelId ?? "",
            channelName: response.channel?.name ?? "",
            channelThumbnailURL: Mappers.bestThumbnailURL(response.channel?.thumbnails ?? []),
            thumbnailURL: Mappers.bestThumbnailURL(response.thumbnails),
            duration: nil,
            viewCount: response.viewCount.flatMap { Int($0) },
            publishedAt: nil,
            descriptionSnippet: response.videoDescription,
            isLive: response.isLive ?? false,
            isShort: false
        )
        let formats = (response.defaultFormats + response.downloadFormats).map(Mappers.format(from:))
        return VideoInfo(
            video: video,
            descriptionText: response.videoDescription,
            descriptionParts: [],
            likeCount: nil,
            isLikedByUser: false,
            isDislikedByUser: false,
            recommended: recommended,
            recommendedContinuationToken: nil,
            viewCountText: nil,
            uploadDateText: nil,
            chapters: [],
            storyboard: response.storyboard.map(Self.storyboard(from:)),
            commentsContinuationToken: nil,
            commentsCountText: nil,
            commentsAvailability: .available,
            streamingURL: response.streamingURL,
            formats: formats
        )
    }

    private static func chapters(from chapters: [MoreVideoInfosResponse.Chapter]) -> [VideoChapter] {
        var seenStartTimes = Set<Int>()
        return chapters
            .compactMap { chapter -> VideoChapter? in
                guard let startTime = chapter.startTimeSeconds,
                      startTime >= 0,
                      seenStartTimes.insert(startTime).inserted else { return nil }
                let title = chapter.title?.trimmingCharacters(in: .whitespacesAndNewlines)
                return VideoChapter(
                    title: title?.isEmpty == false ? title ?? "Chapter" : "Chapter",
                    startTime: TimeInterval(startTime),
                    timeDescription: chapter.timeDescriptions.shortTimeDescription,
                    thumbnailURL: Mappers.bestThumbnailURL(chapter.thumbnail)
                )
            }
            .sorted { $0.startTime < $1.startTime }
    }

    private static func descriptionParts(
        from parts: [MoreVideoInfosResponse.YouTubeDescriptionPart]
    ) -> [VideoDescriptionPart] {
        parts.compactMap { part in
            guard let text = part.text, !text.isEmpty else { return nil }
            let action: VideoDescriptionPart.Action?
            if let seconds = Self.timestampSeconds(from: text) {
                action = .seek(seconds)
            } else {
                switch part.role {
                case .link(let url): action = .externalURL(Self.unwrappedRedirect(url))
                case .chapter(let seconds): action = .seek(TimeInterval(seconds))
                case .video(let id): action = .video(id)
                case .channel(let id): action = .channel(id)
                case .playlist(let id): action = .playlist(id)
                default: action = nil
                }
            }
            return VideoDescriptionPart(text: text, action: action)
        }
    }

    /// YouTube sometimes describes a timestamp as a video link instead of a chapter action. Its
    /// visible `m:ss`/`h:mm:ss` text remains stable, so recognize that form before inspecting role.
    private static func timestampSeconds(from text: String) -> TimeInterval? {
        let components = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard components.count == 2 || components.count == 3,
              components.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              let seconds = components.last.flatMap({ Int($0) }), seconds < 60 else { return nil }
        if components.count == 2 {
            guard let minutes = Int(components[0]) else { return nil }
            return TimeInterval(minutes * 60 + seconds)
        }
        guard let hours = Int(components[0]),
              let minutes = Int(components[1]), minutes < 60 else { return nil }
        return TimeInterval(hours * 3600 + minutes * 60 + seconds)
    }

    /// MoreVideoInfos uses YouTube's tracking redirect for many ordinary links. Opening its `q`
    /// destination directly avoids a browser flash and preserves the creator's actual URL.
    private static func unwrappedRedirect(_ url: URL) -> URL {
        guard let host = url.host?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com"),
              url.path == "/redirect",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = components.queryItems?
                .first(where: { $0.name == "q" || $0.name == "url" })?.value,
              let destination = URL(string: target) else { return url }
        return destination
    }

    private static func storyboard(from storyboard: YTStoryboard) -> VideoStoryboard {
        VideoStoryboard { time, duration, maximumWidth, maximumHeight in
            guard let tile = storyboard.tile(
                at: time,
                duration: duration,
                maximumWidth: maximumWidth,
                maximumHeight: maximumHeight
            ) else { return nil }
            return VideoStoryboard.Tile(
                url: tile.url,
                column: tile.column,
                row: tile.row,
                columns: tile.level.columns,
                rows: tile.level.rows,
                width: tile.level.width,
                height: tile.level.height
            )
        }
    }
}
