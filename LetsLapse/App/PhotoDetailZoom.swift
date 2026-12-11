import CoreGraphics
import SwiftUI

/// Pixel peeping in the photo editor: the zoom/pan state the preview is drawn
/// through, the scan that finds the most detailed part of a frame, and the two
/// chips that go over the picture.
///
/// The problem this exists for: the editor renders its preview to fit the
/// screen, and at fit scale a 12 MP frame is being shown at a fifth of its
/// resolution — so noise reduction and sharpening, which work on single pixels,
/// are invisible whatever they are set to. Grading them by eye means seeing the
/// pixels the export will write, which means zooming to them (`PhotoZoomBox`)
/// and, while a Detail slider is actually moving, having them on screen without
/// leaving the picture at all (`DetailLoupe`).

// MARK: - Zoom state

/// Where the picture is being looked at. `scale` is a multiple of fit-to-pane,
/// so 1 is the state every editor opens in and the number means the same thing
/// on every screen; `offset` is the pan, in points, from centred.
struct PhotoZoom: Equatable {
    var scale: CGFloat = 1
    var offset: CGSize = .zero

    /// The state a live gesture is measured from. Held here rather than in a
    /// `@GestureState` so a pinch and a drag can hand the picture to each
    /// other without either losing its anchor.
    var pinch: PhotoPinch?
    var panBase: CGSize?
    /// A drag that a pinch interrupted (#46): when it moves again it picks up
    /// from where the pinch left the picture, rather than from where the drag
    /// began — which would throw the picture back by the whole pinch.
    var panResumes = false

    var isFitted: Bool { scale <= 1.0001 }

    static let fitted = PhotoZoom()
}

/// A pinch in progress (#46), measured from the moment it last settled: the
/// picture's scale and pan then, the point between the fingers then (in the
/// pane's points), and the gesture's own running magnification then.
///
/// Rebased whenever the number of fingers changes — lifting one finger moves
/// the centroid onto the finger left behind, and measured from the old base
/// that would jump the picture by half the fingers' spread.
struct PhotoPinch: Equatable {
    var scale: CGFloat
    var offset: CGSize
    var anchor: CGPoint
    var magnification: CGFloat
    var touches: Int
}

/// The layout arithmetic for one pass: how big the picture is drawn, what
/// counts as 1:1 here, and which part of the source is on screen.
///
/// 1:1 is one *source pixel per screen pixel* — actual pixels, not one pixel
/// per point. On a 3× phone that is three times smaller than "natural size"
/// would suggest, and it is the only definition under which what you are
/// judging is what the file holds.
struct PhotoZoomGeometry {
    /// Where the picture rests in a pane taller than it is.
    ///
    /// `center` is every editor's original seat — a letterboxed picture
    /// starts half the slack in. `top` is the phone's Editor page
    /// (2026-09-21): the picture pressed against the chrome row, so the
    /// controls stacked over the pane's foot cover black rather than
    /// pixels, and zooming in grows it down into the room below rather
    /// than out from the middle. Horizontally the picture is always
    /// centred — a pane wider than the picture is a letterbox, not a seat.
    enum Anchor: Equatable {
        case center
        case top
    }

    /// The pane the picture is drawn into, in points.
    let container: CGSize
    /// The source's pixel dimensions, oriented as displayed.
    let source: CGSize
    let displayScale: CGFloat
    var anchor: Anchor = .center

    /// The picture at fit-to-pane, in points.
    var fit: CGSize {
        guard source.width > 0, source.height > 0,
              container.width > 0, container.height > 0 else { return container }
        let factor = min(container.width / source.width, container.height / source.height)
        return CGSize(width: source.width * factor, height: source.height * factor)
    }

    /// The `scale` at which one source pixel covers one screen pixel.
    ///
    /// Below 1 for a source with fewer pixels than the pane has — a small JPEG
    /// on a 3× phone is already past actual pixels the moment it is fitted.
    /// Left unclamped so the readout stays honest there; `hasPixelsToReveal`
    /// is what decides whether the 1:1 toggle has anything to offer.
    var oneToOne: CGFloat {
        let fitted = fit
        guard fitted.width > 0 else { return 1 }
        return (source.width / displayScale) / fitted.width
    }

    /// True when the source holds more pixels than the fitted view shows, so
    /// zooming to 1:1 reveals something rather than just magnifying.
    var hasPixelsToReveal: Bool { oneToOne > 1.001 }

    /// Zooming out past fit is never useful — the picture is already whole —
    /// so fit is the floor. The ceiling is the design's 8×, or 1:1 where a
    /// large picture on a small pane puts that further out.
    var maximumScale: CGFloat { max(8, oneToOne) }

