import Foundation

/// What the captions top-control should show. Audio-only (Music) has nothing to caption.
/// An empty list after the fetch finishes is "this video has no CC", not a missing button.
enum CaptionControlAvailability: Equatable, Sendable {
    case audioOnly
    case loading
    case empty
    case ready

    static func resolve(
        isAudioOnly: Bool,
        hasCurrentVideo: Bool,
        didLoadTracks: Bool,
        trackCount: Int
    ) -> CaptionControlAvailability {
        if isAudioOnly { return .audioOnly }
        guard hasCurrentVideo else { return .loading }
        if !didLoadTracks { return .loading }
        return trackCount == 0 ? .empty : .ready
    }
}
