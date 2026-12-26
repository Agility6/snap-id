import CoreGraphics
import ImageIO

/// Geometry for a centered image layer in a nonflipped view.
public struct CanvasViewport {
    private struct Zoom {
        let scale: CGFloat
        var offset: CGSize
    }

    private let pixels: CGSize
    private let oriented: CGSize
    public let transform: CGAffineTransform
    private var bounds: CGRect
    private var backingScale: CGFloat

    // Offsets are in oriented image pixels relative to the view center.
    // A temporary focus leaves the persistent zoom (nil for fit) untouched.
    private var zoom: Zoom?
    private var focusOffset: CGSize?

    public init(pixels: CGSize, orientation: CGImagePropertyOrientation, bounds: CGRect, backingScale: CGFloat) {
        self.pixels = pixels
        self.bounds = bounds
        self.backingScale = backingScale
        transform = orientation.canvasTransform
        oriented = transform.a == 0 ? CGSize(width: pixels.height, height: pixels.width) : pixels
    }

    public var isFocusing: Bool { focusOffset != nil }
    public var isFit: Bool { !isFocusing && zoom == nil }
    public var pixelScale: CGFloat { isFocusing ? 1 : zoom?.scale ?? fitScale }

    private var fitScale: CGFloat {
        guard !bounds.isEmpty, oriented.width > 0, oriented.height > 0 else { return 0 }
        return min(bounds.width / oriented.width, bounds.height / oriented.height) * backingScale
    }

    private var pointsPerPixel: CGFloat { backingScale > 0 ? pixelScale / backingScale : 0 }
    private var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    private var offset: CGSize { focusOffset ?? zoom?.offset ?? .zero }

    public var layerSize: CGSize {
        CGSize(width: pixels.width * pointsPerPixel, height: pixels.height * pointsPerPixel)
    }

    public var layerCenter: CGPoint {
        CGPoint(x: center.x + offset.width * pointsPerPixel, y: center.y + offset.height * pointsPerPixel)
    }

    /// Align a native bitmap's edges to the backing grid without rounding the accumulated pan.
    public var drawingCenter: CGPoint {
        let point = layerCenter
        guard pixelScale == 1, backingScale > 0 else { return point }
        func align(_ coordinate: CGFloat, pixels: CGFloat) -> CGFloat {
            let edge = coordinate * backingScale - pixels / 2
            return (edge.rounded() + pixels / 2) / backingScale
        }
        return CGPoint(x: align(point.x, pixels: oriented.width), y: align(point.y, pixels: oriented.height))
    }

    /// Source rectangle for CGImage.cropping(to:), whose origin is the upper left.
    public var visiblePixels: CGRect {
        guard pointsPerPixel > 0, !bounds.isEmpty else { return .zero }
        let local = bounds.offsetBy(dx: -drawingCenter.x, dy: -drawingCenter.y)
            .applying(transform.inverted())
        let rect = CGRect(x: pixels.width / 2 + local.minX / pointsPerPixel,
                          y: pixels.height / 2 - local.maxY / pointsPerPixel,
                          width: local.width / pointsPerPixel, height: local.height / pointsPerPixel)
        return rect.integral.intersection(CGRect(origin: .zero, size: pixels))
    }

    public func layerGeometry(for crop: CGRect) -> (size: CGSize, center: CGPoint) {
        let delta = CGPoint(x: crop.midX - pixels.width / 2, y: pixels.height / 2 - crop.midY)
            .applying(transform)
        let size = CGSize(width: crop.width * pointsPerPixel, height: crop.height * pointsPerPixel)
        return (size, CGPoint(x: drawingCenter.x + delta.x * pointsPerPixel,
                              y: drawingCenter.y + delta.y * pointsPerPixel))
    }

    /// Continuous coordinates in the unrotated image, measured from its lower left.
    public func imagePoint(at point: CGPoint) -> CGPoint {
        guard pointsPerPixel > 0 else { return .zero }
        let relative = CGPoint(x: (point.x - layerCenter.x) / pointsPerPixel,
                               y: (point.y - layerCenter.y) / pointsPerPixel).applying(transform.inverted())
        return CGPoint(x: pixels.width / 2 + relative.x, y: pixels.height / 2 + relative.y)
    }

