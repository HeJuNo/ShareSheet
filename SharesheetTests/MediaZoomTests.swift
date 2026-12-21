import CoreGraphics
import SwiftUI
import Testing

@testable import Sharesheet

struct MediaZoomTests {
    private let page = CGSize(width: 400, height: 800)
    private let square = CGSize(width: 400, height: 400)
    private let wide = CGSize(width: 800, height: 400)

    @Test func pinchZoomsAroundTheAnchor() {
        var zoom = MediaZoom()
        zoom.magnify(to: 2, anchor: UnitPoint(x: 1, y: 0.5), in: page, content: square)
        #expect(zoom.scale == 2)
        // The square fills the page width; at 2x it is 800 wide, so the pan limit is (800 - 400) / 2.
        #expect(zoom.offset == CGSize(width: -200, height: 0))
        zoom.endMagnify(in: page, content: square)
        #expect(zoom.isZoomed)
    }

    @Test func scaleIsClampedToTheRange() {
        var zoom = MediaZoom()
        zoom.magnify(to: 10, anchor: .center, in: page, content: square)
        #expect(zoom.scale == MediaZoom.maxScale)
        zoom.endMagnify(in: page, content: square)
        zoom.magnify(to: 0.1, anchor: .center, in: page, content: square)
        #expect(zoom.scale == 1)
        zoom.endMagnify(in: page, content: square)
        #expect(zoom.offset == .zero)
        #expect(!zoom.isZoomed)
    }

    @Test func dragStaysInsideTheMediaEdges() {
        var zoom = MediaZoom()
        zoom.magnify(to: 2, anchor: .center, in: page, content: square)
        zoom.endMagnify(in: page, content: square)
        zoom.drag(by: CGSize(width: 1000, height: 1000), in: page, content: square)
        #expect(zoom.offset == CGSize(width: 200, height: 0))
        zoom.drag(by: CGSize(width: -1000, height: -1000), in: page, content: square)
        #expect(zoom.offset == CGSize(width: -200, height: 0))
        zoom.endDrag()
    }

    @Test func letterboxedMediaClampsToItsDisplayedRect() {
        var zoom = MediaZoom()
        // A 2:1 image fits the 400-wide page at 400x200, so at 2x it is 800x400: only the x axis can pan.
        zoom.magnify(to: 2, anchor: .center, in: page, content: wide)
        zoom.endMagnify(in: page, content: wide)
        zoom.drag(by: CGSize(width: 1000, height: 1000), in: page, content: wide)
        #expect(zoom.offset == CGSize(width: 200, height: 0))
    }

    @Test func dragIsZeroWhileUnzoomed() {
        var zoom = MediaZoom()
        zoom.drag(by: CGSize(width: 50, height: 50), in: page, content: square)
        #expect(zoom.offset == .zero)
    }

    @Test func setScaleStepsAndClamps() {
        var zoom = MediaZoom()
        zoom.setScale(2, in: page, content: square)
        #expect(zoom.scale == 2)
        zoom.setScale(20, in: page, content: square)
        #expect(zoom.scale == MediaZoom.maxScale)
        zoom.setScale(1, in: page, content: square)
        #expect(zoom.scale == 1 && zoom.offset == .zero && !zoom.isZoomed)
    }

    @Test func resetClearsEverything() {
        var zoom = MediaZoom()
        zoom.magnify(to: 3, anchor: UnitPoint(x: 0.25, y: 0.75), in: page, content: square)
        zoom.endMagnify(in: page, content: square)
        zoom.reset()
        #expect(zoom == MediaZoom())
        #expect(zoom.percent == 100)
    }

    @Test func dragDuringPinchIsIgnored() {
        var zoom = MediaZoom()
        zoom.magnify(to: 2, anchor: .center, in: page, content: square)
        zoom.endMagnify(in: page, content: square)
        zoom.magnify(to: 2.5, anchor: .center, in: page, content: square)
        let offsetInPinch = zoom.offset
        zoom.drag(by: CGSize(width: 500, height: 0), in: page, content: square)
        #expect(zoom.offset == offsetInPinch)
        zoom.endDrag()
        #expect(zoom.offset == offsetInPinch)
        zoom.endMagnify(in: page, content: square)
        zoom.drag(by: CGSize(width: 100, height: 0), in: page, content: square)
        #expect(zoom.offset == CGSize(width: 100, height: 0))
    }

    @Test func pinchStartsFromTheDraggedOffset() {
        var zoom = MediaZoom()
        zoom.magnify(to: 2, anchor: .center, in: page, content: square)
        zoom.endMagnify(in: page, content: square)
        zoom.drag(by: CGSize(width: 50, height: 0), in: page, content: square)
        zoom.magnify(to: 1, anchor: .center, in: page, content: square)
        #expect(zoom.offset == CGSize(width: 50, height: 0))
        zoom.endMagnify(in: page, content: square)
    }
}
