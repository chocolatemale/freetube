import CoreGraphics

/// Shared inset for `CaptionOverlay`. The timeline already lifts itself in compact-height
/// landscape when the 16:9 surface is taller than the viewport; captions have to use that same
/// lift or they sit on the scrubber in portrait and fall off the bottom in landscape.
enum CaptionOverlayPlacement: Sendable {
    /// Time labels + track + a small gap above the chapter row.
    static let chromeHeight: CGFloat = 50
    /// Keep a sliver of picture below the plate when the transport is hidden.
    static let hiddenControlsGap: CGFloat = 10

    static func bottomPadding(controlsVisible: Bool, timelineBottomPadding: CGFloat) -> CGFloat {
        timelineBottomPadding + (controlsVisible ? chromeHeight : hiddenControlsGap)
    }
}