    /// Where the 1:1 toggle jumps to. Fit is still the floor, so on a source
    /// with nothing to reveal this is fit — which is why the toggle hides
    /// itself there rather than pretending.
    var actualPixelScale: CGFloat { clamped(scale: oneToOne) }

    func clamped(scale: CGFloat) -> CGFloat {
        min(max(scale, 1), maximumScale)
    }

    /// Keeps the picture's edges from being dragged inside the pane: pan is
    /// only ever over what is off screen. A picture shorter than the pane
    /// has nothing to pan vertically and stays on its anchor's seat.
    func clamped(offset: CGSize, scale: CGFloat) -> CGSize {
        let drawn = drawnSize(scale: scale)
        let limitX = max(0, (drawn.width - container.width) / 2)
        let rest = restingOrigin(drawn: drawn)
        let minY: CGFloat
        let maxY: CGFloat
        if drawn.height > container.height {
            // The origin may run from "bottom edge on the pane's foot" to
            // "top edge on the pane's head"; the offset is measured from
            // the resting seat.
            minY = (container.height - drawn.height) - rest.y
            maxY = -rest.y
        } else {
            minY = 0
            maxY = 0
        }
        return CGSize(
            width: min(max(offset.width, -limitX), limitX),
            height: min(max(offset.height, minY), maxY))
    }

    func drawnSize(scale: CGFloat) -> CGSize {
        CGSize(width: fit.width * scale, height: fit.height * scale)
    }

    /// The pinch's whole contract (#46): the picture point that was under
    /// `anchor` — a pane point, with the picture at `scale` and `offset` —
    /// is under `centroid` once the magnification has gone up by `factor`.
    /// A centroid that has travelled from the anchor pans the picture with
    /// it, so the fingers carry what they are holding.
    ///
    /// Before this the scale changed with the pan left as it was, which
    /// zooms about the picture's resting seat: whatever was under the
    /// fingers slid away from them, the further the more off-seat the pinch.
    ///
    /// Worked through `pictureOrigin` and `restingOrigin`, so it holds for
    /// either seat — the centred editors and the phone's top-pressed one,
    /// whose picture grows down from the chrome rather than out from the
    /// middle. Scale and pan are both clamped, so at fit and at an edge the
    /// picture stops rather than following; measured from the base every
    /// time, the clamping never accumulates — move back from the edge and
    /// the point is under the fingers again.
    func zoomed(scale: CGFloat, offset: CGSize, by factor: CGFloat,
                anchor held: CGPoint, to centroid: CGPoint) -> (scale: CGFloat, offset: CGSize) {
        let target = clamped(scale: scale * factor)
        let before = drawnSize(scale: scale)
        let after = drawnSize(scale: target)
        guard before.width > 0, before.height > 0 else {
            return (target, clamped(offset: offset, scale: target))
        }
        // The held point as a fraction of the picture, then the pan that
        // puts that fraction of the grown picture under the centroid.
        let origin = pictureOrigin(scale: scale, offset: offset)
        let u = (held.x - origin.x) / before.width
        let v = (held.y - origin.y) / before.height
        let rest = restingOrigin(drawn: after)
        let pan = CGSize(
            width: centroid.x - u * after.width - rest.x,
            height: centroid.y - v * after.height - rest.y)
        return (target, clamped(offset: pan, scale: target))
    }

    /// Where the picture's top-left corner rests before any pan: centred
    /// horizontally, and on the anchor's seat vertically.
    func restingOrigin(drawn: CGSize) -> CGPoint {
        let y: CGFloat
        switch anchor {
        case .center: y = (container.height - drawn.height) / 2
        case .top: y = 0
        }
        return CGPoint(x: (container.width - drawn.width) / 2, y: y)
    }

    /// How far the picture's drawn frame sits from the pane's centre at
    /// rest — what a view laid out centred in the pane offsets itself by to
    /// land on the anchor's seat. Zero for the centred anchor.
    func anchorShift(scale: CGFloat) -> CGSize {
        let drawn = drawnSize(scale: scale)
        let rest = restingOrigin(drawn: drawn)
        return CGSize(width: 0, height: rest.y - (container.height - drawn.height) / 2)
    }

    /// Where the picture's top-left corner sits in the pane, in the pane's
    /// points: on the anchor's seat (centred, or pressed to the head), then
    /// moved by the pan. This is the one place that relation lives — the
    /// visible region and the drawing gestures both go through it.
    func pictureOrigin(scale: CGFloat, offset: CGSize) -> CGPoint {
        let rest = restingOrigin(drawn: drawnSize(scale: scale))
        return CGPoint(x: rest.x + offset.width, y: rest.y + offset.height)
    }

