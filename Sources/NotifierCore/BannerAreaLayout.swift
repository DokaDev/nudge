import CoreGraphics

/// Position calculations for the banner area (top area, feed pile and Missed pill). Coordinates are AppKit screen coordinates (bottom-left origin, y upwards).
/// It starts at the top of the screen with the mouse, just below the menu bar, and stacks downwards.
/// The horizontal position is the "Position" setting (top centre by default, top right or top left) shifted by "Horizontal offset";
/// the vertical start is the default margin of 24 plus "Offset from top".
public enum BannerAreaLayout {
    /// From the top edge of the screen to the first card (the same value as PanelGeometry.bannerOrigin).
    public static let topMargin: CGFloat = 24
    /// Distance from the side of the screen when attached at top right or top left.
    public static let sideMargin: CGFloat = 16
    /// Gap between cards.
    public static let gap: CGFloat = 8
    /// Height of the "N more" row in the top area.
    public static let moreRowHeight: CGFloat = 26
    /// Height of the "+N more" and "N new" pills below the feed.
    public static let footerHeight: CGFloat = 24
    /// Size of the Missed pill.
    public static let missedPillSize = CGSize(width: 132, height: 30)
    /// Height by which each back-card strip shows below the card in front (per card).
    public static let peekStrip: CGFloat = 7
    /// Size ratio and opacity of the back cards (one behind, two behind).
    public static let peekScales: [CGFloat] = [0.96, 0.92]
    public static let peekOpacities: [CGFloat] = [0.7, 0.45]

    /// Decided 2026-12-23: screens narrower than 1280pt get 360 cards, the rest 400 as now.
    public static func cardWidth(screenWidth: CGFloat) -> CGFloat {
        screenWidth < 1280 ? 360 : 400
    }

    public struct Input: Sendable, Equatable {
        public var visibleFrame: CGRect
        public var cardWidth: CGFloat
        /// Heights of the expanded cards in the top area (from the top).
        public var decideHeights: [CGFloat]
        public var decideMoreRow: Bool
        /// Heights of the fully visible cards in the feed (from the front).
        public var feedHeights: [CGFloat]
        public var peekCount: Int
        public var footer: Bool
        public var missedPill: Bool
        /// Where the area is attached.
        public var anchor: BannerPosition
        /// Distance to lower it from the top edge, on top of the default margin topMargin (the "Offset from top" setting).
        public var topOffset: CGFloat
        /// Distance to shift the whole area horizontally (the "Horizontal offset" setting). Positive is right, negative is left. The same for every position.
        /// It is clamped so that no element leaves the screen (pushing outwards from an edge position uses up at most the side margin of 16).
        public var sideOffset: CGFloat

        public init(visibleFrame: CGRect, cardWidth: CGFloat, decideHeights: [CGFloat] = [], decideMoreRow: Bool = false,
                    feedHeights: [CGFloat] = [], peekCount: Int = 0, footer: Bool = false, missedPill: Bool = false,
                    anchor: BannerPosition = .topCentre, topOffset: CGFloat = 0, sideOffset: CGFloat = 0) {
            self.visibleFrame = visibleFrame
            self.cardWidth = cardWidth
            self.decideHeights = decideHeights
            self.decideMoreRow = decideMoreRow
            self.feedHeights = feedHeights
            self.peekCount = peekCount
            self.footer = footer
            self.missedPill = missedPill
            self.anchor = anchor
            self.topOffset = topOffset
            self.sideOffset = sideOffset
        }
    }

    public struct Output: Sendable, Equatable {
        public var decide: [CGRect] = []
        public var decideMore: CGRect?
        public var feed: [CGRect] = []
        /// Strips behind the front card (from one behind). They lie behind the front card, so only the bottom strip shows.
        public var peeks: [CGRect] = []
        public var footer: CGRect?
        public var missedPill: CGRect?
    }

