#if os(iOS)
import SwiftUI
import UIKit

/// The editor picture's zoom and pan on iOS (#46 spike, 2026-12-11): UIKit's
/// own scroll view does the gesture work, the way Photos does: the pinch
/// about the fingers, two-finger travel, the rubber band past the edges and
/// the scale limits, momentum after a pan, and the settle when the fingers
/// lift. None of that is ours to build any more.
///
/// The scroll view holds nothing visible. It zooms an empty stand-in the
/// size of the fitted picture, and every change it makes is reported as a
/// `PhotoZoom` scale and pan. The editor goes on drawing the picture itself,
/// at its zoomed size rather than scaled up as a layer, so it stays sharp
/// and the mask, text and crop handles over it stay the same size. The same
/// `PhotoZoomGeometry` maps pane points to picture points as before.
///
/// It sits under the picture in the pane. The picture's own image lets
/// touches through to it; the handles drawn over the picture still take
/// their own.
///
/// Changes made outside a gesture (double tap, the 1:1 button, Fit, a new
/// pane size) arrive as a `zoom` that differs from the scroll view's own,
/// and are set on it without animation: the editor animates the picture.
struct PictureZoomScroller: UIViewRepresentable {
    let geometry: PhotoZoomGeometry
    let zoom: PhotoZoom
    /// Off while the crop frame owns the pinch.
    var pinchEnabled: Bool
    /// Off at fit (a drag there belongs to the pager) and while a tool or a
    /// handle owns the finger.
    var panEnabled: Bool
    /// The new scale and pan, and the animation to follow them with when the
    /// scroll view moved inside an animation of its own (a zoom bounce).
    var onChange: (_ scale: CGFloat, _ offset: CGSize, _ animation: Animation?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PictureScrollView {
        let scroll = PictureScrollView()
        scroll.backgroundColor = .clear
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.scrollsToTop = false
        scroll.bouncesZoom = true
        scroll.alwaysBounceHorizontal = false
        scroll.alwaysBounceVertical = false
        scroll.delegate = context.coordinator
        let stand = UIView()
        stand.isUserInteractionEnabled = false
        stand.backgroundColor = .clear
        scroll.addSubview(stand)
        context.coordinator.scroll = scroll
        context.coordinator.stand = stand
        return scroll
    }

    func updateUIView(_ scroll: PictureScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onChange = onChange
        coordinator.geometry = geometry
        scroll.pinchGestureRecognizer?.isEnabled = pinchEnabled
        scroll.isScrollEnabled = panEnabled
        coordinator.configure(for: geometry, zoom: zoom)
        coordinator.follow(zoom, in: geometry)
        scroll.lendPinch()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var scroll: UIScrollView?
        weak var stand: UIView?
        var geometry: PhotoZoomGeometry?
        var onChange: ((CGFloat, CGSize, Animation?) -> Void)?
        /// Set while the scroll view is being moved from here, so its
        /// delegate calls are not reported back as the person's doing.
        private var isApplying = false
        private var configured: Configuration?

        private struct Configuration: Equatable {
            var fit: CGSize
            var container: CGSize
            var anchor: PhotoZoomGeometry.Anchor
            var maximum: CGFloat
        }

        /// The pane, the fit, the seat or the ceiling changed: size the
        /// stand-in to the fitted picture and put the zoom back on it.
        func configure(for geometry: PhotoZoomGeometry, zoom: PhotoZoom) {
            guard let scroll, let stand else { return }
            let next = Configuration(fit: geometry.fit, container: geometry.container,
                                     anchor: geometry.anchor, maximum: geometry.maximumScale)
            guard next != configured else { return }
            let fitChanged = configured?.fit != next.fit
            configured = next
            #if DEBUG
            if Self.logsPinch {
                LLog(String(format: "zoom: geometry — source %.0f×%.0f px at %.0f×, pane %.0f×%.0f pt, fit %.1f×%.1f pt, 1:1 at scale %.3f, ceiling %.3f",
                            geometry.source.width, geometry.source.height, geometry.displayScale,
                            geometry.container.width, geometry.container.height,
                            next.fit.width, next.fit.height, geometry.oneToOne, next.maximum))
            }
            #endif
            isApplying = true
            scroll.minimumZoomScale = 1
            scroll.maximumZoomScale = max(1, next.maximum)
            if fitChanged {
                scroll.zoomScale = 1
                stand.transform = .identity
                stand.frame = CGRect(origin: .zero, size: next.fit)
                scroll.contentSize = next.fit
            }
            isApplying = false
            apply(zoom, in: geometry)
        }

        /// A zoom set outside a gesture: put the scroll view on it. Never
        /// while the person has the picture, or while it is still moving
        /// from their touch.
        func follow(_ zoom: PhotoZoom, in geometry: PhotoZoomGeometry) {
            guard let scroll, !isBusy(scroll) else { return }
            let now = current(in: geometry)
            let origin = geometry.pictureOrigin(scale: zoom.scale, offset: zoom.offset)
            let nowOrigin = geometry.pictureOrigin(scale: now.scale, offset: now.offset)
            guard abs(now.scale - zoom.scale) > 0.0001
                    || abs(origin.x - nowOrigin.x) > 0.25
                    || abs(origin.y - nowOrigin.y) > 0.25 else { return }
            apply(zoom, in: geometry)
        }

        private func isBusy(_ scroll: UIScrollView) -> Bool {
            scroll.isZooming || scroll.isZoomBouncing || scroll.isTracking
                || scroll.isDragging || scroll.isDecelerating
        }

        private func apply(_ zoom: PhotoZoom, in geometry: PhotoZoomGeometry) {
            guard let scroll, let stand else { return }
            isApplying = true
            defer { isApplying = false }
            let scale = min(max(zoom.scale, scroll.minimumZoomScale), scroll.maximumZoomScale)
            if abs(scroll.zoomScale - scale) > 0.0001 { scroll.zoomScale = scale }
            updateInsets(in: geometry)
            let origin = geometry.pictureOrigin(scale: scale, offset: zoom.offset)
            scroll.contentOffset = CGPoint(x: stand.frame.minX - origin.x,
                                           y: stand.frame.minY - origin.y)
        }

        /// Where the picture rests while it is smaller than the pane on an
        /// axis: centred across, and on the editor's seat up and down (the
        /// phone's Editor page presses it to the head, the scroll view's own
        /// resting place, so that seat needs no inset at all).
        private func updateInsets(in geometry: PhotoZoomGeometry) {
            guard let scroll, let stand else { return }
            let size = stand.frame.size
            let pane = geometry.container
            let across = max(0, (pane.width - size.width) / 2)
            let down: CGFloat
            switch geometry.anchor {
            case .center: down = max(0, (pane.height - size.height) / 2)
            case .top: down = 0
            }
            let insets = UIEdgeInsets(top: down, left: across, bottom: down, right: across)
            if scroll.contentInset != insets { scroll.contentInset = insets }
        }

        /// The scroll view's state as the editor's scale and pan.
        private func current(in geometry: PhotoZoomGeometry) -> (scale: CGFloat, offset: CGSize) {
            guard let scroll, let stand else { return (1, .zero) }
            let scale = scroll.zoomScale
            let origin = CGPoint(x: stand.frame.minX - scroll.contentOffset.x,
                                 y: stand.frame.minY - scroll.contentOffset.y)
            let rest = geometry.restingOrigin(drawn: geometry.drawnSize(scale: scale))
            return (scale, CGSize(width: origin.x - rest.x, height: origin.y - rest.y))
        }

        private func report() {
            guard !isApplying, let geometry else { return }
            let now = current(in: geometry)
            // A bounce back inside the limits runs as a UIKit animation;
            // the picture follows it with one of the same length.
            let duration = UIView.inheritedAnimationDuration
            onChange?(now.scale, now.offset, duration > 0 ? .easeOut(duration: duration) : nil)
            #if DEBUG
            logPinch(now)
            #endif
        }

        // MARK: UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { stand }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            guard !isApplying, let geometry else { return }
            updateInsets(in: geometry)
            report()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) { report() }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            report()
        }

