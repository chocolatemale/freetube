import CoreGraphics

/// Player frame math. Landscape iPhones are wider than 16:9, so a full-width 16:9 surface is
/// taller than the screen and clips the bottom of the picture — including burned-in captions.
enum PlayerSurfaceLayout: Sendable {
    static func compactHeight(width: CGFloat, viewportHeight: CGFloat, isLandscape: Bool) -> CGFloat {
        guard width > 0 else { return 0 }
        let fullWidthHeight = width * 9 / 16
        if isLandscape {
            return min(fullWidthHeight, max(viewportHeight, 0))
        }
        return fullWidthHeight
    }

    static func timelineBottomPadding(isLandscape: Bool) -> CGFloat {
        isLandscape ? 22 : 8
    }
}