    /// Distance from the top edge to the first element (default margin plus the settings margin). So that the area is not pushed off screen even on a very short display,
    /// the settings margin is only used up to half the screen height minus the default margin (on a normal screen 300 is used in full).
    public static func topInset(visibleFrame: CGRect, topOffset: CGFloat) -> CGFloat {
        let limit = max(0, visibleFrame.height / 2 - topMargin)
        return topMargin + min(max(0, topOffset), limit)
    }

    /// Left x of an element of width w. Screen centre when centred, sideMargin from the right edge at top right, sideMargin from the left edge at top left.
    static func columnX(width w: CGFloat, in frame: CGRect, anchor: BannerPosition) -> CGFloat {
        switch anchor {
        case .topCentre: return (frame.midX - w / 2).rounded()
        case .topRight: return (frame.maxX - sideMargin - w).rounded()
        case .topLeft: return (frame.minX + sideMargin).rounded()
        }
    }

    public static func compute(_ input: Input) -> Output {
        var out = Output()
        let frame = input.visibleFrame
        let width = input.cardWidth
        let anchor = input.anchor
        let x = clamp(columnX(width: width, in: frame, anchor: anchor), frame.minX, frame.maxX - width)
        // Top edge of the next element.
        var top = frame.maxY - topInset(visibleFrame: frame, topOffset: input.topOffset)

        func take(_ height: CGFloat, width w: CGFloat = width) -> CGRect {
            let rect = CGRect(x: columnX(width: w, in: frame, anchor: anchor), y: (top - height).rounded(), width: w, height: height)
            top = rect.minY - gap
            return rect
        }

        if input.missedPill {
            let size = missedPillSize
            out.missedPill = CGRect(x: columnX(width: size.width, in: frame, anchor: anchor), y: (top - size.height).rounded(),
                                    width: size.width, height: size.height)
        }

        // The top area (cards waiting for an answer) is laid out side by side horizontally (decided 2026-12-23).
        // When centred they are arranged about the centre; at top right or top left they grow inwards from that edge (the first card takes the edge).
        // As many as fit go on one row, and the overflow goes to the next. Cards in a row are top-aligned.
        let perRow = decidePerRow(screenWidth: frame.width, cardWidth: width)
        var index = 0
        let heights = input.decideHeights
        while index < heights.count {
            let row = Array(heights[index..<min(index + perRow, heights.count)])
            let rowWidth = CGFloat(row.count) * width + CGFloat(row.count - 1) * gap
            let rowHeight = row.max() ?? 0
            for (slot, height) in row.enumerated() {
                let step = CGFloat(slot) * (width + gap)
                let left: CGFloat
                switch anchor {
                case .topCentre: left = (frame.midX - rowWidth / 2).rounded() + step
                case .topRight: left = columnX(width: width, in: frame, anchor: anchor) - step
                case .topLeft: left = columnX(width: width, in: frame, anchor: anchor) + step
                }
                out.decide.append(CGRect(x: left, y: (top - height).rounded(), width: width, height: height))
            }
            top = (top - rowHeight).rounded() - gap
            index += row.count
        }
        if input.decideMoreRow {
            out.decideMore = take(moreRowHeight, width: min(width, 160))
        }

        for (index, height) in input.feedHeights.enumerated() {
            var rect = take(height)
            rect.origin.x = x
            out.feed.append(rect)
            if index == 0, input.feedHeights.count == 1 {
                // Lay strips behind the front card. Each shows peekStrip further down below the card in front.
                let count = min(input.peekCount, peekScales.count)
                for level in 0..<count {
                    let scale = peekScales[level]
                    let w = (width * scale).rounded()
                    let h = (height * scale).rounded()
                    let bottom = rect.minY - peekStrip * CGFloat(level + 1)
                    out.peeks.append(CGRect(x: (rect.midX - w / 2).rounded(), y: bottom.rounded(), width: w, height: h))
                }
                if count > 0 {
                    top = rect.minY - peekStrip * CGFloat(count) - gap
                }
            }
        }

        if input.footer {
            out.footer = take(footerHeight, width: min(width, 180))
        }
        return shifted(out, by: input.sideOffset, within: frame)
    }