    /// A point in the pane's own coordinates as a point in the picture's —
    /// the space every mask and shape is defined in. Not clamped: a drag may
    /// start or end in the letterbox, and a linear mask's far end belongs
    /// off the picture.
    func picturePoint(_ point: CGPoint, scale: CGFloat, offset: CGSize) -> CGPoint {
        let origin = pictureOrigin(scale: scale, offset: offset)
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }

    /// Which part of the source is on screen, normalised with a top-left
    /// origin.
    func visibleRegion(scale: CGFloat, offset: CGSize) -> CGRect {
        let drawn = drawnSize(scale: scale)
        guard drawn.width > 0, drawn.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        let origin = pictureOrigin(scale: scale, offset: offset)
        func span(drawn: CGFloat, container: CGFloat, origin: CGFloat) -> (CGFloat, CGFloat) {
            let low = min(max(-origin / drawn, 0), 1)
            let high = min(max((container - origin) / drawn, 0), 1)
            return (low, max(high, low))
        }
        let (x0, x1) = span(drawn: drawn.width, container: container.width, origin: origin.x)
        let (y0, y1) = span(drawn: drawn.height, container: container.height, origin: origin.y)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// The offset that centres `point` (normalised) in the pane at `scale`.
    func offsetCentring(_ point: CGPoint, scale: CGFloat) -> CGSize {
        let drawn = drawnSize(scale: scale)
        let rest = restingOrigin(drawn: drawn)
        // The picture point lands at rest + offset + point × drawn; solve
        // for the offset that puts it on the pane's centre.
        return clamped(
            offset: CGSize(
                width: container.width / 2 - point.x * drawn.width - rest.x,
                height: container.height / 2 - point.y * drawn.height - rest.y),
            scale: scale)
    }
}

// MARK: - The pinch on iOS

#if os(iOS)
/// The editor's pinch on iOS 18 and later (#46): UIKit's own pinch
/// recogniser, because it is the one that says where the fingers are NOW.
/// SwiftUI's `MagnifyGesture` reports only where a pinch started, so a pinch
/// that drifts while it spreads — which is most of them — leaves the picture
/// behind; this one's centroid lets the picture travel with the fingers, as
/// Photos does. iOS 17 keeps `MagnifyGesture` anchored on its start.
///
/// `isEnabled` stands it down while the crop frame owns the pinch — the
/// `.subviews` mask the SwiftUI gesture uses for the same thing.
@available(iOS 18.0, *)
struct PicturePinchGesture: UIGestureRecognizerRepresentable {
    var isEnabled: Bool
    /// The recogniser's running magnification, the centroid in the view's
    /// own points, and how many fingers are down.
    var onChange: (_ magnification: CGFloat, _ centroid: CGPoint, _ touches: Int) -> Void
    var onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPinchGestureRecognizer {
        let recognizer = UIPinchGestureRecognizer()
        recognizer.isEnabled = isEnabled
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        if recognizer.isEnabled != isEnabled { recognizer.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPinchGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChange(recognizer.scale, context.converter.localLocation,
                     recognizer.numberOfTouches)
        default:
            onEnd()
        }
    }
}
#endif

extension View {
    /// The picture's pinch (#46): `PicturePinchGesture` where SwiftUI can host
    /// it, `MagnifyGesture` elsewhere — iOS 17, and the Mac, whose trackpad
    /// pinch starts under the pointer and has no fingers to follow. Either
    /// way the callback gets the magnification, the centroid in the view's
    /// own points (nil when the platform reports none), and the finger count.
    @ViewBuilder func picturePinch(
        enabled: Bool,
        onChange: @escaping (_ magnification: CGFloat, _ centroid: CGPoint?, _ touches: Int) -> Void,
        onEnd: @escaping () -> Void
    ) -> some View {
        #if os(iOS)
        if #available(iOS 18.0, *) {
            gesture(PicturePinchGesture(
                isEnabled: enabled,
                onChange: { onChange($0, $1, $2) },
                onEnd: onEnd))
        } else {
            gesture(anchoredMagnify(onChange: onChange, onEnd: onEnd),
                    including: enabled ? .all : .subviews)
        }
        #else
        gesture(anchoredMagnify(onChange: onChange, onEnd: onEnd),
                including: enabled ? .all : .subviews)
        #endif
    }
}

