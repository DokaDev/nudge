import CoreGraphics
import Testing
@testable import NotifierCore

@Suite("Panel position")
struct PanelGeometryTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let toast = CGSize(width: 200, height: 32)

    @Test("The banner is at the top centre of visibleFrame")
    func bannerCentred() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 875) // excluding the 25 menu bar
        let origin = PanelGeometry.bannerOrigin(size: CGSize(width: 520, height: 110), visibleFrame: visible, topMargin: 8)
        #expect(origin.x == 460)
        #expect(origin.y == CGFloat(875 - 8 - 110))
    }

    @Test("On a secondary screen (negative coordinates) it is also centred on that screen")
    func bannerOnSecondaryScreen() {
        let visible = CGRect(x: -1920, y: 100, width: 1920, height: 1055)
        let origin = PanelGeometry.bannerOrigin(size: CGSize(width: 520, height: 100), visibleFrame: visible, topMargin: 8)
        #expect(origin.x == CGFloat(-1920 + 700))
        #expect(origin.y == CGFloat(100 + 1055 - 8 - 100))
    }

    @Test("The cursor toast is below and to the right of the cursor (+18, -18)")
    func cursorDefault() {
        let origin = PanelGeometry.cursorToastOrigin(mouse: CGPoint(x: 500, y: 500), size: toast, bounds: screen)
        #expect(origin.x == 518)
        #expect(origin.y == CGFloat(500 - 18 - 32))
    }

    @Test("At the right edge, flip to the left of the cursor")
    func cursorFoldsLeft() {
        let origin = PanelGeometry.cursorToastOrigin(mouse: CGPoint(x: 1400, y: 500), size: toast, bounds: screen)
        #expect(origin.x == CGFloat(1400 - 18 - 200))
        #expect(origin.x + toast.width <= screen.maxX)
    }

    @Test("At the bottom edge, flip above the cursor")
    func cursorFoldsUp() {
        let origin = PanelGeometry.cursorToastOrigin(mouse: CGPoint(x: 500, y: 20), size: toast, bounds: screen)
        #expect(origin.y == CGFloat(20 + 18))
    }

    @Test("In the bottom-right corner, go to the top left")
    func cursorCorner() {
        let origin = PanelGeometry.cursorToastOrigin(mouse: CGPoint(x: 1439, y: 1), size: toast, bounds: screen)
        #expect(origin.x == CGFloat(1439 - 18 - 200))
        #expect(origin.y == CGFloat(1 + 18))
    }

    @Test("Never spills off screen from any position", arguments: [
        CGPoint(x: 0, y: 0), CGPoint(x: 1440, y: 900), CGPoint(x: 0, y: 900), CGPoint(x: 1440, y: 0),
        CGPoint(x: 720, y: 899), CGPoint(x: 5, y: 450),
    ])
    func alwaysInside(mouse: CGPoint) {
        let origin = PanelGeometry.cursorToastOrigin(mouse: mouse, size: toast, bounds: screen)
        #expect(origin.x >= screen.minX)
        #expect(origin.y >= screen.minY)
        #expect(origin.x + toast.width <= screen.maxX)
        #expect(origin.y + toast.height <= screen.maxY)
    }

    @Test("The starting position when sliding in is above")
    func slideIn() {
        let start = PanelGeometry.slideInStart(final: CGPoint(x: 10, y: 100), distance: 14)
        #expect(start == CGPoint(x: 10, y: 114))
    }
}

@Suite("Cursor toast stack position")
struct CursorStackGeometryTests {
    private let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    private let toast = CGSize(width: 200, height: 40)

    @Test("With one toast, it is where the old cursor toast was", arguments: [
        CGPoint(x: 500, y: 500), CGPoint(x: 1400, y: 500), CGPoint(x: 500, y: 20), CGPoint(x: 1439, y: 1),
        CGPoint(x: 0, y: 900),
    ])
    func singleMatchesLegacy(mouse: CGPoint) {
        let stacked = PanelGeometry.cursorStackOrigins(mouse: mouse, sizes: [toast], bounds: screen)
        #expect(stacked == [PanelGeometry.cursorToastOrigin(mouse: mouse, size: toast, bounds: screen)])
    }

    @Test("Stacks downwards with 6pt gaps, newest at the bottom")
    func stacksDown() {
        let origins = PanelGeometry.cursorStackOrigins(
            mouse: CGPoint(x: 500, y: 600), sizes: [toast, toast, toast], bounds: screen)
        #expect(origins.map(\.x) == [CGFloat](repeating: 518, count: 3))
        let expected: [CGFloat] = [542, 496, 450] // 600 - 18 - 40, then 46 each going down
        #expect(origins.map(\.y) == expected)
    }

    @Test("If there is not enough room below, it grows above the cursor (the earlier one stays near the cursor)")
    func growsUpNearBottom() {
        // The room below, 100 - 18 = 82, is not enough for two (86).
        let origins = PanelGeometry.cursorStackOrigins(
            mouse: CGPoint(x: 500, y: 100), sizes: [toast, toast], bounds: screen)
        let expected: [CGFloat] = [118, 164] // 100 + 18, then 46 above that
        #expect(origins.map(\.y) == expected)
    }