    /// Shifts every element horizontally by the same distance. The distance is clamped so that the cluster they form stays on screen
    /// (clamping each element separately would misalign the top-area rows and the feed column). A cluster wider than the screen is not moved.
    static func shifted(_ out: Output, by offset: CGFloat, within frame: CGRect) -> Output {
        let rects = out.decide + out.feed + out.peeks + [out.decideMore, out.footer, out.missedPill].compactMap { $0 }
        guard offset != 0, let minX = rects.map(\.minX).min(), let maxX = rects.map(\.maxX).max() else { return out }
        let lower = frame.minX - minX, upper = frame.maxX - maxX
        guard lower <= upper else { return out }
        let dx = min(max(offset.rounded(), min(lower, 0)), max(upper, 0))
        guard dx != 0 else { return out }
        func move(_ r: CGRect) -> CGRect { r.offsetBy(dx: dx, dy: 0) }
        var moved = out
        moved.decide = out.decide.map(move)
        moved.feed = out.feed.map(move)
        moved.peeks = out.peeks.map(move)
        moved.decideMore = out.decideMore.map(move)
        moved.footer = out.footer.map(move)
        moved.missedPill = out.missedPill.map(move)
        return moved
    }

    /// The number of top-area cards that can be expanded on screen. Room for the feed (front card, strips, pill) and the "N more" row is reserved first.
    /// So that expanding everything via "N more" does not push the front feed card off the bottom of the screen: that card is assumed to be fully visible, so its time runs.
    /// At least one top-area card is always expanded (questions are not pushed out by the feed).
    public static func decideFitCount(
        visibleFrame: CGRect,
        cardWidth: CGFloat = 400,
        decideHeights: [CGFloat],
        feedHeights: [CGFloat],
        peekCount: Int,
        footer: Bool,
        topOffset: CGFloat = 0
    ) -> Int {
        guard !decideHeights.isEmpty else { return 0 }
        var reserve: CGFloat = 0
        for height in feedHeights { reserve += height + gap }
        if feedHeights.count == 1 { reserve += peekStrip * CGFloat(min(peekCount, peekScales.count)) }
        if footer { reserve += footerHeight + gap }
        let available = visibleFrame.height - topInset(visibleFrame: visibleFrame, topOffset: topOffset) - reserve
        let perRow = decidePerRow(screenWidth: visibleFrame.width, cardWidth: cardWidth)
        // If they all fit, there is no need for an "N more" row.
        if decideRowsHeight(decideHeights, perRow: perRow) <= available { return decideHeights.count }
        // Expanding only some also needs room for the "N more" row. Only as many rows as fit.
        var count = 0
        for n in stride(from: decideHeights.count - 1, through: 1, by: -1) {
            if moreRowHeight + gap + decideRowsHeight(Array(decideHeights.prefix(n)), perRow: perRow) <= available {
                count = n
                break
            }
        }
        return max(1, count)
    }

    /// Number of cards on one top-area row. As many as fit leaving 16pt on each side of the screen (at least 1).
    public static func decidePerRow(screenWidth: CGFloat, cardWidth: CGFloat) -> Int {
        max(1, Int((screenWidth - 32 + gap) / (cardWidth + gap)))
    }

    /// Height taken when the top-area cards are split into rows (including the gaps between rows and the last gap).
    static func decideRowsHeight(_ heights: [CGFloat], perRow: Int) -> CGFloat {
        var total: CGFloat = 0
        var index = 0
        while index < heights.count {
            let row = heights[index..<min(index + perRow, heights.count)]
            total += (row.max() ?? 0) + gap
            index += perRow
        }
        return total
    }

    private static func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
        if hi < lo { return lo }
        return min(max(v, lo), hi)
    }
}
