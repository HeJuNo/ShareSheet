import CoreGraphics
import SwiftUI

/// Zoom and pan of one media page; the offset is clamped so the zoomed media cannot be dragged past its edges.
struct MediaZoom: Equatable {
    static let maxScale: CGFloat = 5

    private(set) var scale: CGFloat = 1
    private(set) var offset: CGSize = .zero
    private var baseScale: CGFloat = 1
    private var baseOffset: CGSize = .zero
    private var isMagnifying = false

    var isZoomed: Bool { scale > 1 }

    /// The zoom in whole percent, e.g. 100 for 1x.
    var percent: Int { Int((scale * 100).rounded()) }

    /// Applies a pinch whose cumulative magnification is `magnification`, keeping `anchor` fixed.
    mutating func magnify(to magnification: CGFloat, anchor: UnitPoint, in size: CGSize, content: CGSize) {
        if !isMagnifying {
            baseOffset = offset
            isMagnifying = true
        }
        let newScale = Self.clamped(baseScale * magnification, to: 1...Self.maxScale)
        let ratio = newScale / baseScale
        let anchorPoint = CGPoint(
            x: (anchor.x - 0.5) * size.width,
            y: (anchor.y - 0.5) * size.height)
        offset = clampedOffset(
            CGSize(
                width: anchorPoint.x * (1 - ratio) + baseOffset.width * ratio,
                height: anchorPoint.y * (1 - ratio) + baseOffset.height * ratio),
            scale: newScale, in: size, content: content)
        scale = newScale
    }

    /// Commits the pinch; a pinch back to 1x recentres the media.
    mutating func endMagnify(in size: CGSize, content: CGSize) {
        if scale <= 1 {
            scale = 1
            offset = .zero
        }
        offset = clampedOffset(offset, scale: scale, in: size, content: content)
        baseScale = scale
        baseOffset = offset
        isMagnifying = false
    }

    /// Pans by the drag translation since the gesture began.
    mutating func drag(by translation: CGSize, in size: CGSize, content: CGSize) {
        guard !isMagnifying else { return }
        offset = clampedOffset(
            CGSize(
                width: baseOffset.width + translation.width,
                height: baseOffset.height + translation.height),
            scale: scale, in: size, content: content)
    }

    /// Commits the drag.
    mutating func endDrag() {
        guard !isMagnifying else { return }
        baseOffset = offset
    }

    /// Steps to `newScale` (accessibility Zoom In / Zoom Out), clamped and centred on the page.
    mutating func setScale(_ newScale: CGFloat, in size: CGSize, content: CGSize) {
        let target = Self.clamped(newScale, to: 1...Self.maxScale)
        if target <= 1 {
            scale = 1
            offset = .zero
        } else {
            let ratio = target / scale
            offset = clampedOffset(
                CGSize(width: offset.width * ratio, height: offset.height * ratio),
                scale: target, in: size, content: content)
            scale = target
        }
        baseScale = scale
        baseOffset = offset
    }

    mutating func reset() {
        scale = 1
        offset = .zero
        baseScale = 1
        baseOffset = .zero
        isMagnifying = false
    }

    // MARK: Clamping

    private static func clamped(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }

    /// Half the excess of the scaled, aspect-fitted media over the page on each axis; zero where the media fits.
    private func clampedOffset(_ candidate: CGSize, scale: CGFloat, in size: CGSize, content: CGSize) -> CGSize {
        guard content.width > 0, content.height > 0, size.width > 0, size.height > 0 else { return candidate }
        let fit = min(size.width / content.width, size.height / content.height)
        let displayed = CGSize(width: content.width * fit * scale, height: content.height * fit * scale)
        let limitX = max(0, (displayed.width - size.width) / 2)
        let limitY = max(0, (displayed.height - size.height) / 2)
        return CGSize(
            width: Self.clamped(candidate.width, to: -limitX...limitX),
            height: Self.clamped(candidate.height, to: -limitY...limitY))
    }
}