/// `MagnifyGesture` anchored where it began. A start location of exactly zero
/// is taken as "none reported" rather than as the pane's top-left corner, so
/// a platform that leaves it unset zooms about the middle, not a corner.
private func anchoredMagnify(
    onChange: @escaping (CGFloat, CGPoint?, Int) -> Void,
    onEnd: @escaping () -> Void
) -> some Gesture {
    MagnifyGesture()
        .onChanged { value in
            onChange(value.magnification,
                     value.startLocation == .zero ? nil : value.startLocation, 2)
        }
        .onEnded { _ in onEnd() }
}

// MARK: - Chips

/// The pixel-peep readout: "1:1" when the picture is at actual pixels, and the
/// percentage of them otherwise. Only worth showing once the picture has left
/// fit scale, which is the one state that needs no explaining.
struct PixelScaleBadge: View {
    let scale: CGFloat
    let oneToOne: CGFloat

    private var isOneToOne: Bool { abs(scale - oneToOne) / max(oneToOne, 0.001) < 0.02 }

    private var label: String {
        guard !isOneToOne else { return "1:1" }
        return "\(Int((scale / max(oneToOne, 0.001) * 100).rounded()))%"
    }

    var body: some View {
        Text(label)
            .font(.system(size: 11.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(isOneToOne ? Color.black : Color.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(isOneToOne
                               ? AnyShapeStyle(LL.amber)
                               : AnyShapeStyle(Color.black.opacity(0.55))))
            .accessibilityLabel(isOneToOne ? "Actual pixels" : "\(label) of actual pixels")
    }
}

/// The detail loupe: a square of the frame at actual pixels, floated over the
/// picture while a Detail slider is moving.
///
/// It is deliberately not a magnifier that follows a finger — the finger is on
/// a slider at the other end of the screen. It sits still, over the busiest
/// part of the frame (`PhotoDetailFocus`), so what changes while you drag is
/// the noise and the edges rather than the framing.
struct DetailLoupe: View {
    let image: CGImage?
    /// The screen scale the patch was cut for, so it draws at actual pixels.
    let displayScale: CGFloat
    let side: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: displayScale)
                    .interpolation(.none)
                    .antialiased(false)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .frame(width: side, height: side)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(LL.amber, lineWidth: 1.5))
        .overlay(alignment: .bottomLeading) {
            Text("Detail")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(.black.opacity(0.55)))
                .padding(8)
        }
        .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Where to point it

/// Finds the part of a frame worth looking at closely.
///
/// The loupe has to land somewhere before anybody has told it where, and the
/// middle of the frame is as often as not sky. So: sum the absolute Laplacian
/// — the second derivative of luma, which is what both fine detail and noise
/// look like — over a grid of tiles, and take the busiest one. Run once per
/// frame off the main actor; the answer is a point, and it costs one small
/// grayscale draw.
enum PhotoDetailFocus {
    /// The busiest tile's centre, normalised, or nil if the image can't be
    /// read. Kept away from the very edge so a loupe centred on it still has a
    /// full square of picture to show.
    static func busiestPoint(in image: CGImage, tiles: Int = 8) -> CGPoint? {
        let longEdge = 512
        let scale = min(1, CGFloat(longEdge) / CGFloat(max(image.width, image.height)))
        let width = max(Int((CGFloat(image.width) * scale).rounded()), tiles * 4)
        let height = max(Int((CGFloat(image.height) * scale).rounded()), tiles * 4)
        // Gamma-encoded rather than linear grey: noise is judged by eye, and
        // the eye's own weighting is what puts the shadows' grain on the same
        // footing as the highlights' detail.
        guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: space,
                bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)

        var energy = [Double](repeating: 0, count: tiles * tiles)
        for y in 1..<(height - 1) {
            let row = y * width
            let tileY = min(y * tiles / height, tiles - 1)
            for x in 1..<(width - 1) {
                let centre = Int(pixels[row + x]) * 4
                let neighbours = Int(pixels[row + x - 1]) + Int(pixels[row + x + 1])
                    + Int(pixels[row - width + x]) + Int(pixels[row + width + x])
                let laplacian = abs(centre - neighbours)
                energy[tileY * tiles + min(x * tiles / width, tiles - 1)] += Double(laplacian)
            }
        }
        guard let best = energy.indices.max(by: { energy[$0] < energy[$1] }),
              energy[best] > 0 else { return nil }
        let step = 1.0 / CGFloat(tiles)
        let point = CGPoint(
            x: (CGFloat(best % tiles) + 0.5) * step,
            y: (CGFloat(best / tiles) + 0.5) * step)
        return CGPoint(
            x: min(max(point.x, 0.15), 0.85),
            y: min(max(point.y, 0.15), 0.85))
    }
}
