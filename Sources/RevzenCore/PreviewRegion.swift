import CoreGraphics

/// Where the pointer keeps an open preview: over the icon, over the panel
/// and in the gap between the two.
///
/// Closing a window from the preview makes the panel smaller under the
/// pointer. The frame it had before then counts as well, until the pointer
/// is back over the icon or the panel, so the next window can be closed too.
public struct PreviewRegion: Sendable {
    /// The pointer may be this far outside, in points.
    public static let tolerance: CGFloat = 2

    private var frameBeforeClose: CGRect?

    public init() {}

    /// The panel had `frame` before a window was closed from it.
    public mutating func panelShrank(from frame: CGRect) {
        frameBeforeClose = frame
    }

    /// Another preview opened, or this one closed.
    public mutating func reset() {
        frameBeforeClose = nil
    }

    /// True while the pointer at `point` keeps the preview. `panel` is nil
    /// before the panel shows.
    public mutating func holds(_ point: CGPoint, icon: CGRect, panel: CGRect?) -> Bool {
        let region = panel.map(icon.union) ?? icon
        if Self.contains(region, point) {
            frameBeforeClose = nil
            return true
        }
        return frameBeforeClose.map { Self.contains($0, point) } ?? false
    }

    private static func contains(_ rect: CGRect, _ point: CGPoint) -> Bool {
        rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
    }
}