        #if DEBUG
        /// `LL_ZOOMLOG=1` (DEBUG, #46): one line per pinch step with the
        /// picture point under the fingers, as the scroll view holds it and
        /// as the editor's own geometry reads it from the reported scale and
        /// pan. Fingers held still over a detail: both stay put if the
        /// picture follows them, and agree if the mirror is right.
        private static let logsPinch = ProcessInfo.processInfo.environment["LL_ZOOMLOG"] != nil

        private func logPinch(_ now: (scale: CGFloat, offset: CGSize)) {
            guard Self.logsPinch, let scroll, let stand, let geometry,
                  let pinch = scroll.pinchGestureRecognizer,
                  pinch.state == .began || pinch.state == .changed,
                  stand.bounds.width > 0, stand.bounds.height > 0 else { return }
            let inStand = pinch.location(in: stand)
            let inScroll = pinch.location(in: scroll)
            let inPane = CGPoint(x: inScroll.x - scroll.bounds.minX, y: inScroll.y - scroll.bounds.minY)
            let mirror = geometry.picturePoint(inPane, scale: now.scale, offset: now.offset)
            let drawn = geometry.drawnSize(scale: now.scale)
            LLog(String(format: "zoom: scale %.3f, fingers (%.1f, %.1f) over picture (%.4f, %.4f), editor reads (%.4f, %.4f), picture origin (%.1f, %.1f)",
                        now.scale, inPane.x, inPane.y,
                        inStand.x / stand.bounds.width, inStand.y / stand.bounds.height,
                        mirror.x / max(drawn.width, 1), mirror.y / max(drawn.height, 1),
                        inPane.x - mirror.x, inPane.y - mirror.y))
        }
        #endif
    }
}

/// The scroll view, with its pinch lent to the view that hosts the editor.
///
/// It sits under the picture, so a finger that lands on something drawn
/// over the picture — a mask's body, a text layer, a handle — never reaches
/// it: a pinch started there did nothing (the spike's first run). UIKit's
/// own answer is to put the scroll view's recogniser on a view above it
/// (WWDC 2014, "Advanced Scrollviews and Touch Handling Techniques"); it
/// still drives this scroll view, which stays its delegate and target. It
/// begins only with every finger inside the pane, and comes home before the
/// scroll view leaves the window, so no recogniser outlives its scroll view.
final class PictureScrollView: UIScrollView {
    func lendPinch() {
        guard window != nil, let pinch = pinchGestureRecognizer, let host = hostView(),
              pinch.view !== host else { return }
        host.addGestureRecognizer(pinch)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        lendPinch()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil, let pinch = pinchGestureRecognizer, pinch.view !== self {
            addGestureRecognizer(pinch)
        }
        super.willMove(toWindow: newWindow)
    }

    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if recognizer === pinchGestureRecognizer {
            guard recognizer.numberOfTouches > 0 else { return false }
            for touch in 0..<recognizer.numberOfTouches
            where !bounds.contains(recognizer.location(ofTouch: touch, in: self)) {
                return false
            }
        }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    /// The view of the view controller hosting this SwiftUI hierarchy: an
    /// ancestor of everything drawn over the picture.
    private func hostView() -> UIView? {
        var responder: UIResponder? = next
        while let current = responder {
            if let controller = current as? UIViewController { return controller.view }
            responder = current.next
        }
        return nil
    }
}
#endif
