import CoreGraphics
import ImageIO
import SnapIDCore
import Testing

struct CanvasViewportTests {
    private let pixels = CGSize(width: 4000, height: 2000)
    private let square = CGRect(x: 50, y: 100, width: 1000, height: 1000)
    private let center = CGPoint(x: 550, y: 600)
    private let cursor = CGPoint(x: 650, y: 550)

    @Test func allOrientationsMapTheSameViewPointToRawPixels() {
        let expected: [(CGImagePropertyOrientation, CGPoint)] = [
            (.up, CGPoint(x: 2400, y: 800)), (.upMirrored, CGPoint(x: 1600, y: 800)),
            (.down, CGPoint(x: 1600, y: 1200)), (.downMirrored, CGPoint(x: 2400, y: 1200)),
            (.left, CGPoint(x: 1800, y: 600)), (.right, CGPoint(x: 2200, y: 1400)),
            (.leftMirrored, CGPoint(x: 2200, y: 600)), (.rightMirrored, CGPoint(x: 1800, y: 1400)),
        ]
        for (orientation, pixel) in expected {
            var view = CanvasViewport(pixels: pixels, orientation: orientation, bounds: square, backingScale: 2)
            #expect(view.isFit)
            #expect(view.layerSize == CGSize(width: 1000, height: 500))
            #expect(view.layerCenter == center)
            #expect(view.pixelScale == 0.5)
            #expect(view.imagePoint(at: cursor) == pixel)
            view.beginFocus(at: cursor)
            #expect(view.pixelScale == 1)
            #expect(view.layerSize == CGSize(width: 2000, height: 1000))
            #expect(view.imagePoint(at: cursor) == pixel)
            view.endFocus()
            #expect(view.isFit)
        }
    }

    @Test func nativePortraitAlignsOddAndEvenEdgesWithoutLosingSubpixelMovement() {
        var view = CanvasViewport(pixels: CGSize(width: 6049, height: 4032), orientation: .right,
                                  bounds: square, backingScale: 2)
        view.beginFocus(at: CGPoint(x: 604.34, y: 570.67))
        let initial = view.layerCenter
        for _ in 0..<10 {
            let point = view.drawingCenter
            let x = point.x * 2 - 4032.0 / 2
            let y = point.y * 2 - 6049.0 / 2
            #expect(x == x.rounded())
            #expect(y == y.rounded())
            #expect(abs(point.x - view.layerCenter.x) <= 0.25)
            #expect(abs(point.y - view.layerCenter.y) <= 0.25)
            view.pan(by: CGSize(width: 0.1, height: -0.1))
        }
        #expect(abs(view.layerCenter.x - initial.x - 1) < 0.000001)
        #expect(abs(view.layerCenter.y - initial.y + 1) < 0.000001)
    }

    @Test func nativeToggleWorksEvenWhenFitEnlargesASmallPreview() {
        var view = CanvasViewport(pixels: CGSize(width: 1200, height: 800), orientation: .up,
                                  bounds: square, backingScale: 2)
        #expect(view.pixelScale > 1)
        let pixel = view.imagePoint(at: cursor)
        view.toggleNative(at: cursor)
        #expect(view.pixelScale == 1)
        #expect(!view.isFocusing)
        #expect(view.imagePoint(at: cursor) == pixel)
        view.toggleNative(at: cursor)
        #expect(view.isFit)
    }

    @Test func cursorOutsideZoomedCanvasKeepsTheCurrentCenterDuringFocus() {
        var view = CanvasViewport(pixels: pixels, orientation: .up, bounds: square, backingScale: 2)
        view.magnify(by: 4, at: center)
        view.pan(by: CGSize(width: 10, height: 20))
        let pixel = view.imagePoint(at: center)
        view.beginFocus(at: CGPoint(x: 1100, y: 600))
        #expect(view.imagePoint(at: center) == pixel)
    }

    @Test func nativeCropUsesTopLeftAndKeepsTheSamePixelsUnderTheCursor() {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
        for value: UInt32 in 1...8 {
            let orientation = CGImagePropertyOrientation(rawValue: value)!
            var view = CanvasViewport(pixels: CGSize(width: 6048, height: 4032), orientation: orientation,
                                      bounds: bounds, backingScale: 2)
            view.beginFocus(at: CGPoint(x: 400, y: 300))
            view.pan(by: CGSize(width: 123, height: 77))
            let rect = view.visiblePixels
            if orientation == .up {
                #expect(rect == CGRect(x: 1978, y: 1570, width: 1600, height: 1200))
            }
            let visible = view.layerGeometry(for: rect)
            #expect(visible.center == CGPoint(x: 400, y: 300))
            #expect(visible.size == (value > 4 ? CGSize(width: 600, height: 800) : bounds.size))
            let crop = rect.insetBy(dx: -50, dy: -80)
            view.pan(by: CGSize(width: -12, height: 18))
            #expect(crop.contains(view.visiblePixels))
            let layer = view.layerGeometry(for: crop)
            #expect(layer.center == CGPoint(x: 388, y: 318))
            let pixel = view.imagePoint(at: cursor)
            let delta = CGPoint(x: (pixel.x - crop.midX) / 2, y: (pixel.y - 4032 + crop.midY) / 2)
                .applying(view.transform)
            #expect(CGPoint(x: layer.center.x + delta.x, y: layer.center.y + delta.y) == cursor)
        }
    }

