import Foundation

/// Playback URL and ancillary metadata obtained from one native player response.
struct NativeStreamResult: Sendable {
    let url: URL
    let storyboard: VideoStoryboard?
    /// Player-minted Proof-of-Origin. Appended as `pot=` on googlevideo URLs. Never stored or logged.
    let proofOfOrigin: String?

    init(url: URL, storyboard: VideoStoryboard?, proofOfOrigin: String? = nil) {
        self.url = url
        self.storyboard = storyboard
        self.proofOfOrigin = proofOfOrigin
    }
}
