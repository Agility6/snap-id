import SwiftUI
import SnapIDCore
import os

struct PhotoCanvasView: NSViewRepresentable {
    let browser: Browser

    func makeNSView(context: Context) -> Canvas {
        let canvas = Canvas()
        browser.canvas = canvas
        canvas.show(browser.frame)
        return canvas
    }

    func updateNSView(_ view: Canvas, context: Context) {}

    final class Canvas: NSView {
        private let imageLayer = CALayer()
        private let indicator = NSTextField(labelWithString: "")
        private var current: Browser.Frame?
        private var viewport: CanvasViewport?
        private var dragPoint: CGPoint?
        private var detail: CGImage? {
            didSet { crop = nil }
        }
        private var crop: (rect: CGRect, image: CGImage)?
        private var loading: Task<Void, Never>?
        private var failed = false
        private static let log = OSLog(subsystem: "app.snapid.SnapID", category: .pointsOfInterest)
        private let tracing = ProcessInfo.processInfo.environment["SNAPID_AUTOPLAY"] != nil
        private var backingScale: CGFloat { window?.backingScaleFactor ?? 1 }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.masksToBounds = true
            imageLayer.minificationFilter = .trilinear
            layer?.addSublayer(imageLayer)
            indicator.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            indicator.textColor = .white
            indicator.alignment = .center
            indicator.wantsLayer = true
            indicator.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
            indicator.layer?.cornerRadius = 6
            indicator.isHidden = true
            addSubview(indicator)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
            guard let window else {
                show(nil)
                return
            }
            center.addObserver(self, selector: #selector(endFocus), name: NSWindow.didResignKeyNotification, object: window)
            resizeViewport()
        }

        func show(_ frame: Browser.Frame?) {
            let previous = current
            current = frame
            loading?.cancel()
            loading = nil
            detail = nil
            failed = false
            dragPoint = nil
            guard let frame else {
                viewport = nil
                indicator.isHidden = true
                imageLayer.contents = nil
                return
            }
            if previous?.photo.id != frame.photo.id || previous?.preview.pixels != frame.preview.pixels {
                viewport = CanvasViewport(pixels: frame.preview.pixels, orientation: frame.photo.orientation,
                                          bounds: bounds, backingScale: backingScale)
            }
            render()
            let latency = (ProcessInfo.processInfo.systemUptime - frame.requested) * 1000
            os_signpost(.event, log: Self.log, name: "Layer updated", "index=%d elapsed_ms=%.3f", frame.index, latency)
            if tracing {
                let event = "index=\(frame.index) hit=\(frame.hit) layer_ms=\(latency) fps=\(window?.screen?.maximumFramesPerSecond ?? 0)\n"
                FileHandle.standardOutput.write(Data(event.utf8))
            }
        }

        override func layout() {
            super.layout()
            resizeViewport()
        }

        override func viewDidChangeBackingProperties() {
            super.viewDidChangeBackingProperties()
            resizeViewport()
        }

        private func resizeViewport() {
            viewport?.resize(bounds: bounds, backingScale: backingScale)
            render()
        }

        func beginFocus() {
            guard let window, viewport?.isFocusing == false else { return }
            viewport?.beginFocus(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
            render()
        }

        @objc func endFocus() {
            guard viewport?.isFocusing == true else { return }
            viewport?.endFocus()
            render()
        }

        func resetZoom() {
            viewport?.reset()
            render()
        }

        override func magnify(with event: NSEvent) {
            viewport?.magnify(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
            render()
        }

        override func scrollWheel(with event: NSEvent) {
            let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
            viewport?.pan(by: CGSize(width: event.scrollingDeltaX * multiplier, height: -event.scrollingDeltaY * multiplier))
            render()
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if event.clickCount == 2 {
                viewport?.toggleNative(at: point)
                render()
            }
            dragPoint = point
        }

        override func mouseDragged(with event: NSEvent) {
            guard let previous = dragPoint else { return }
            let point = convert(event.locationInWindow, from: nil)
            viewport?.pan(by: CGSize(width: point.x - previous.x, height: point.y - previous.y))
            dragPoint = point
            render()
        }

        override func mouseUp(with event: NSEvent) { dragPoint = nil }

        private func render() {
            guard let viewport, let current else { return }
            let preview = current.preview
            let needsDetail = !viewport.isFit && !preview.isNative &&
                (viewport.isFocusing || viewport.pixelScale * preview.pixels.width > CGFloat(preview.image.width))
            if !needsDetail {
                loading?.cancel()
                loading = nil
                detail = nil
                failed = false
            } else if detail == nil && loading == nil && !failed {
                loadDetail(current)
            }
            if let detail {
                let visible = viewport.visiblePixels
                if !visible.isEmpty, crop?.rect.contains(visible) != true {
                    // Leave room for small pans without uploading the entire native bitmap.
                    let rect = visible.insetBy(dx: -visible.width / 8, dy: -visible.height / 8)
                        .integral.intersection(CGRect(origin: .zero, size: preview.pixels))
                    crop = detail.cropping(to: rect).map { (rect, $0) }
                }
            }
            let region = crop?.rect ?? CGRect(origin: .zero, size: preview.pixels)
            let geometry = viewport.layerGeometry(for: region)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.setAffineTransform(viewport.transform)
            imageLayer.bounds = CGRect(origin: .zero, size: geometry.size)
            imageLayer.position = geometry.center
            imageLayer.contents = crop?.image ?? detail ?? preview.image
            CATransaction.commit()
            indicator.isHidden = viewport.isFit
            if !viewport.isFit {
                let suffix = failed ? " · 仅预览" : (loading == nil ? "" : " · 加载中")
                let text = "\(Int((100 * viewport.pixelScale).rounded()))%\(suffix)"
                if indicator.stringValue != text { indicator.stringValue = text }
                indicator.frame = CGRect(x: 14, y: 14, width: suffix.isEmpty ? 62 : 118, height: 22)
            }
        }

        private func loadDetail(_ frame: Browser.Frame) {
            let start = ProcessInfo.processInfo.systemUptime
            loading = Task { [weak self] in
                do {
                    let submitted = ProcessInfo.processInfo.systemUptime
                    let image = try await frame.cache.fullResolution(at: frame.index)
                    let ready = ProcessInfo.processInfo.systemUptime
                    guard !Task.isCancelled, let self, current?.photo.id == frame.photo.id else { return }
                    loading = nil
                    detail = image
                    render()
                    let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                    os_signpost(.event, log: Self.log, name: "Full resolution", "index=%d elapsed_ms=%.3f", frame.index, ms)
                    if tracing {
                        let event = "index=\(frame.index) full_layer_ms=\(ms) submit_ms=\((submitted - start) * 1000) "
                            + "wait_ms=\((ready - submitted) * 1000) draw_ms=\(ms - (ready - start) * 1000) "
                            + "width=\(image.width) height=\(image.height)\n"
                        FileHandle.standardOutput.write(Data(event.utf8))
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    loading = nil
                    failed = true
                    render()
                }
            }
        }
    }
}
