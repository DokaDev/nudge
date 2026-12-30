import CoreGraphics

/// Panel position calculations. Coordinates are AppKit screen coordinates (origin at bottom left, y increases upwards).
public enum PanelGeometry {
    /// Distance of the cursor toast from the cursor. Right +18, down 18.
    public static let cursorOffset = CGSize(width: 18, height: -18)

    /// Banner: top centre of the screen, just below the menu bar (topMargin below the top edge of visibleFrame).
    public static func bannerOrigin(
        size: CGSize,
        visibleFrame: CGRect,
        topMargin: CGFloat = 24
    ) -> CGPoint {
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.maxY - topMargin - size.height
        let clampedX = clamp(x, visibleFrame.minX, visibleFrame.maxX - size.width)
        return CGPoint(x: clampedX.rounded(), y: y.rounded())
    }

    /// Cursor toast: placed below and to the right of the cursor.
    /// If it overflows to the right, fold to the left of the cursor; if it overflows below, fold above; finally clamp within the screen.
    public static func cursorToastOrigin(
        mouse: CGPoint,
        size: CGSize,
        bounds: CGRect,
        offset: CGSize = cursorOffset
    ) -> CGPoint {
        var x = mouse.x + offset.width
        // A negative offset.height means downwards. Align the toast's top edge to mouse.y + offset.height.
        var y = mouse.y + offset.height - size.height

        if x + size.width > bounds.maxX {
            x = mouse.x - abs(offset.width) - size.width
        }
        if y < bounds.minY {
            y = mouse.y + abs(offset.height)
        }

        x = clamp(x, bounds.minX, bounds.maxX - size.width)
        y = clamp(y, bounds.minY, bounds.maxY - size.height)
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    /// Gap between stacked cursor toasts.
    public static let cursorStackSpacing: CGFloat = 6

    /// Slack used when the column switches above or below the cursor, so that slight mouse movement at the boundary does not make it flip back and forth.
    public static let cursorStackHysteresis: CGFloat = 24

    /// Positions of several cursor toasts stacked in a single column. sizes is in order of appearance (earliest first), and the returned origins are in the same order.
    /// The earliest is nearest the cursor. With one toast and no previousGrowsDown, the position is the same as cursorToastOrigin.
    /// - By default stack below the cursor (newest at the bottom).
    /// - If it does not all fit below, stack above the cursor (newest at the top, growing upwards).
    /// - If it does not fit above either, stack on the side with more room and push the whole column into the screen.
    /// - If it overflows to the right, fold to the left of the cursor and align the right edges of the toasts.
    ///
    /// previousGrowsDown is the direction chosen last time. When given, it stops the direction flipping as toasts are added or removed or the mouse crosses the boundary.
    /// - If stacking below, stay below as long as the column fits below.
    /// - If stacking above, return below only when the room below is at least max(column height, returnDownHeight) plus the slack.
    ///   Passing the height of a full column as returnDownHeight avoids dropping back down because one toast left, only to jump up again with the next.
    public static func cursorStack(
        mouse: CGPoint,
        sizes: [CGSize],
        bounds: CGRect,
        previousGrowsDown: Bool? = nil,
        returnDownHeight: CGFloat = 0,
        spacing: CGFloat = cursorStackSpacing,
        offset: CGSize = cursorOffset,
        hysteresis: CGFloat = cursorStackHysteresis
    ) -> (origins: [CGPoint], growsDown: Bool) {
        guard !sizes.isEmpty else { return ([], previousGrowsDown ?? true) }
        let gap = abs(offset.height)
        let maxWidth = sizes.map(\.width).max() ?? 0
        let total = sizes.map(\.height).reduce(0, +) + spacing * CGFloat(sizes.count - 1)

        let foldsLeft = mouse.x + offset.width + maxWidth > bounds.maxX
        let downTop = mouse.y - gap
        let upBottom = mouse.y + gap
        let roomBelow = downTop - bounds.minY
        let roomAbove = bounds.maxY - upBottom
        let fitsDown = total <= roomBelow
        let fitsUp = total <= roomAbove

        let growsDown: Bool
        switch previousGrowsDown {
        case true?:
            if fitsDown { growsDown = true }
            else if fitsUp { growsDown = false }
            else { growsDown = roomAbove <= roomBelow + hysteresis }
        case false?:
            if roomBelow >= max(total, returnDownHeight) + hysteresis { growsDown = true }
            else if fitsUp { growsDown = false }
            else if fitsDown { growsDown = true }
            else { growsDown = roomBelow > roomAbove + hysteresis }
        case nil:
            growsDown = fitsDown || (!fitsUp && roomBelow >= roomAbove)
        }

        // Bottom and top of the whole column. If it goes off screen, push the column as one.
        var columnBottom = growsDown ? downTop - total : upBottom
        columnBottom = clamp(columnBottom, bounds.minY, bounds.maxY - total)
        let shift = columnBottom - (growsDown ? downTop - total : upBottom)

        var origins: [CGPoint] = []
        var cursorEdge: CGFloat = 0 // Distance measured along the column from the cursor
        for size in sizes {
            var x = foldsLeft ? mouse.x - abs(offset.width) - size.width : mouse.x + offset.width
            x = clamp(x, bounds.minX, bounds.maxX - size.width)
            let y = growsDown
                ? downTop - cursorEdge - size.height + shift
                : upBottom + cursorEdge + shift
            origins.append(CGPoint(x: x.rounded(), y: y.rounded()))
            cursorEdge += size.height + spacing
        }
        return (origins, growsDown)
    }

    /// Column positions chosen without a previous direction (see cursorStack).
    public static func cursorStackOrigins(
        mouse: CGPoint,
        sizes: [CGSize],
        bounds: CGRect,
        spacing: CGFloat = cursorStackSpacing,
        offset: CGSize = cursorOffset
    ) -> [CGPoint] {
        cursorStack(mouse: mouse, sizes: sizes, bounds: bounds, spacing: spacing, offset: offset).origins
    }

    /// Start position when a banner slides in (distance above the final position).
    public static func slideInStart(final origin: CGPoint, distance: CGFloat = 14) -> CGPoint {
        CGPoint(x: origin.x, y: origin.y + distance)
    }

    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        if hi < lo { return lo }
        return min(max(v, lo), hi)
    }
}