    @Test func nativeCropClipsAtPhotoEdges() {
        var view = CanvasViewport(pixels: pixels, orientation: .up, bounds: square, backingScale: 2)
        view.beginFocus(at: CGPoint(x: 50, y: 350))
        #expect(view.visiblePixels == CGRect(x: 0, y: 500, width: 2000, height: 1500))
        #expect(view.layerGeometry(for: view.visiblePixels).center == CGPoint(x: 550, y: 725))
    }

    @Test func portraitFitAndPanUseTheDisplayedAxes() {
        let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        var view = CanvasViewport(pixels: pixels, orientation: .right, bounds: bounds, backingScale: 2)
        #expect(view.layerSize == CGSize(width: 800, height: 400))
        #expect(view.layerSize.applying(view.transform) == CGSize(width: 400, height: -800))
        view.pan(by: CGSize(width: 500, height: -500))
        #expect(view.layerCenter == CGPoint(x: 500, y: 400))
        view.magnify(by: 2, at: view.layerCenter)
        view.pan(by: CGSize(width: 900, height: -900))
        #expect(view.layerCenter == CGPoint(x: 500, y: 0))
        view.pan(by: CGSize(width: -900, height: 900))
        #expect(view.layerCenter == CGPoint(x: 500, y: 800))
    }

    @Test func partialPinchKeepsTheCursorAnchoredAcrossMargins() {
        var view = CanvasViewport(pixels: pixels, orientation: .up, bounds: square, backingScale: 2)
        view.magnify(by: 1.25, at: cursor)
        #expect(view.imagePoint(at: cursor) == CGPoint(x: 2400, y: 800))
        view.magnify(by: 0.8, at: cursor)
        #expect(view.isFit)
        #expect(view.layerCenter == center)
    }

    @Test func pinchIsMultiplicativeAndBounded() {
        var view = CanvasViewport(pixels: pixels, orientation: .up, bounds: square, backingScale: 2)
        view.magnify(by: 4, at: cursor)
        #expect(view.pixelScale == 2)
        #expect(view.imagePoint(at: cursor) == CGPoint(x: 2400, y: 800))
        view.magnify(by: 1.5, at: cursor)
        #expect(view.pixelScale == 3)
        #expect(view.imagePoint(at: cursor) == CGPoint(x: 2400, y: 800))
        view.magnify(by: 100, at: cursor)
        #expect(view.pixelScale == 4)
        view.magnify(by: 0.01, at: cursor)
        #expect(view.isFit)
        #expect(view.layerCenter == center)
    }

    @Test func focusPreservesPersistentZoomAndPanAcrossKeyRepeats() {
        var view = CanvasViewport(pixels: pixels, orientation: .leftMirrored, bounds: square, backingScale: 2)
        view.magnify(by: 4, at: center)
        view.pan(by: CGSize(width: 100, height: 200))
        let pixel = view.imagePoint(at: cursor)
        view.beginFocus(at: cursor)
        view.beginFocus(at: center)
        #expect(view.isFocusing)
        #expect(view.pixelScale == 1)
        #expect(view.imagePoint(at: cursor) == pixel)
        view.pan(by: CGSize(width: 0, height: 300))
        #expect(view.imagePoint(at: cursor) != pixel)
        view.endFocus()
        view.endFocus()
        #expect(!view.isFocusing)
        #expect(view.pixelScale == 2)
        #expect(view.layerCenter == CGPoint(x: 650, y: 800))
        view.beginFocus(at: cursor)
        view.reset()
        view.endFocus()
        #expect(view.isFit)
        #expect(view.layerCenter == center)
    }

    @Test func letterboxFocusUsesViewCenterWhileImageEdgesStayUnderCursor() {
        var view = CanvasViewport(pixels: pixels, orientation: .up, bounds: square, backingScale: 1)
        view.beginFocus(at: CGPoint(x: 700, y: 200))
        #expect(view.layerCenter == center)
        #expect(view.layerSize == pixels)
        view.endFocus()
        let edge = CGPoint(x: 800, y: 850)
        view.beginFocus(at: edge)
        #expect(view.imagePoint(at: edge) == CGPoint(x: 3000, y: 2000))
        view.pan(by: CGSize(width: 20, height: -10))
        #expect(view.imagePoint(at: edge) == CGPoint(x: 2980, y: 2000))
    }

    @Test func resizeKeepsNativeScaleAndCenterPixelAndRefitsAsNeeded() {
        var view = CanvasViewport(pixels: pixels, orientation: .left, bounds: .zero, backingScale: 2)
        #expect(view.layerSize == .zero)
        view.resize(bounds: square, backingScale: 2)
        #expect(view.pixelScale == 0.5)
        view.magnify(by: 4, at: center)
        view.pan(by: CGSize(width: 50, height: 100))
        let pixel = view.imagePoint(at: center)
        view.beginFocus(at: center)
        view.resize(bounds: CGRect(x: 0, y: 0, width: 800, height: 600), backingScale: 1)
        #expect(view.pixelScale == 1)
        #expect(view.imagePoint(at: CGPoint(x: 400, y: 300)) == pixel)
        view.endFocus()
        #expect(view.pixelScale == 2)
        #expect(view.imagePoint(at: CGPoint(x: 400, y: 300)) == pixel)
        view.resize(bounds: CGRect(x: 0, y: 0, width: 3000, height: 5000), backingScale: 2)
        #expect(view.isFit)
        #expect(view.pixelScale == 2.5)
        view.beginFocus(at: view.layerCenter)
        #expect(view.pixelScale == 1)
        view.endFocus()
        #expect(view.pixelScale == 2.5)
    }
}