    @Test("If there is not enough room above or below, stack towards the larger side and push the whole column on screen")
    func clampsWholeColumn() {
        let short = CGRect(x: 0, y: 0, width: 1440, height: 150)
        let sizes = Array(repeating: toast, count: 4) // height 178
        let origins = PanelGeometry.cursorStackOrigins(mouse: CGPoint(x: 500, y: 100), sizes: sizes, bounds: short)
        // The 82 below is larger than the 32 above, so stack downwards and push it to touch the bottom. The gaps are unchanged.
        #expect(origins.last?.y == 0)
        for pair in zip(origins, origins.dropFirst()) {
            #expect(pair.0.y - pair.1.y == CGFloat(46))
        }
    }

    @Test("If it spills off the right, flip to the left and align the right edges")
    func foldsLeftAlignedRight() {
        let wide = CGSize(width: 300, height: 40)
        let origins = PanelGeometry.cursorStackOrigins(
            mouse: CGPoint(x: 1300, y: 600), sizes: [toast, wide], bounds: screen)
        #expect(origins[0].x + toast.width == CGFloat(1282))
        #expect(origins[1].x + wide.width == CGFloat(1282))
    }

    @Test("Four toasts never spill off screen anywhere", arguments: [
        CGPoint(x: 0, y: 0), CGPoint(x: 1440, y: 900), CGPoint(x: 0, y: 900), CGPoint(x: 1440, y: 0),
        CGPoint(x: 720, y: 450), CGPoint(x: 720, y: 120),
    ])
    func alwaysInside(mouse: CGPoint) {
        let origins = PanelGeometry.cursorStackOrigins(mouse: mouse, sizes: Array(repeating: toast, count: 4), bounds: screen)
        #expect(origins.count == 4)
        for origin in origins {
            #expect(origin.x >= screen.minX && origin.x + toast.width <= screen.maxX)
            #expect(origin.y >= screen.minY && origin.y + toast.height <= screen.maxY)
        }
    }

    /// Height of a full column (4 toasts): 40 * 4 + 6 * 3.
    private let fullHeight: CGFloat = 178

    @Test("When one more is added while stacking downwards and there is not enough room below, move up just once, and do not come back down when one is removed")
    func noFlipFlopOnCountChange() {
        let mouse = CGPoint(x: 500, y: 100) // 82 of room below
        let one = PanelGeometry.cursorStack(mouse: mouse, sizes: [toast], bounds: screen, returnDownHeight: fullHeight)
        #expect(one.growsDown)
        let two = PanelGeometry.cursorStack(
            mouse: mouse, sizes: [toast, toast], bounds: screen,
            previousGrowsDown: one.growsDown, returnDownHeight: fullHeight)
        #expect(!two.growsDown)
        // Stays above even when the first disappears and only one remains.
        let back = PanelGeometry.cursorStack(
            mouse: mouse, sizes: [toast], bounds: screen,
            previousGrowsDown: two.growsDown, returnDownHeight: fullHeight)
        #expect(!back.growsDown)
        #expect(back.origins == [CGPoint(x: 518, y: 118)])
    }

    @Test("The direction does not waver when the mouse moves to and fro near the boundary")
    func hysteresisOnMouseMove() {
        let four = Array(repeating: toast, count: 4)
        // While stacking downwards, go up if the room below is 1pt short of the column.
        let flipY = 18 + fullHeight - 1
        let up = PanelGeometry.cursorStack(
            mouse: CGPoint(x: 500, y: flipY), sizes: four, bounds: screen,
            previousGrowsDown: true, returnDownHeight: fullHeight)
        #expect(!up.growsDown)
        // Coming back up a few pt stays above while within the slack (24).
        for y in stride(from: flipY, through: flipY + 20, by: 4) {
            let r = PanelGeometry.cursorStack(
                mouse: CGPoint(x: 500, y: y), sizes: four, bounds: screen,
                previousGrowsDown: false, returnDownHeight: fullHeight)
            #expect(!r.growsDown)
        }
        // Once it rises beyond the slack, stack downwards again.
        let down = PanelGeometry.cursorStack(
            mouse: CGPoint(x: 500, y: 18 + fullHeight + 24), sizes: four, bounds: screen,
            previousGrowsDown: false, returnDownHeight: fullHeight)
        #expect(down.growsDown)
    }

    @Test("While stacking upwards, go down if there is not enough room above")
    func upToDownNearTop() {
        let r = PanelGeometry.cursorStack(
            mouse: CGPoint(x: 500, y: 880), sizes: [toast, toast], bounds: screen,
            previousGrowsDown: false, returnDownHeight: fullHeight)
        #expect(r.growsDown)
    }

    @Test("An empty list gives an empty result")
    func empty() {
        #expect(PanelGeometry.cursorStackOrigins(mouse: .zero, sizes: [], bounds: screen).isEmpty)
    }
}