    public mutating func resize(bounds: CGRect, backingScale: CGFloat) {
        guard self.bounds != bounds || self.backingScale != backingScale else { return }
        self.bounds = bounds
        self.backingScale = backingScale
        guard fitScale > 0 else { return }
        if let zoom {
            self.zoom = zoom.scale <= fitScale ? nil : Zoom(scale: zoom.scale, offset: clamped(zoom.offset, at: zoom.scale))
        }
        if let focusOffset { self.focusOffset = clamped(focusOffset, at: 1) }
    }

    public mutating func magnify(by factor: CGFloat, at point: CGPoint) {
        guard !isFocusing, fitScale > 0, factor.isFinite, factor > 0 else { return }
        let scale = min(pixelScale * factor, max(4, fitScale * 4))
        guard scale > fitScale else { return reset() }
        let target = anchoredOffset(at: point, scale: scale)
        // Keep the cursor anchored even on an axis with margins. Zooming out
        // must still converge to the centered fit without enlarging those margins.
        let limit = 0.5 * (1 - fitScale / scale)
        let x = oriented.width * limit
        let y = oriented.height * limit
        zoom = Zoom(scale: scale, offset: CGSize(width: min(x, max(-x, target.width)),
                                               height: min(y, max(-y, target.height))))
    }

    public mutating func pan(by delta: CGSize) {
        guard !isFit, pointsPerPixel > 0 else { return }
        let target = CGSize(width: offset.width + delta.width / pointsPerPixel,
                            height: offset.height + delta.height / pointsPerPixel)
        let next = clamped(target, at: pixelScale, allowing: offset)
        if isFocusing { focusOffset = next } else { zoom?.offset = next }
    }

    public mutating func toggleNative(at point: CGPoint) {
        guard !isFocusing, pointsPerPixel > 0 else { return }
        guard isFit else { return reset() }
        zoom = Zoom(scale: 1, offset: anchoredOffset(at: point, scale: 1))
    }

    public mutating func beginFocus(at point: CGPoint) {
        guard !isFocusing, pointsPerPixel > 0 else { return }
        focusOffset = anchoredOffset(at: point, scale: 1)
    }

    public mutating func endFocus() {
        focusOffset = nil
    }

    public mutating func reset() {
        zoom = nil
        focusOffset = nil
    }

    private func anchoredOffset(at point: CGPoint, scale: CGFloat) -> CGSize {
        guard bounds.contains(point) else { return offset }
        let raw = imagePoint(at: point)
        guard (0...pixels.width).contains(raw.x), (0...pixels.height).contains(raw.y) else { return offset }
        let change = backingScale / scale - 1 / pointsPerPixel
        return CGSize(width: offset.width + (point.x - center.x) * change,
                      height: offset.height + (point.y - center.y) * change)
    }

    private func clamped(_ target: CGSize, at scale: CGFloat, allowing previous: CGSize = .zero) -> CGSize {
        func clamp(_ value: CGFloat, _ prior: CGFloat, pixels: CGFloat, points: CGFloat) -> CGFloat {
            let limit = max(0, (pixels - points * backingScale / scale) / 2)
            // Zooming near a letterbox edge can retain a margin. Panning can only shrink it.
            let lower = min(-limit, prior)
            let upper = max(limit, prior)
            return min(upper, max(lower, value))
        }
        return CGSize(width: clamp(target.width, previous.width, pixels: oriented.width, points: bounds.width),
                      height: clamp(target.height, previous.height, pixels: oriented.height, points: bounds.height))
    }
}

private extension CGImagePropertyOrientation {
    var canvasTransform: CGAffineTransform {
        switch self {
        case .up: .identity
        case .upMirrored: CGAffineTransform(scaleX: -1, y: 1)
        case .down: CGAffineTransform(scaleX: -1, y: -1)
        case .downMirrored: CGAffineTransform(scaleX: 1, y: -1)
        case .left: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        case .right: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case .leftMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 0, ty: 0)
        case .rightMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        @unknown default: .identity
        }
    }
}
