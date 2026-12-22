import Foundation
#if canImport(Vision) && canImport(CoreVideo)
import Vision
import CoreVideo
import CoreGraphics
import ImageIO

/// "Select the subject in the picture and let the app find its shape" — the
/// preferred way to set a Shape guide (#131).
///
/// Vision's foreground-instance mask (the system's subject lifting) splits a
/// picture into the things standing in front of its background. This turns
/// that into what a guide needs: each thing's bounds, and which thing a
/// tapped point is on.
///
/// In the Kit rather than the app so the same code answers on a phone's
/// preview frame and on a photo from the command line (`lapse guide`), which
/// is how a subject can be tried before anyone walks a route: the brief's
/// reference sculpture is an open frame with sky showing through it, and
/// whether the lift holds on a subject like that is a thing to measure.
@available(iOS 17.0, macOS 14.0, *)
public struct SubjectLift: Sendable {

    public struct Subject: Equatable, Sendable {
        /// Vision's own label for the instance, 1-based.
        public var instance: Int
        /// The subject's bounds in the **upright** picture, top-left origin,
        /// each axis 0…1 — a `ShapeGuide`'s space.
        public var rect: CGRect
        /// How much of those bounds the subject actually fills, 0…1. A solid
        /// object is 0.6 and up; a lattice, a railing or a tree in winter is
        /// far less — the number that says a lift was "patchy".
        public var coverage: Double

        public var guide: ShapeGuide { ShapeGuide(kind: .subject, rect: rect) }
    }

    /// The subjects found, largest first.
    public let subjects: [Subject]
    /// How long the lift took, in seconds.
    public let seconds: Double

    private let width: Int
    private let height: Int
    private let labels: [UInt8]

    /// Lifts the subjects out of a camera frame. `orientation` is the turn
    /// that makes the buffer upright; the answer is in upright space.
    public init(pixelBuffer: CVPixelBuffer, orientation: CGImagePropertyOrientation) throws {
        try self.init(handler: VNImageRequestHandler(
            cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:]))
    }

    public init(image: CGImage, orientation: CGImagePropertyOrientation = .up) throws {
        try self.init(handler: VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:]))
    }

    private init(handler: VNImageRequestHandler) throws {
        let started = Date()
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first else {
            subjects = []
            seconds = Date().timeIntervalSince(started)
            width = 0
            height = 0
            labels = []
            return
        }
        // One byte per pixel: 0 is the background, n is the nth instance. The
        // mask is already in the oriented image's space, rows from the top.
        let mask = observation.instanceMask
        CVPixelBufferLockBaseAddress(mask, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(mask, .readOnly) }
        let maskWidth = CVPixelBufferGetWidth(mask)
        let maskHeight = CVPixelBufferGetHeight(mask)
        var copied = [UInt8](repeating: 0, count: maskWidth * maskHeight)
        if let base = CVPixelBufferGetBaseAddress(mask) {
            let rowBytes = CVPixelBufferGetBytesPerRow(mask)
            let source = base.assumingMemoryBound(to: UInt8.self)
            copied.withUnsafeMutableBufferPointer { destination in
                for row in 0..<maskHeight {
                    destination.baseAddress!.advanced(by: row * maskWidth)
                        .update(from: source.advanced(by: row * rowBytes), count: maskWidth)
                }
            }
        }

        struct Bounds { var minX: Int, minY: Int, maxX: Int, maxY: Int, count: Int }
        var bounds: [UInt8: Bounds] = [:]
        for y in 0..<maskHeight {
            let row = y * maskWidth
            for x in 0..<maskWidth {
                let label = copied[row + x]
                guard label != 0 else { continue }
                if var b = bounds[label] {
                    if x < b.minX { b.minX = x }
                    if x > b.maxX { b.maxX = x }
                    if y > b.maxY { b.maxY = y }
                    b.count += 1
                    bounds[label] = b
                } else {
                    bounds[label] = Bounds(minX: x, minY: y, maxX: x, maxY: y, count: 1)
                }
            }
        }
        let w = Double(maskWidth), h = Double(maskHeight)
        subjects = bounds.map { label, b in
            let boxWidth = Double(b.maxX - b.minX + 1), boxHeight = Double(b.maxY - b.minY + 1)
            return Subject(
                instance: Int(label),
                rect: CGRect(x: Double(b.minX) / w, y: Double(b.minY) / h,
                             width: boxWidth / w, height: boxHeight / h),
                coverage: Double(b.count) / (boxWidth * boxHeight))
        }
        .sorted { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }
        seconds = Date().timeIntervalSince(started)
        width = maskWidth
        height = maskHeight
        labels = copied
    }

    /// The subject a tapped point is on (upright, top-left origin, 0…1).
    ///
    /// A tap on the subject's own pixels picks it. A tap that lands in a gap
    /// — the sky inside an open frame — picks the smallest subject whose
    /// bounds contain the point, because that is what the finger was aimed
    /// at. A tap on plain background picks nothing: the caller says so and
    /// offers a drawn shape, it never guesses.
    public func subject(at point: CGPoint) -> Subject? {
        guard width > 0, height > 0 else { return nil }
        let x = min(max(Int(point.x * CGFloat(width)), 0), width - 1)
        let y = min(max(Int(point.y * CGFloat(height)), 0), height - 1)
        let label = Int(labels[y * width + x])
        if label != 0, let direct = subjects.first(where: { $0.instance == label }) { return direct }
        return subjects.last { $0.rect.contains(point) }
    }

    /// The subject that is the same thing as `rect` — the one whose bounds
    /// overlap it most, if they overlap enough (intersection over union).
    ///
    /// How a tracked box is tightened back onto its subject without ever
    /// being moved to a different one: below the bar, nothing is returned and
    /// the tracker keeps what it had.
    public func subject(matching rect: CGRect, minimumOverlap: Double = 0.45) -> Subject? {
        var best: (Subject, Double)?
        for subject in subjects {
            let overlap = Self.overlap(subject.rect, rect)
            if overlap >= minimumOverlap, overlap > (best?.1 ?? 0) { best = (subject, overlap) }
        }
        return best?.0
    }

    /// Intersection over union of two rects.
    public static func overlap(_ a: CGRect, _ b: CGRect) -> Double {
        let intersection = a.intersection(b)
        guard !intersection.isNull, intersection.width > 0, intersection.height > 0 else { return 0 }
        let shared = Double(intersection.width * intersection.height)
        let total = Double(a.width * a.height + b.width * b.height) - shared
        return total > 0 ? shared / total : 0
    }
}
#endif
